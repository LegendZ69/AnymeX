package com.anymex.desktop

import android.app.Application
import android.content.Context
import eu.kanade.tachiyomi.animesource.AnimeSource
import eu.kanade.tachiyomi.animesource.AnimeCatalogueSource
import eu.kanade.tachiyomi.animesource.AnimeSourceFactory
import eu.kanade.tachiyomi.animesource.ConfigurableAnimeSource
import eu.kanade.tachiyomi.animesource.model.*
import eu.kanade.tachiyomi.source.MangaSource
import eu.kanade.tachiyomi.source.CatalogueSource
import eu.kanade.tachiyomi.source.SourceFactory
import eu.kanade.tachiyomi.source.ConfigurableSource
import eu.kanade.tachiyomi.source.model.*
import eu.kanade.tachiyomi.network.NetworkHelper
import eu.kanade.tachiyomi.util.lang.awaitSingle
import eu.kanade.tachiyomi.PreferenceScreen as EuPreferenceScreen
import androidx.preference.*
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import uy.kohesive.injekt.Injekt
import uy.kohesive.injekt.api.addSingletonFactory
import uy.kohesive.injekt.api.get
import java.io.File
import java.net.URLClassLoader
import java.util.zip.ZipFile
import com.google.gson.Gson
import com.google.gson.JsonArray
import com.google.gson.JsonElement
import com.google.gson.JsonObject
import com.google.gson.JsonPrimitive
import kotlinx.coroutines.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.util.concurrent.ConcurrentHashMap
import tachiyomi.core.util.lang.awaitSingle
import okhttp3.Protocol
import kotlinx.coroutines.asContextElement

object DesktopExtensionLoader {
    private val gson = Gson()
    val loadedAnimeSources = ConcurrentHashMap<String, AnimeSource>()
    val loadedMangaSources = ConcurrentHashMap<String, MangaSource>()
    private val classLoaders = ConcurrentHashMap<String, URLClassLoader>()
    private var initialized = false

    private data class PrefHandlers(
        val pref: Preference,
        val click: Preference.OnPreferenceClickListener?,
        val change: Preference.OnPreferenceChangeListener?
    )
    private val sourcePreferences = ConcurrentHashMap<String, ConcurrentHashMap<String, PrefHandlers>>()
    private val sourceLocks = ConcurrentHashMap<String, Mutex>()

    suspend fun <T> withSourceLock(sourceId: String?, block: suspend () -> T): T {
        if (sourceId.isNullOrEmpty()) return block()
        return sourceLocks.getOrPut(sourceId) { Mutex() }.withLock { block() }
    }

    fun handleRequest(requestJson: String): String {
        return try {
            val request = gson.fromJson(requestJson, JsonObject::class.java)
            val method = request.get("method")?.let { if (it.isJsonPrimitive) it.asString else null }
                ?: return createErrorEnvelope("Missing method", null)
            val methodArgs = request.getAsJsonObject("args") ?: JsonObject()
            val resultData = runBlocking {
                executeMethod(method, methodArgs, null)
            }
            createSuccessEnvelope(resultData)
        } catch (e: Throwable) {
            createErrorEnvelope(e.message ?: e.javaClass.simpleName, e.stackTraceToString())
        }
    }

    fun createSuccessEnvelope(data: Any?): String {
        val envelope = JsonObject()
        envelope.addProperty("success", true)
        val decoded = if (data is String) {
            try { gson.fromJson(data, JsonElement::class.java) } catch (_: Exception) { JsonPrimitive(data) }
        } else {
            gson.toJsonTree(data)
        }
        envelope.add("data", decoded)
        return gson.toJson(envelope)
    }

    fun createErrorEnvelope(error: String, trace: String?): String {
        val envelope = JsonObject()
        envelope.addProperty("success", false)
        envelope.addProperty("error", error)
        if (trace != null) {
            envelope.addProperty("trace", trace)
        }
        return gson.toJson(envelope)
    }

    suspend fun executeMethod(
        method: String,
        methodArgs: JsonObject,
        onPartialResponse: ((Any?) -> Unit)? = null
    ): Any? {
        val sourceId = methodArgs.get("sourceId")?.let { if (it.isJsonPrimitive) it.asString else null }
        return withSourceLock(sourceId) {
            executeMethodInternal(method, methodArgs, onPartialResponse)
        }
    }

