package eu.kanade.tachiyomi.network

import android.content.Context
import android.webkit.CookieManager as WebKitCookieManager
import com.google.gson.Gson
import com.google.gson.JsonArray
import com.google.gson.JsonObject
import eu.kanade.tachiyomi.network.interceptor.CloudflareInterceptor
import eu.kanade.tachiyomi.network.interceptor.UncaughtExceptionInterceptor
import eu.kanade.tachiyomi.network.interceptor.UserAgentInterceptor
import okhttp3.Cache
import okhttp3.ConnectionSpec
import okhttp3.Cookie
import okhttp3.CookieJar
import okhttp3.HttpUrl
import okhttp3.Interceptor
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import java.io.File
import java.net.HttpCookie
import java.net.URI
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit

class NetworkHelper(
    context: android.content.Context
) {
    companion object {
        const val FALLBACK_DEFAULT_UA =
            "Mozilla/5.0 (Linux; Android 13; Pixel 6) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36"

        data class CookieInput(
            val name: String,
            val value: String,
            val domain: String? = null,
            val path: String? = null,
            val isSecure: Boolean = false,
            val isHttpOnly: Boolean = false,
            val expiresEpochMs: Long? = null,
            val updatedAtMs: Long? = null,
        )

        private data class PersistedCookieRecord(
            val name: String,
            val value: String,
            val domain: String,
            val path: String,
            val isSecure: Boolean,
            val isHttpOnly: Boolean,
            val expiresEpochMs: Long?,
            val updatedAtMs: Long,
        ) {
            fun isExpired(nowMs: Long): Boolean =
                expiresEpochMs != null && expiresEpochMs <= nowMs
        }

        val sharedCookieManager = java.net.CookieManager().apply {
            setCookiePolicy(java.net.CookiePolicy.ACCEPT_ALL)
        }

        private val gson = Gson()
        private val cookieStoreLock = Any()
        private val cookieRecords = LinkedHashMap<String, PersistedCookieRecord>()
        private val persistedUserAgents = ConcurrentHashMap<String, String>()
        private val activeClients = CopyOnWriteArrayList<OkHttpClient>()
        private val persistExecutor = Executors.newSingleThreadScheduledExecutor { r ->
            Thread(r, "AnymeX-NetworkStatePersist").apply { isDaemon = true }
        }
        @Volatile
        private var pendingPersistTask: ScheduledFuture<*>? = null
        @Volatile
        private var persistedStateLoaded = false

        private val networkStateFile: File by lazy {
            val dir = File(System.getProperty("user.home"), "Documents/AnymeX/ExtensionData")
            if (!dir.exists()) {
                try { dir.mkdirs() } catch (_: Exception) {}
            }
            File(dir, "network_state.json")
        }

        init {
            ensurePersistedStateLoaded()
            try {
                Runtime.getRuntime().addShutdownHook(Thread {
                    flushPersistedStateNow()
                })
            } catch (_: Throwable) {}
        }

        fun registerClient(client: OkHttpClient) {
            if (!activeClients.contains(client)) {
                activeClients.add(client)
            }
        }

        fun evictConnectionPoolsOnly() {
            for (c in activeClients) {
                try {
                    c.connectionPool.evictAll()
                } catch (_: Exception) {}
            }
        }

        fun resetConnections() {
            evictConnectionPoolsOnly()
            BridgeDns.resetConnections()
            System.err.println("[NetworkHelper] Evicted OkHttp connection pools and reset DNS cache")
        }

        private fun cookieRecordKey(domain: String, path: String, name: String): String {
            val cleanDomain = domain.trim().lowercase(Locale.ROOT).removePrefix(".")
            val cleanPath = if (path.startsWith("/")) path else "/$path"
            return "$cleanDomain|$cleanPath|$name"
        }

        private fun ensurePersistedStateLoaded() {
            if (persistedStateLoaded) return
            synchronized(cookieStoreLock) {
                if (persistedStateLoaded) return
                persistedStateLoaded = true
                try {
                    val file = networkStateFile
                    if (!file.exists() || !file.isFile) return
                    val text = file.readText(Charsets.UTF_8)
                    if (text.isBlank()) return
                    val root = gson.fromJson(text, JsonObject::class.java) ?: return
                    val nowMs = System.currentTimeMillis()

                    root.getAsJsonObject("userAgents")?.entrySet()?.forEach { (host, el) ->
                        val ua = el?.takeIf { it.isJsonPrimitive }?.asString?.trim().orEmpty()
                        if (host.isNotBlank() && ua.isNotBlank()) {
                            if (host == "default") {
                                if (System.getProperty("anymex.ua.default").isNullOrBlank()) {
                                    System.setProperty("anymex.ua.default", ua)
                                    System.setProperty("http.agent", ua)
                                }
                                persistedUserAgents["default"] = ua
                            } else {
                                val normalized = host.trim().lowercase(Locale.ROOT)
                                if (System.getProperty("anymex.ua.$normalized").isNullOrBlank()) {
                                    System.setProperty("anymex.ua.$normalized", ua)
                                }
                                persistedUserAgents[normalized] = ua
                            }
                        }
                    }

                    val cookiesArr = root.getAsJsonArray("cookies")
                    var restoredCount = 0
                    if (cookiesArr != null) {
                        val store = sharedCookieManager.cookieStore
                        val webKitCookies = WebKitCookieManager.getInstance()
                        for (el in cookiesArr) {
                            if (!el.isJsonObject) continue
                            val obj = el.asJsonObject
                            val name = obj.get("name")?.takeIf { it.isJsonPrimitive }?.asString?.trim().orEmpty()
                            if (name.isEmpty()) continue
                            val value = obj.get("value")?.takeIf { it.isJsonPrimitive }?.asString ?: ""
                            val domain = obj.get("domain")?.takeIf { it.isJsonPrimitive }?.asString?.trim()?.lowercase(Locale.ROOT).orEmpty()
                            if (domain.isEmpty()) continue
                            val path = obj.get("path")?.takeIf { it.isJsonPrimitive }?.asString?.trim()?.takeIf { it.startsWith("/") } ?: "/"
                            val isSecure = obj.get("isSecure")?.takeIf { it.isJsonPrimitive && it.asJsonPrimitive.isBoolean }?.asBoolean ?: false
                            val isHttpOnly = obj.get("isHttpOnly")?.takeIf { it.isJsonPrimitive && it.asJsonPrimitive.isBoolean }?.asBoolean ?: false
                            val expiresEpochMs = obj.get("expires")?.takeIf { it.isJsonPrimitive && it.asJsonPrimitive.isNumber }?.asLong
                            val updatedAtMs = obj.get("updatedAtMs")?.takeIf { it.isJsonPrimitive && it.asJsonPrimitive.isNumber }?.asLong ?: nowMs

                            if (expiresEpochMs != null && expiresEpochMs <= nowMs) continue

                            val record = PersistedCookieRecord(
                                name = name,
                                value = value,
                                domain = domain,
                                path = path,
                                isSecure = isSecure,
                                isHttpOnly = isHttpOnly,
                                expiresEpochMs = expiresEpochMs,
                                updatedAtMs = updatedAtMs,
                            )
                            val key = cookieRecordKey(domain, path, name)
                            cookieRecords[key] = record
                            addRecordToStoresLocked(store, webKitCookies, record, "https", null, nowMs)
                            restoredCount++
                        }
                    }
                    if (restoredCount > 0 || persistedUserAgents.isNotEmpty()) {
                        System.err.println("[NetworkHelper] Restored $restoredCount persisted cookie(s) and ${persistedUserAgents.size} UA(s) from disk")
                    }
                } catch (e: Throwable) {
                    System.err.println("[WARN] Failed to load persisted network state: ${e.message}")
                }
            }
        }

        private fun addRecordToStoresLocked(
            store: java.net.CookieStore,
            webKitCookies: WebKitCookieManager,
            record: PersistedCookieRecord,
            scheme: String,
            fallbackUri: URI?,
            nowMs: Long,
        ): Boolean {
            val httpCookie = try {
                HttpCookie(record.name, record.value).apply {
                    version = 0
                    this.domain = record.domain
                    this.path = record.path
                    secure = record.isSecure
                    isHttpOnly = record.isHttpOnly
                    maxAge = if (record.expiresEpochMs != null) {
                        val remainingSeconds = (record.expiresEpochMs - nowMs) / 1000L
                        if (remainingSeconds <= 0L) 0L else remainingSeconds
                    } else {
                        -1L
                    }
                }
            } catch (e: Exception) {
                System.err.println("[WARN] Skipping invalid cookie '${record.name}' for ${record.domain}: ${e.message}")
                return false
            }

            if (httpCookie.hasExpired()) return false

            val cleanHost = record.domain.removePrefix(".")
            val cookieUri = try {
                URI("$scheme://$cleanHost${record.path}")
            } catch (_: Exception) {
                fallbackUri ?: URI("https://$cleanHost/")
            }

            val toRemove = store.cookies.filter { existing ->
                existing.name == record.name &&
                    (existing.domain == null ||
                        existing.domain.removePrefix(".").equals(cleanHost, ignoreCase = true)) &&
                    (existing.path == null || existing.path == record.path)
            }
            for (stale in toRemove) {
                try {
                    store.remove(cookieUri, stale)
                    if (fallbackUri != null) store.remove(fallbackUri, stale)
                    store.remove(null, stale)
                } catch (_: Exception) {}
            }

            store.add(cookieUri, httpCookie)
            webKitCookies.setCookiePair(record.domain, record.name, record.value)
            return true
        }

        private fun schedulePersistState() {
            try {
                pendingPersistTask?.cancel(false)
                pendingPersistTask = persistExecutor.schedule(
                    { flushPersistedStateNow() },
                    250L,
                    TimeUnit.MILLISECONDS,
                )
            } catch (_: Throwable) {}
        }

        fun flushPersistedStateNow() {
            try {
                pendingPersistTask?.cancel(false)
                pendingPersistTask = null
            } catch (_: Throwable) {}

            val payloadJson = synchronized(cookieStoreLock) {
                if (!persistedStateLoaded) return
                val nowMs = System.currentTimeMillis()
                cookieRecords.entries.removeIf { (_, rec) -> rec.isExpired(nowMs) }

                val root = JsonObject()
                val uaObj = JsonObject()
                for ((k, v) in persistedUserAgents) {
                    if (k.isNotBlank() && v.isNotBlank()) {
                        uaObj.addProperty(k, v)
                    }
                }
                root.add("userAgents", uaObj)

                val cookiesArr = JsonArray()
                for (rec in cookieRecords.values) {
                    if (rec.isExpired(nowMs)) continue
                    val obj = JsonObject().apply {
                        addProperty("name", rec.name)
                        addProperty("value", rec.value)
                        addProperty("domain", rec.domain)
                        addProperty("path", rec.path)
                        addProperty("isSecure", rec.isSecure)
                        addProperty("isHttpOnly", rec.isHttpOnly)
                        if (rec.expiresEpochMs != null) {
                            addProperty("expires", rec.expiresEpochMs)
                        }
                        addProperty("updatedAtMs", rec.updatedAtMs)
                    }
                    cookiesArr.add(obj)
                }
                root.add("cookies", cookiesArr)
                gson.toJson(root)
            }

            try {
                val target = networkStateFile
                target.parentFile?.let { if (!it.exists()) it.mkdirs() }
                val tmp = File(target.parentFile, "${target.name}.tmp")
                tmp.writeText(payloadJson, Charsets.UTF_8)
                try {
                    Files.move(
                        tmp.toPath(),
                        target.toPath(),
                        StandardCopyOption.REPLACE_EXISTING,
                        StandardCopyOption.ATOMIC_MOVE,
                    )
                } catch (_: Throwable) {
                    try {
                        Files.move(tmp.toPath(), target.toPath(), StandardCopyOption.REPLACE_EXISTING)
                    } catch (_: Throwable) {
                        tmp.renameTo(target)
                    }
                }
            } catch (e: Throwable) {
                System.err.println("[WARN] Failed to persist network state: ${e.message}")
            }
        }

        fun exportNetworkStateJson(): String {
            ensurePersistedStateLoaded()
            return synchronized(cookieStoreLock) {
                val nowMs = System.currentTimeMillis()
                cookieRecords.entries.removeIf { (_, rec) -> rec.isExpired(nowMs) }
                val root = JsonObject()
                val uaObj = JsonObject()
                for ((k, v) in persistedUserAgents) {
                    if (k.isNotBlank() && v.isNotBlank()) {
                        uaObj.addProperty(k, v)
                    }
                }
                root.add("userAgents", uaObj)

                val cookiesArr = JsonArray()
                for (rec in cookieRecords.values) {
                    if (rec.isExpired(nowMs)) continue
                    val obj = JsonObject().apply {
                        addProperty("name", rec.name)
                        addProperty("value", rec.value)
                        addProperty("domain", rec.domain)
                        addProperty("path", rec.path)
                        addProperty("isSecure", rec.isSecure)
                        addProperty("isHttpOnly", rec.isHttpOnly)
                        if (rec.expiresEpochMs != null) {
                            addProperty("expires", rec.expiresEpochMs)
                        }
                        addProperty("updatedAtMs", rec.updatedAtMs)
                    }
                    cookiesArr.add(obj)
                }
                root.add("cookies", cookiesArr)
                gson.toJson(root)
            }
        }

        fun defaultUserAgentProvider(): String {
            ensurePersistedStateLoaded()
            return System.getProperty("anymex.ua.default")?.takeIf { it.isNotBlank() }
                ?: FALLBACK_DEFAULT_UA
        }

        fun setUserAgent(url: String?, userAgent: String, onlyIfMissing: Boolean = false) {
            ensurePersistedStateLoaded()
            val cleanUa = userAgent.trim()
            if (cleanUa.isEmpty()) return
            if (url.isNullOrBlank()) {
                if (onlyIfMissing && !System.getProperty("anymex.ua.default").isNullOrBlank()) {
                    return
                }
                System.setProperty("anymex.ua.default", cleanUa)
                System.setProperty("http.agent", cleanUa)
                persistedUserAgents["default"] = cleanUa
                flushPersistedStateNow()
                return
            }
            val host = try {
                URI(url).host?.lowercase(Locale.ROOT)
            } catch (_: Exception) {
                null
            } ?: url.trim().lowercase(Locale.ROOT).removePrefix(".")
            if (host.isNotEmpty()) {
                var changed = false
                if (!onlyIfMissing || System.getProperty("anymex.ua.$host").isNullOrBlank()) {
                    System.setProperty("anymex.ua.$host", cleanUa)
                    persistedUserAgents[host] = cleanUa
                    changed = true
                }
                val bare = host.removePrefix("www.")
                if (bare != host && bare.contains(".")) {
                    if (!onlyIfMissing || System.getProperty("anymex.ua.$bare").isNullOrBlank()) {
                        System.setProperty("anymex.ua.$bare", cleanUa)
                        persistedUserAgents[bare] = cleanUa
                        changed = true
                    }
                }
                if (changed) {
                    flushPersistedStateNow()
                }
            }
        }

        fun getUserAgentForHost(host: String): String? {
            ensurePersistedStateLoaded()
            val cleanHost = host.trim().lowercase(Locale.ROOT).removePrefix(".")
            if (cleanHost.isEmpty()) return null
            val parts = cleanHost.split(".")
            for (i in 0 until parts.size) {
                val candidate = parts.subList(i, parts.size).joinToString(".")
                if (candidate.isEmpty()) continue
                val ua = System.getProperty("anymex.ua.$candidate")
                if (!ua.isNullOrBlank()) return ua
                if (parts.size - i <= 2) break
            }
            val bare = cleanHost.removePrefix("www.")
            if (bare.isNotEmpty()) {
                val wwwUa = System.getProperty("anymex.ua.www.$bare")
                if (!wwwUa.isNullOrBlank()) return wwwUa
            }
            return null
        }

        fun applyUserAgentToRequest(request: Request): Request {
            val customUa = getUserAgentForHost(request.url.host)
            if (!customUa.isNullOrBlank()) {
                return if (request.header("User-Agent") == customUa) {
                    request
                } else {
                    request.newBuilder().header("User-Agent", customUa).build()
                }
            }
            val existingUa = request.header("User-Agent")
            val configuredDefault = System.getProperty("anymex.ua.default")?.takeIf { it.isNotBlank() }
            if (configuredDefault != null &&
                (existingUa.isNullOrBlank() ||
                    existingUa == FALLBACK_DEFAULT_UA ||
                    existingUa.startsWith("okhttp/", ignoreCase = true))
            ) {
                return request.newBuilder().header("User-Agent", configuredDefault).build()
            }
            return request
        }

        private fun normalizeCookieDomain(rawDomain: String?, fallbackHost: String, allowSubdomainsByDefault: Boolean): String {
            val cleaned = rawDomain?.trim()?.lowercase(Locale.ROOT).orEmpty()
            if (cleaned.isNotEmpty()) {
                return cleaned
            }
            val host = fallbackHost.trim().lowercase(Locale.ROOT)
            return if (allowSubdomainsByDefault && host.contains(".") && !host.startsWith(".")) {
                ".$host"
            } else {
                host
            }
        }

        private fun domainMatches(requestHost: String, cookieDomain: String?): Boolean {
            val host = requestHost.trim().lowercase(Locale.ROOT)
            val raw = cookieDomain?.trim()?.lowercase(Locale.ROOT).orEmpty()
            if (host.isEmpty() || raw.isEmpty()) return false
            val isWildcard = raw.startsWith(".")
            val cleanDomain = if (isWildcard) raw.substring(1) else raw
            if (host == cleanDomain) return true
            if (isWildcard && host.endsWith(".$cleanDomain")) return true
            return false
        }

        private fun pathMatches(requestPath: String, cookiePath: String?): Boolean {
            val req = if (requestPath.isEmpty()) "/" else requestPath
            val path = if (cookiePath.isNullOrEmpty()) "/" else cookiePath
            if (req == path) return true
            if (!req.startsWith(path)) return false
            if (path.endsWith("/")) return true
            return req.length > path.length && req[path.length] == '/'
        }

        fun setCookies(
            url: String,
            cookieString: String = "",
            structuredCookies: List<CookieInput> = emptyList(),
            onlyIfNewer: Boolean = false,
        ): Int {
            ensurePersistedStateLoaded()
            val uri = URI(url)
            val fallbackHost = uri.host?.lowercase(Locale.ROOT) ?: return 0
            val scheme = uri.scheme?.lowercase(Locale.ROOT).takeIf { !it.isNullOrBlank() } ?: "https"

            val items = mutableListOf<CookieInput>()
            if (structuredCookies.isNotEmpty()) {
                items.addAll(structuredCookies)
            } else if (cookieString.isNotBlank()) {
                cookieString.split(";").forEach { part ->
                    val trimmed = part.trim()
                    if (trimmed.isEmpty()) return@forEach
                    val eq = trimmed.indexOf('=')
                    if (eq <= 0) return@forEach
                    val name = trimmed.substring(0, eq).trim()
                    val value = trimmed.substring(eq + 1).trim()
                    if (name.isEmpty()) return@forEach
                    items.add(
                        CookieInput(
                            name = name,
                            value = value,
                            domain = null,
                            path = "/",
                        ),
                    )
                }
            }

            if (items.isEmpty()) return 0

            val nowMs = System.currentTimeMillis()
            var injected = 0
            val webKitCookies = WebKitCookieManager.getInstance()

            synchronized(cookieStoreLock) {
                val store = sharedCookieManager.cookieStore
                for (item in items) {
                    val name = item.name.trim()
                    if (name.isEmpty()) continue
                    val value = item.value

                    val domain = normalizeCookieDomain(
                        rawDomain = item.domain,
                        fallbackHost = fallbackHost,
                        allowSubdomainsByDefault = structuredCookies.isEmpty(),
                    )
                    val path = item.path?.trim()?.takeIf { it.startsWith("/") } ?: "/"
                    if (item.expiresEpochMs != null && item.expiresEpochMs <= nowMs) continue

                    val incomingUpdatedAt = item.updatedAtMs ?: nowMs
                    val recordKey = cookieRecordKey(domain, path, name)
                    if (onlyIfNewer) {
                        val existingRec = cookieRecords[recordKey]
                        if (existingRec != null &&
                            !existingRec.isExpired(nowMs) &&
                            existingRec.updatedAtMs >= incomingUpdatedAt
                        ) {
                            continue
                        }
                    }

                    val record = PersistedCookieRecord(
                        name = name,
                        value = value,
                        domain = domain,
                        path = path,
                        isSecure = item.isSecure,
                        isHttpOnly = item.isHttpOnly,
                        expiresEpochMs = item.expiresEpochMs,
                        updatedAtMs = incomingUpdatedAt,
                    )

                    if (addRecordToStoresLocked(store, webKitCookies, record, scheme, uri, nowMs)) {
                        cookieRecords[recordKey] = record
                        injected++
                    }
                }
            }
            if (injected > 0) {
                flushPersistedStateNow()
            }
            return injected
        }

        fun saveResponseCookies(url: HttpUrl, cookies: List<Cookie>) {
            ensurePersistedStateLoaded()
            if (cookies.isEmpty()) return
            val uri = try { url.toUri() } catch (_: Exception) { URI(url.toString()) }
            val scheme = url.scheme.lowercase(Locale.ROOT).ifBlank { "https" }
            val nowMs = System.currentTimeMillis()
            val webKitCookies = WebKitCookieManager.getInstance()
            var mutated = false

            try {
                synchronized(cookieStoreLock) {
                    val store = sharedCookieManager.cookieStore
                    for (cookie in cookies) {
                        val cleanDomain = cookie.domain.trim().lowercase(Locale.ROOT).removePrefix(".")
                        val domain = if (cookie.hostOnly) cleanDomain else ".$cleanDomain"
                        val path = cookie.path.takeIf { it.startsWith("/") } ?: "/"
                        val recordKey = cookieRecordKey(domain, path, cookie.name)
                        val cookieUri = try {
                            URI("$scheme://$cleanDomain$path")
                        } catch (_: Exception) {
                            uri
                        }

                        if (cookie.persistent && cookie.expiresAt <= nowMs) {
                            val toRemove = store.cookies.filter { existing ->
                                existing.name == cookie.name &&
                                    (existing.domain == null ||
                                        existing.domain.removePrefix(".").equals(cleanDomain, ignoreCase = true)) &&
                                    (existing.path == null || existing.path == path)
                            }
                            for (stale in toRemove) {
                                try {
                                    store.remove(cookieUri, stale)
                                    store.remove(uri, stale)
                                    store.remove(null, stale)
                                } catch (_: Exception) {}
                            }
                            if (cookieRecords.remove(recordKey) != null) {
                                mutated = true
                            }
                            webKitCookies.removeCookiePair(domain, cookie.name)
                            continue
                        }

                        val expiresEpochMs = if (cookie.persistent) cookie.expiresAt else null
                        val record = PersistedCookieRecord(
                            name = cookie.name,
                            value = cookie.value,
                            domain = domain,
                            path = path,
                            isSecure = cookie.secure,
                            isHttpOnly = cookie.httpOnly,
                            expiresEpochMs = expiresEpochMs,
                            updatedAtMs = nowMs,
                        )
                        if (addRecordToStoresLocked(store, webKitCookies, record, scheme, uri, nowMs)) {
                            cookieRecords[recordKey] = record
                            mutated = true
                        }
                    }
                }
            } catch (e: Exception) {
                System.err.println("[WARN] Failed to save cookies for ${url.host}: ${e.message}")
            }

            if (mutated) {
                schedulePersistState()
            }
        }

        fun clearCookies(url: String? = null) {
            ensurePersistedStateLoaded()
            synchronized(cookieStoreLock) {
                val store = sharedCookieManager.cookieStore
                if (url.isNullOrBlank()) {
                    store.removeAll()
                    cookieRecords.clear()
                    WebKitCookieManager.getInstance().removeAllCookies(null)
                    val keys = System.getProperties().stringPropertyNames()
                        .filter { it.startsWith("anymex.ua.") && it != "anymex.ua.default" }
                    keys.forEach { System.clearProperty(it) }
                    persistedUserAgents.keys.removeIf { it != "default" }
                } else {
                    val host = try {
                        URI(url).host?.lowercase(Locale.ROOT)
                    } catch (_: Exception) {
                        url.trim().lowercase(Locale.ROOT)
                    } ?: return
                    val cleanHost = host.removePrefix("www.")

                    val matching = store.cookies.filter { cookie ->
                        val cDomain = cookie.domain?.trim()?.lowercase(Locale.ROOT)?.removePrefix(".") ?: ""
                        cDomain.isNotEmpty() && (
                            domainMatches(host, cookie.domain) ||
                                domainMatches(cDomain, cleanHost) ||
                                cDomain == cleanHost
                            )
                    }
                    for (cookie in matching) {
                        try {
                            store.remove(null, cookie)
                        } catch (_: Exception) {}
                    }
                    cookieRecords.entries.removeIf { (_, rec) ->
                        val cDomain = rec.domain.removePrefix(".")
                        domainMatches(host, rec.domain) ||
                            domainMatches(cDomain, cleanHost) ||
                            cDomain == cleanHost
                    }
                    WebKitCookieManager.getInstance().removeCookiesForUrl(url)
                    System.clearProperty("anymex.ua.$host")
                    System.clearProperty("anymex.ua.$cleanHost")
                    System.clearProperty("anymex.ua.www.$cleanHost")
                    persistedUserAgents.remove(host)
                    persistedUserAgents.remove(cleanHost)
                    persistedUserAgents.remove("www.$cleanHost")
                }
            }
            flushPersistedStateNow()
        }

        fun hasClearanceCookie(url: HttpUrl): Boolean {
            return loadCookiesForUrl(url).any {
                it.name == "cf_clearance" && it.value.isNotBlank()
            }
        }

        fun loadCookiesForUrl(url: HttpUrl): List<Cookie> {
            ensurePersistedStateLoaded()
            val host = url.host.lowercase(Locale.ROOT)
            val requestPath = url.encodedPath.ifEmpty { "/" }
            val isHttps = url.isHttps

            val (uriMatched, snapshot) = synchronized(cookieStoreLock) {
                val store = sharedCookieManager.cookieStore
                val fromUri = try {
                    store.get(url.toUri()).toSet()
                } catch (_: Exception) {
                    emptySet()
                }
                val all = LinkedHashSet<HttpCookie>()
                all.addAll(fromUri)
                all.addAll(store.cookies)
                Pair(fromUri, all.toList())
            }

            // Sort by path length descending so more specific paths take precedence.
            val matched = snapshot
                .asSequence()
                .filter { !it.hasExpired() }
                .filter { !it.secure || isHttps }
                .filter { hc ->
                    val d = hc.domain
                    if (d.isNullOrBlank()) {
                        hc in uriMatched
                    } else {
                        domainMatches(host, d)
                    }
                }
                .filter { hc -> pathMatches(requestPath, hc.path) }
                .sortedByDescending { it.path?.length ?: 1 }
                .toList()

            val result = mutableListOf<Cookie>()
            val seen = HashSet<String>()
            for (hc in matched) {
                val rawDomain = hc.domain?.trim()?.lowercase(Locale.ROOT) ?: host
                val isWildcard = rawDomain.startsWith(".")
                val cleanDomain = rawDomain.removePrefix(".").ifEmpty { host }
                val cookiePath = hc.path?.takeIf { it.startsWith("/") } ?: "/"
                val dedupeKey = "${hc.name}|$cookiePath"
                if (!seen.add(dedupeKey)) continue

                try {
                    val builder = Cookie.Builder()
                        .name(hc.name.trim())
                        .value(hc.value.trim())
                        .path(cookiePath)
                    if (isWildcard) {
                        builder.domain(cleanDomain)
                    } else {
                        builder.hostOnlyDomain(cleanDomain)
                    }
                    if (hc.secure) builder.secure()
                    if (hc.isHttpOnly) builder.httpOnly()
                    result.add(builder.build())
                } catch (e: Exception) {
                    // Fallback to Cookie.parse if value/name needs relaxed parsing
                    try {
                        val parsed = Cookie.parse(url, "${hc.name}=${hc.value}; Path=$cookiePath")
                        if (parsed != null) result.add(parsed)
                    } catch (_: Exception) {
                        System.err.println("[WARN] Failed to convert cookie '${hc.name}' for ${url.host}: ${e.message}")
                    }
                }
            }
            return result
        }
    }

    fun defaultUserAgentProvider() = Companion.defaultUserAgentProvider()

    val cookieJar = object : CookieJar {
        override fun saveFromResponse(url: HttpUrl, cookies: List<Cookie>) {
            saveResponseCookies(url, cookies)
        }

        override fun loadForRequest(url: HttpUrl): List<Cookie> {
            return try {
                loadCookiesForUrl(url)
            } catch (e: Exception) {
                System.err.println("[WARN] Failed to load cookies for ${url.host}: ${e.message}")
                emptyList()
            }
        }
    }

    var client: OkHttpClient = run {
        val dispatcher = okhttp3.Dispatcher().apply {
            maxRequests = 128
            maxRequestsPerHost = 32
        }
        val builder = OkHttpClient.Builder()
            .dns(BridgeDns)
            .dispatcher(dispatcher)
            .connectionPool(okhttp3.ConnectionPool(32, 5, TimeUnit.MINUTES))
            .cookieJar(cookieJar)
            .connectTimeout(30, TimeUnit.SECONDS)
            .readTimeout(30, TimeUnit.SECONDS)
            .writeTimeout(30, TimeUnit.SECONDS)
            .callTimeout(2, TimeUnit.MINUTES)
            .retryOnConnectionFailure(true)
            .connectionSpecs(listOf(ConnectionSpec.MODERN_TLS, ConnectionSpec.COMPATIBLE_TLS, ConnectionSpec.CLEARTEXT))
            .cache(
                Cache(
                    directory = File(context.cacheDir, "network_cache"),
                    maxSize = 5L * 1024 * 1024, // 5 MiB
                ),
            )
            .addInterceptor(UncaughtExceptionInterceptor())
            .addInterceptor(object : Interceptor {
                private val deadHostMigrations = mapOf(
                    "kagane.to" to "kagane.org",
                )

                override fun intercept(chain: Interceptor.Chain): Response {
                    val request = chain.request()
                    val oldHost = request.url.host.lowercase(Locale.ROOT)
                    val newHost = deadHostMigrations[oldHost] ?: return chain.proceed(request)
                    val newUrl = request.url.newBuilder().host(newHost).build()
                    val reqBuilder = request.newBuilder().url(newUrl)
                    for (headerName in listOf("Origin", "Referer", "Host")) {
                        val headerVal = request.header(headerName)
                        if (headerVal != null && headerVal.contains(oldHost, ignoreCase = true)) {
                            reqBuilder.header(
                                headerName,
                                headerVal.replace(oldHost, newHost, ignoreCase = true),
                            )
                        }
                    }
                    return chain.proceed(reqBuilder.build())
                }
            })
            .addInterceptor(CloudflareInterceptor(context))
            .addInterceptor(UserAgentInterceptor(::defaultUserAgentProvider))
            .addInterceptor(object : Interceptor {
                override fun intercept(chain: Interceptor.Chain): Response {
                    val id = RequestTag.get()
                    val request = if (id != null) {
                        chain.request().newBuilder()
                            .tag(String::class.java, id)
                            .build()
                    } else {
                        chain.request()
                    }
                    return chain.proceed(request)
                }
            })
            .addInterceptor(object : Interceptor {
                override fun intercept(chain: Interceptor.Chain): Response {
                    return chain.proceed(applyUserAgentToRequest(chain.request()))
                }
            })
            // Enforce synced per-host/default User-Agent right before the wire so
            // extension-added interceptors and HTTP redirects never drift from the
            // WebView UA that Cloudflare bound cf_clearance to. Leave
            // Accept-Encoding untouched so OkHttp's BridgeInterceptor and
            // Keiyoushi CompressionInterceptor work without conflict.
            .addNetworkInterceptor(object : Interceptor {
                override fun intercept(chain: Interceptor.Chain): Response {
                    return chain.proceed(applyUserAgentToRequest(chain.request()))
                }
            })
        builder.build().also { registerClient(it) }
    }

    /**
     * @deprecated Since extension-lib 1.5
     */
    @Deprecated("The regular client handles Cloudflare by default")
    @Suppress("UNUSED")
    val cloudflareClient: OkHttpClient = client
}
