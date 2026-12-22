package eu.kanade.tachiyomi.network

import android.content.Context
import android.webkit.CookieManager as WebKitCookieManager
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
import okhttp3.Response
import java.io.File
import java.net.HttpCookie
import java.net.URI
import java.util.Locale
import java.util.concurrent.TimeUnit

class NetworkHelper(
    context: android.content.Context
) {
    companion object {
        data class CookieInput(
            val name: String,
            val value: String,
            val domain: String? = null,
            val path: String? = null,
            val isSecure: Boolean = false,
            val isHttpOnly: Boolean = false,
            val expiresEpochMs: Long? = null,
        )

        val sharedCookieManager = java.net.CookieManager().apply {
            setCookiePolicy(java.net.CookiePolicy.ACCEPT_ALL)
        }

        private val cookieStoreLock = Any()

        fun defaultUserAgentProvider() =
            System.getProperty("anymex.ua.default")?.takeIf { it.isNotBlank() }
                ?: "Mozilla/5.0 (Linux; Android 13; Pixel 6) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36"

        fun setUserAgent(url: String?, userAgent: String) {
            if (userAgent.isBlank()) return
            if (url.isNullOrBlank()) {
                System.setProperty("anymex.ua.default", userAgent)
                return
            }
            val host = try {
                URI(url).host?.lowercase(Locale.ROOT)
            } catch (_: Exception) {
                null
            } ?: url.trim().lowercase(Locale.ROOT)
            if (host.isNotEmpty()) {
                System.setProperty("anymex.ua.$host", userAgent)
            }
        }

        fun getUserAgentForHost(host: String): String? {
            val cleanHost = host.trim().lowercase(Locale.ROOT)
            if (cleanHost.isEmpty()) return null
            val parts = cleanHost.split(".")
            for (i in 0 until parts.size) {
                val candidate = parts.subList(i, parts.size).joinToString(".")
                if (candidate.isEmpty()) continue
                val ua = System.getProperty("anymex.ua.$candidate")
                if (!ua.isNullOrBlank()) return ua
                if (parts.size - i <= 2) break
            }
            return null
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
        ): Int {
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

                    // Preserve exact domain when structured metadata is supplied; for legacy
                    // flat Cookie headers without domain attributes, allow subdomain matching
                    // so API subdomains (e.g. api.example.com) receive the session cookies.
                    val domain = normalizeCookieDomain(
                        rawDomain = item.domain,
                        fallbackHost = fallbackHost,
                        allowSubdomainsByDefault = structuredCookies.isEmpty(),
                    )
                    val path = item.path?.trim()?.takeIf { it.startsWith("/") } ?: "/"

                    val httpCookie = try {
                        HttpCookie(name, value).apply {
                            version = 0
                            this.domain = domain
                            this.path = path
                            secure = item.isSecure
                            isHttpOnly = item.isHttpOnly
                            if (item.expiresEpochMs != null) {
                                val remainingSeconds = (item.expiresEpochMs - nowMs) / 1000L
                                if (remainingSeconds <= 0L) {
                                    // Already expired; skip injecting.
                                    maxAge = 0L
                                } else {
                                    maxAge = remainingSeconds
                                }
                            } else {
                                // Keep alive in memory for the session (do not expire).
                                maxAge = -1L
                            }
                        }
                    } catch (e: Exception) {
                        System.err.println("[WARN] Skipping invalid cookie '$name' for $url: ${e.message}")
                        continue
                    }

                    if (httpCookie.hasExpired()) continue

                    val cleanHost = domain.removePrefix(".")
                    val cookieUri = try {
                        URI("$scheme://$cleanHost$path")
                    } catch (_: Exception) {
                        uri
                    }

                    // Remove any stale duplicate (including older cookies with null domain/path).
                    val toRemove = store.cookies.filter { existing ->
                        existing.name.equals(name, ignoreCase = false) &&
                            (existing.domain == null ||
                                existing.domain.removePrefix(".").equals(cleanHost, ignoreCase = true)) &&
                            (existing.path == null || existing.path == path)
                    }
                    for (stale in toRemove) {
                        try {
                            store.remove(cookieUri, stale)
                            store.remove(uri, stale)
                            store.remove(null, stale)
                        } catch (_: Exception) {}
                    }

                    store.add(cookieUri, httpCookie)
                    webKitCookies.setCookiePair(domain, name, value)
                    injected++
                }
            }
            return injected
        }

        fun clearCookies(url: String? = null) {
            synchronized(cookieStoreLock) {
                val store = sharedCookieManager.cookieStore
                if (url.isNullOrBlank()) {
                    store.removeAll()
                    WebKitCookieManager.getInstance().removeAllCookies(null)
                    val keys = System.getProperties().stringPropertyNames()
                        .filter { it.startsWith("anymex.ua.") && it != "anymex.ua.default" }
                    keys.forEach { System.clearProperty(it) }
                    return
                }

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
                WebKitCookieManager.getInstance().removeCookiesForUrl(url)
                System.clearProperty("anymex.ua.$host")
                System.clearProperty("anymex.ua.$cleanHost")
            }
        }

        fun loadCookiesForUrl(url: HttpUrl): List<Cookie> {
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
            if (cookies.isEmpty()) return
            val uri = try { url.toUri() } catch (_: Exception) { URI(url.toString()) }
            val scheme = url.scheme.lowercase(Locale.ROOT).ifBlank { "https" }
            val nowMs = System.currentTimeMillis()
            val webKitCookies = WebKitCookieManager.getInstance()

            try {
                synchronized(cookieStoreLock) {
                    val store = sharedCookieManager.cookieStore
                    for (cookie in cookies) {
                        val cleanDomain = cookie.domain.trim().lowercase(Locale.ROOT).removePrefix(".")
                        val domain = if (cookie.hostOnly) cleanDomain else ".$cleanDomain"
                        val path = cookie.path.takeIf { it.startsWith("/") } ?: "/"
                        val cookieUri = try {
                            URI("$scheme://$cleanDomain$path")
                        } catch (_: Exception) {
                            uri
                        }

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

                        if (cookie.persistent && cookie.expiresAt <= nowMs) {
                            webKitCookies.removeCookiePair(domain, cookie.name)
                            continue
                        }

                        try {
                            val httpCookie = HttpCookie(cookie.name, cookie.value).apply {
                                version = 0
                                this.domain = domain
                                this.path = path
                                secure = cookie.secure
                                isHttpOnly = cookie.httpOnly
                                maxAge = if (cookie.persistent) {
                                    ((cookie.expiresAt - nowMs) / 1000L).coerceAtLeast(1L)
                                } else {
                                    -1L
                                }
                            }
                            store.add(cookieUri, httpCookie)
                            webKitCookies.setCookiePair(domain, cookie.name, cookie.value)
                        } catch (_: Exception) {
                            sharedCookieManager.put(uri, mapOf("Set-Cookie" to listOf(cookie.toString())))
                            webKitCookies.setCookiePair(domain, cookie.name, cookie.value)
                        }
                    }
                }
            } catch (e: Exception) {
                System.err.println("[WARN] Failed to save cookies for ${url.host}: ${e.message}")
            }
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
                    val request = chain.request()
                    val customUa = getUserAgentForHost(request.url.host)
                    return if (!customUa.isNullOrEmpty()) {
                        val newRequest = request.newBuilder()
                            .header("User-Agent", customUa)
                            .build()
                        chain.proceed(newRequest)
                    } else {
                        chain.proceed(request)
                    }
                }
            })
            // Leave Accept-Encoding unset on the default client so:
            // 1. OkHttp's BridgeInterceptor transparently handles gzip BEFORE
            //    extension application interceptors (such as image descramblers
            //    like Corona EX) read the response body.
            // 2. Keiyoushi extensions that attach their own CompressionInterceptor
            //    (and assert IgnoreGzipInterceptor/BrotliInterceptor are absent
            //    from networkInterceptors) work without conflict.
        builder.build()
    }

    /**
     * @deprecated Since extension-lib 1.5
     */
    @Deprecated("The regular client handles Cloudflare by default")
    @Suppress("UNUSED")
    val cloudflareClient: OkHttpClient = client
}