    private suspend fun executeMethodInternal(
        method: String,
        methodArgs: JsonObject,
        onPartialResponse: ((Any?) -> Unit)? = null
    ): Any? {
        fun getSafeString(key: String): String =
            methodArgs.get(key)?.let { if (it.isJsonPrimitive) it.asString else "" } ?: ""

        fun getSafeInt(key: String, default: Int): Int =
            methodArgs.get(key)?.let { if (it.isJsonPrimitive && it.asJsonPrimitive.isNumber) it.asInt else default } ?: default

        fun getSafeBoolean(key: String, default: Boolean): Boolean =
            methodArgs.get(key)?.let { if (it.isJsonPrimitive && it.asJsonPrimitive.isBoolean) it.asBoolean else default } ?: default

        return when (method) {
            "convertApk" -> {
                val apkPath = getSafeString("apkPath")
                val outJarPath = getSafeString("outJarPath")
                ApkConverter.convertApkToJar(apkPath, outJarPath)
                mapOf("success" to true, "outJarPath" to outJarPath)
            }
            "convertCs3" -> {
                val cs3Path = getSafeString("cs3Path")
                val outJarPath = getSafeString("outJarPath")
                ApkConverter.convertCs3ToJar(cs3Path, outJarPath)
                mapOf("success" to true, "outJarPath" to outJarPath)
            }
            "dex2jar" -> {
                val dexPath = getSafeString("dexPath")
                val outJarPath = getSafeString("outJarPath")
                val dexFile = File(dexPath)
                val outJar = File(outJarPath)
                outJar.parentFile?.mkdirs()
                PackageTools.dex2jar(dexFile, outJar)
                mapOf("success" to true, "outJarPath" to outJarPath)
            }
            "loadExtensions", "getInstalledNovelExtensions" -> {
                val path = if (methodArgs.has("folderPath")) getSafeString("folderPath") else getSafeString("path")
                AniyomiSourceMethods.loadExtensions(path)
            }
            "reloadExtensionJar" -> {
                val jarPath = getSafeString("jarPath")
                AniyomiSourceMethods.reloadExtensionJar(jarPath)
            }
            "getSourceBaseUrl" -> {
                val sourceId = getSafeString("sourceId")
                val isAnime = getSafeBoolean("isAnime", false)
                AniyomiSourceMethods.getSourceBaseUrl(sourceId, isAnime)
            }
            "refreshSourceBaseUrl" -> {
                val sourceId = getSafeString("sourceId")
                val isAnime = getSafeBoolean("isAnime", false)
                AniyomiSourceMethods.refreshSourceBaseUrl(sourceId, isAnime)
            }
            "getPopular" -> {
                val sourceId = getSafeString("sourceId")
                val page = getSafeInt("page", 1)
                val isAnime = getSafeBoolean("isAnime", true)
                AniyomiSourceMethods.fetchPopular(sourceId, page, isAnime)
            }
            "getLatestUpdates" -> {
                val sourceId = getSafeString("sourceId")
                val page = getSafeInt("page", 1)
                val isAnime = getSafeBoolean("isAnime", true)
                AniyomiSourceMethods.fetchLatestUpdates(sourceId, page, isAnime)
            }
            "search" -> {
                val sourceId = getSafeString("sourceId")
                val query = getSafeString("query")
                val page = getSafeInt("page", 1)
                val isAnime = getSafeBoolean("isAnime", true)
                val filters = methodArgs.getAsJsonArray("filters")
                AniyomiSourceMethods.search(sourceId, query, page, isAnime, filters)
            }
            "getDetail" -> {
                val sourceId = getSafeString("sourceId")
                val media = methodArgs.getAsJsonObject("media") ?: JsonObject()
                val url = media.get("url")?.let { if (it.isJsonPrimitive) it.asString else "" } ?: ""
                val title = media.get("title")?.let { if (it.isJsonPrimitive) it.asString else "" } ?: ""
                val cover = media.get("thumbnail_url")?.let { if (it.isJsonPrimitive) it.asString else "" } ?: ""
                val memo = media.get("memo")?.let { if (it.isJsonPrimitive) it.asString else it.toString() }
                    ?: media.get("description")?.let { if (it.isJsonPrimitive) it.asString else it.toString() }
                val isAnime = getSafeBoolean("isAnime", true)
                AniyomiSourceMethods.fetchDetails(sourceId, url, title, cover, isAnime, memo)
            }
            "getVideoList" -> {
                val sourceId = getSafeString("sourceId")
                val episode = methodArgs.getAsJsonObject("episode") ?: JsonObject()
                val url = episode.get("url")?.let { if (it.isJsonPrimitive) it.asString else "" } ?: ""
                val name = episode.get("name")?.let { if (it.isJsonPrimitive) it.asString else "" } ?: ""
                AniyomiSourceMethods.fetchVideoList(sourceId, url, name)
            }
            "getVideoListStream", "aniyomiGetVideoListStream" -> {
                val sourceId = getSafeString("sourceId")
                val episode = methodArgs.getAsJsonObject("episode") ?: JsonObject()
                val url = episode.get("url")?.let { if (it.isJsonPrimitive) it.asString else "" } ?: ""
                val name = episode.get("name")?.let { if (it.isJsonPrimitive) it.asString else "" } ?: ""
                if (onPartialResponse == null) {
                    AniyomiSourceMethods.fetchVideoList(sourceId, url, name)
                } else {
                    AniyomiSourceMethods.fetchVideoListStream(sourceId, url, name) { videoJson ->
                        onPartialResponse.invoke(videoJson)
                    }
                    "completed"
                }
            }
            "getPageList" -> {
                val sourceId = getSafeString("sourceId")
                val episode = methodArgs.getAsJsonObject("episode") ?: JsonObject()
                val url = episode.get("url")?.let { if (it.isJsonPrimitive) it.asString else "" } ?: ""
                val name = episode.get("name")?.let { if (it.isJsonPrimitive) it.asString else "" } ?: ""
                val memo = episode.get("memo")?.let { if (it.isJsonPrimitive) it.asString else it.toString() }
                    ?: episode.get("description")?.let { if (it.isJsonPrimitive) it.asString else it.toString() }
                AniyomiSourceMethods.fetchPageList(sourceId, url, name, memo)
            }
            "getNovelPageText" -> {
                val sourceId = getSafeString("sourceId")
                val page = methodArgs.getAsJsonObject("page") ?: JsonObject()
                val url = page.get("url")?.let { if (it.isJsonPrimitive) it.asString else "" } ?: ""
                val imageUrl = page.get("imageUrl")?.let { if (it.isJsonPrimitive) it.asString else null }
                val index = page.get("index")?.let { if (it.isJsonPrimitive && it.asJsonPrimitive.isNumber) it.asInt else 0 } ?: 0
                AniyomiSourceMethods.fetchNovelPageText(sourceId, url, imageUrl, index)
            }
            "stopHttpServer" -> {
                val sourceId = getSafeString("sourceId")
                val isAnime = getSafeBoolean("isAnime", true)
                AniyomiSourceMethods.stopHttpServer(sourceId, isAnime)
                "null"
            }
            "unloadExtension" -> {
                val sourceId = getSafeString("sourceId")
                sourceLocks.remove(sourceId)
                AniyomiSourceMethods.unloadExtension(sourceId)
                "null"
            }
            "getFilterList" -> {
                val sourceId = getSafeString("sourceId")
                val isAnime = getSafeBoolean("isAnime", true)
                AniyomiSourceMethods.getFilterList(sourceId, isAnime)
            }
            "aniyomiGetPreferences" -> {
                val sourceId = getSafeString("sourceId")
                val isAnime = getSafeBoolean("isAnime", true)
                AniyomiSourceMethods.getPreferences(sourceId, isAnime)
            }
            "aniyomiSavePreference" -> {
                val sourceId = getSafeString("sourceId")
                val key = getSafeString("key")
                val value = methodArgs.get("value")
                val isAnime = getSafeBoolean("isAnime", true)
                val actualValue: Any? = if (value == null || value.isJsonNull) {
                    null
                } else if (value.isJsonPrimitive) {
                    val p = value.asJsonPrimitive
                    when {
                        p.isBoolean -> p.asBoolean
                        p.isNumber -> {
                            val n = p.asNumber
                            if (n.toDouble() == n.toInt().toDouble()) n.toInt() else n.toDouble()
                        }
                        else -> p.asString
                    }
                } else if (value.isJsonArray) {
                    value.asJsonArray.map { it.asString }.toSet()
                } else {
                    value.toString()
                }
                AniyomiSourceMethods.savePreferenceWithMeta(sourceId, key, actualValue, isAnime)
            }
            "csLoadExtensions" -> {
                val path = getSafeString("folderPath")
                com.anymex.desktop.cloudstream.CloudStreamExtensionLoader.loadExtensions(path)
            }
            "shosetsuLoadExtension" -> {
                val id = getSafeString("id")
                val luaCode = getSafeString("luaCode")
                val libDir = methodArgs.get("libDir")?.let { if (it.isJsonPrimitive) it.asString else null }
                com.anymex.desktop.shosetsu.ShosetsuManager.loadExtension(id, luaCode, libDir)
            }
            "shosetsuUnloadExtension" -> {
                val id = getSafeString("id")
                com.anymex.desktop.shosetsu.ShosetsuManager.unloadExtension(id)
                "null"
            }
            "shosetsuGetListing" -> {
                val id = getSafeString("id")
                val listingIndex = getSafeInt("listingIndex", 0)
                val page = getSafeInt("page", 1)
                com.anymex.desktop.shosetsu.ShosetsuManager.getListing(id, listingIndex, page)
            }
            "shosetsuSearch" -> {
                val id = getSafeString("id")
                val query = getSafeString("query")
                val page = getSafeInt("page", 1)
                com.anymex.desktop.shosetsu.ShosetsuManager.search(id, query, page)
            }
            "shosetsuGetDetail" -> {
                val id = getSafeString("id")
                val url = getSafeString("url")
                com.anymex.desktop.shosetsu.ShosetsuManager.getDetail(id, url)
            }
            "shosetsuGetPassage" -> {
                val id = getSafeString("id")
                val chapterUrl = getSafeString("chapterUrl")
                com.anymex.desktop.shosetsu.ShosetsuManager.getPassage(id, chapterUrl)
            }
            "csSearch" -> {
                val sourceId = getSafeString("sourceId")
                val query = getSafeString("query")
                val page = getSafeInt("page", 1)
                com.anymex.desktop.cloudstream.CloudStreamExtensionLoader.search(sourceId, query, page)
            }
            "csGetDetail" -> {
                val sourceId = getSafeString("sourceId")
                val url = methodArgs.get("url")?.let { if (it.isJsonPrimitive) it.asString else "" } ?: ""
                com.anymex.desktop.cloudstream.CloudStreamExtensionLoader.fetchDetails(sourceId, url)
            }
            "csGetVideoList" -> {
                val sourceId = getSafeString("sourceId")
                val url = methodArgs.get("url")?.let { if (it.isJsonPrimitive) it.asString else "" } ?: ""
                com.anymex.desktop.cloudstream.CloudStreamExtensionLoader.fetchVideoList(sourceId, url)
            }
            "csGetVideoListStream" -> {
                val sourceId = getSafeString("sourceId")
                val url = methodArgs.get("url")?.let { if (it.isJsonPrimitive) it.asString else "" } ?: ""
                if (onPartialResponse == null) {
                    com.anymex.desktop.cloudstream.CloudStreamExtensionLoader.fetchVideoList(sourceId, url)
                } else {
                    com.anymex.desktop.cloudstream.CloudStreamExtensionLoader.fetchVideoListStream(sourceId, url) { linkJson ->
                        onPartialResponse.invoke(linkJson)
                    }
                    "completed"
                }
            }
            "kotatsuLoadExtensions" -> {
                val path = getSafeString("folderPath")
                com.anymex.desktop.kotatsu.KotatsuExtensionLoader.loadExtensions(path)
            }
            "kotatsuGetPopular" -> {
                val sourceId = getSafeString("sourceId")
                val page = getSafeInt("page", 1)
                com.anymex.desktop.kotatsu.KotatsuExtensionLoader.getPopular(sourceId, page)
            }
            "kotatsuGetLatestUpdates" -> {
                val sourceId = getSafeString("sourceId")
                val page = getSafeInt("page", 1)
                com.anymex.desktop.kotatsu.KotatsuExtensionLoader.getLatestUpdates(sourceId, page)
            }
            "kotatsuSearch" -> {
                val sourceId = getSafeString("sourceId")
                val query = getSafeString("query")
                val page = getSafeInt("page", 1)
                com.anymex.desktop.kotatsu.KotatsuExtensionLoader.search(sourceId, query, page)
            }
            "kotatsuGetDetail" -> {
                val sourceId = getSafeString("sourceId")
                val media = methodArgs.getAsJsonObject("media") ?: JsonObject()
                val url = media.get("url")?.let { if (it.isJsonPrimitive) it.asString else "" } ?: ""
                val title = media.get("title")?.let { if (it.isJsonPrimitive) it.asString else "" } ?: ""
                val cover = media.get("thumbnail_url")?.let { if (it.isJsonPrimitive) it.asString else "" } ?: ""
                com.anymex.desktop.kotatsu.KotatsuExtensionLoader.getDetails(sourceId, url, title, cover)
            }
            "kotatsuGetPageList" -> {
                val sourceId = getSafeString("sourceId")
                val episode = methodArgs.getAsJsonObject("episode") ?: JsonObject()
                val url = episode.get("url")?.let { if (it.isJsonPrimitive) it.asString else "" } ?: ""
                val name = episode.get("name")?.let { if (it.isJsonPrimitive) it.asString else "" } ?: ""
                com.anymex.desktop.kotatsu.KotatsuExtensionLoader.getPageList(sourceId, url, name)
            }
            "setCookies" -> {
                val url = getSafeString("url")
                val cookieString = getSafeString("cookieString")
                val onlyIfNewer = getSafeBoolean("onlyIfNewer", false)
                val cookiesArray = methodArgs.get("cookies")?.takeIf { it.isJsonArray }?.asJsonArray
                if (url.isBlank() || (cookieString.isBlank() && (cookiesArray == null || cookiesArray.size() == 0))) {
                    "{\"error\": \"url and cookies or cookieString are required\"}"
                } else {
                    try {
                        val structured = mutableListOf<NetworkHelper.Companion.CookieInput>()
                        if (cookiesArray != null) {
                            for (el in cookiesArray) {
                                if (!el.isJsonObject) continue
                                val obj = el.asJsonObject
                                val name = obj.get("name")?.takeIf { it.isJsonPrimitive }?.asString ?: continue
                                val value = obj.get("value")?.takeIf { it.isJsonPrimitive }?.asString ?: ""
                                val domain = obj.get("domain")?.takeIf { it.isJsonPrimitive }?.asString
                                val path = obj.get("path")?.takeIf { it.isJsonPrimitive }?.asString
                                val isSecure = obj.get("isSecure")?.takeIf { it.isJsonPrimitive && it.asJsonPrimitive.isBoolean }?.asBoolean ?: false
                                val isHttpOnly = obj.get("isHttpOnly")?.takeIf { it.isJsonPrimitive && it.asJsonPrimitive.isBoolean }?.asBoolean ?: false
                                val expires = obj.get("expires")?.takeIf { it.isJsonPrimitive && it.asJsonPrimitive.isNumber }?.asLong
                                val updatedAtMs = obj.get("updatedAtMs")?.takeIf { it.isJsonPrimitive && it.asJsonPrimitive.isNumber }?.asLong
                                structured.add(
                                    NetworkHelper.Companion.CookieInput(
                                        name = name,
                                        value = value,
                                        domain = domain,
                                        path = path,
                                        isSecure = isSecure,
                                        isHttpOnly = isHttpOnly,
                                        expiresEpochMs = expires,
                                        updatedAtMs = updatedAtMs,
                                    ),
                                )
                            }
                        }
                        val count = NetworkHelper.setCookies(
                            url = url,
                            cookieString = cookieString,
                            structuredCookies = structured,
                            onlyIfNewer = onlyIfNewer,
                        )
                        System.err.println("[RPC] setCookies: injected $count cookie(s) for $url (onlyIfNewer=$onlyIfNewer)")
                        "ok"
                    } catch (e: Exception) {
                        System.err.println("[RPC] setCookies error: ${e.message}")
                        "{\"error\": \"${e.message}\"}"
                    }
                }
            }
            "getNetworkState" -> {
                try {
                    NetworkHelper.exportNetworkStateJson()
                } catch (e: Exception) {
                    System.err.println("[RPC] getNetworkState error: ${e.message}")
                    "{\"cookies\": [], \"userAgents\": {}}"
                }
            }
            "resetNetworkConnections" -> {
                try {
                    NetworkHelper.resetConnections()
                    "ok"
                } catch (e: Exception) {
                    System.err.println("[RPC] resetNetworkConnections error: ${e.message}")
                    "{\"error\": \"${e.message}\"}"
                }
            }
            "clearCookies" -> {
                val url = methodArgs.get("url")?.let { if (it.isJsonPrimitive) it.asString else null }
                try {
                    NetworkHelper.clearCookies(url)
                    System.err.println("[RPC] clearCookies: cleared cookies for ${url ?: "all hosts"}")
                    "ok"
                } catch (e: Exception) {
                    System.err.println("[RPC] clearCookies error: ${e.message}")
                    "{\"error\": \"${e.message}\"}"
                }
            }
            "setUserAgent" -> {
                val url = getSafeString("url")
                val userAgent = getSafeString("userAgent")
                val onlyIfMissing = getSafeBoolean("onlyIfMissing", false)
                if (userAgent.isBlank()) {
                    "{\"error\": \"userAgent is required\"}"
                } else {
                    try {
                        NetworkHelper.setUserAgent(url.ifBlank { null }, userAgent, onlyIfMissing = onlyIfMissing)
                        val hostLabel = if (url.isBlank()) "default" else (try { java.net.URI(url).host ?: url } catch (_: Exception) { url })
                        System.err.println("[RPC] setUserAgent: stored UA for host=$hostLabel")
                        "ok"
                    } catch (e: Exception) {
                        System.err.println("[RPC] setUserAgent error: ${e.message}")
                        "{\"error\": \"${e.message}\"}"
                    }
                }
            }
            "setDns" -> {
                val mode = methodArgs.get("mode")?.let { if (it.isJsonPrimitive) it.asString else null }
                val url = methodArgs.get("url")?.let { if (it.isJsonPrimitive) it.asString else null }
                val ip = methodArgs.get("ip")?.let { if (it.isJsonPrimitive) it.asString else null }
                try {
                    eu.kanade.tachiyomi.network.BridgeDns.setDns(mode, url, ip)
                    "ok"
                } catch (e: Exception) {
                    System.err.println("[RPC] setDns error: ${e.message}")
                    "{\"error\": \"${e.message}\"}"
                }
            }
            "ping" -> "pong"
            "exit" -> {
                try { NetworkHelper.flushPersistedStateNow() } catch (_: Throwable) {}
                System.exit(0)
                ""
            }
            else -> "{\"error\": \"Unknown method: $method\"}"
        }
    }
}

fun main(args: Array<String>) = runBlocking {
    // Keep AWT/ImageIO headless so macOS never spawns a stray Java Dock icon.
    System.setProperty("java.awt.headless", "true")
    // Allow JSSE to fetch missing intermediate CA certificates via AIA when servers serve partial chains.
    System.setProperty("com.sun.security.enableAIAcaIssuers", "true")
    if (System.getProperty("http.agent").isNullOrBlank()) {
        System.setProperty("http.agent", NetworkHelper.defaultUserAgentProvider())
    }
    val reader = System.`in`.bufferedReader(Charsets.UTF_8)
    val originalOut = System.`out`
    val cleanOut = java.io.PrintStream(originalOut, true, "UTF-8")
    
    System.setOut(java.io.PrintStream(System.err, true, "UTF-8"))

    val gson = Gson()
    
    val activeJobs = ConcurrentHashMap<String, Job>()
    val outLock = Any()

    DesktopWebViewBridge.emitEvent = { jsonLine ->
        synchronized(outLock) {
            cleanOut.println(jsonLine)
        }
    }

    val bridgeScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    System.err.println("AnymeX Sidecar Process Started")
    try {
        val cacheDir = File(System.getProperty("user.home"), ".anymex/cache/manga_pages_cache")
        if (cacheDir.exists()) {
            cacheDir.deleteRecursively()
        }
    } catch (_: Exception) {}
    System.err.println("All stdout has been redirected to stderr for IPC safety.")

    while (true) {
        val line = try { reader.readLine() } catch (e: Exception) { null } ?: break
        if (line.isBlank()) continue

        bridgeScope.launch {
            var reqId: String? = null
            try {
                val request = gson.fromJson(line, JsonObject::class.java)
                val requestId = request.get("id")?.let { if (it.isJsonPrimitive) it.asString else null } ?: request.get("id")?.toString()?.replace("\"", "")
                reqId = requestId
                val method = request.get("method")?.let { if (it.isJsonPrimitive) it.asString else null }
                if (method == null) {
                    if (requestId != null) {
                        val errObj = JsonObject()
                        errObj.addProperty("id", requestId)
                        errObj.addProperty("error", "Missing method")
                        synchronized(outLock) { cleanOut.println(gson.toJson(errObj)) }
                    }
                    return@launch
                }
                val methodArgs = request.getAsJsonObject("args") ?: JsonObject()

                fun getSafeString(key: String): String =
                    methodArgs.get(key)?.let { if (it.isJsonPrimitive) it.asString else "" } ?: ""

                fun getSafeInt(key: String, default: Int): Int =
                    methodArgs.get(key)?.let { if (it.isJsonPrimitive && it.asJsonPrimitive.isNumber) it.asInt else default } ?: default

                fun getSafeBoolean(key: String, default: Boolean): Boolean =
                    methodArgs.get(key)?.let { if (it.isJsonPrimitive && it.asJsonPrimitive.isBoolean) it.asBoolean else default } ?: default

                if (method == "webviewEvent") {
                    DesktopWebViewBridge.handleHostEvent(methodArgs)
                    return@launch
                }

                if (method == "cancel") {
                    val targetId = getSafeString("id")
                    if (targetId.isNotEmpty()) {
                        activeJobs.remove(targetId)?.cancel()
                        
                        try {
                           val client = Injekt.get<okhttp3.OkHttpClient>()
                           val calls = client.dispatcher.queuedCalls() + client.dispatcher.runningCalls()
                           calls.forEach { call ->
                               if (call.request().tag(String::class.java) == targetId) {
                                   call.cancel()
                                   System.err.println("[RPC] Forcibly cancelled OkHttp call for: $targetId")
                               }
                           }
                        } catch (e: Exception) {
                            System.err.println("[RPC] Error cancelling OkHttp calls: ${e.message}")
                        }
                        
                        System.err.println("[RPC] Cancelled request: $targetId")
                    }
                    return@launch
                }

                if (requestId != null) {
                    activeJobs[requestId] = coroutineContext[Job]!!
                }

                fun sendResponse(data: Any?, status: String? = null) {
                    if (requestId == null) return
                    val responseObj = JsonObject()
                    responseObj.addProperty("id", requestId)
                    if (status != null) responseObj.addProperty("status", status)
                    
                    try {
                        val decoded = if (data is String) {
                             try { gson.fromJson(data, JsonElement::class.java) } catch (e: Exception) { com.google.gson.JsonPrimitive(data) }
                        } else {
                             gson.toJsonTree(data)
                        }
                        responseObj.add("data", decoded)
                    } catch (e: Exception) {
                        responseObj.addProperty("data", data.toString())
                    }
                    
                    synchronized(outLock) {
                        cleanOut.println(gson.toJson(responseObj))
                    }
                }

                val ioContext = if (requestId != null) {
                    Dispatchers.IO + eu.kanade.tachiyomi.network.RequestTag.threadLocalId.asContextElement(requestId)
                } else {
                    Dispatchers.IO
                }

                val resultData = withContext(ioContext) {
                    DesktopExtensionLoader.executeMethod(method, methodArgs) { partialData ->
                        sendResponse(partialData, "partial")
                    }
                }

                if (requestId != null) {
                    if (resultData == "completed") {
                        sendResponse(null, "completed")
                    } else {
                        sendResponse(resultData)
                    }
                    activeJobs.remove(requestId)
                } else {
                    synchronized(outLock) {
                        cleanOut.println(resultData)
                    }
                }
            } catch (e: CancellationException) {
                if (reqId != null) activeJobs.remove(reqId)
            } catch (e: Throwable) {
                if (reqId != null) activeJobs.remove(reqId)
                System.err.println("[RPC] Error processing line: $line")
                e.printStackTrace()
                
                val errorResponse = JsonObject()
                if (reqId != null) {
                    errorResponse.addProperty("id", reqId)
                }
                errorResponse.addProperty("error", e.message ?: e.toString())
                
                synchronized(outLock) {
                    cleanOut.println(gson.toJson(errorResponse))
                }
            }
        }
    }
    try {
        NetworkHelper.flushPersistedStateNow()
    } catch (_: Throwable) {}
}
