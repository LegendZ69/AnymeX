package eu.kanade.tachiyomi.network.interceptor

import android.content.Context
import eu.kanade.tachiyomi.network.BridgeDns
import eu.kanade.tachiyomi.network.NetworkHelper
import okhttp3.Interceptor
import okhttp3.Response
import java.io.IOException
import java.util.Locale

open class CloudflareInterceptor @JvmOverloads constructor(
    context: Context? = null
) : WebViewInterceptor(context) {

    companion object {
        private val inFlightIpFamilyRetry = ThreadLocal.withInitial { HashSet<String>() }
    }

    private fun isCloudflareChallengeResponse(response: Response, snippet: String): Boolean {
        if (response.code != 403 && response.code != 503) return false
        val server = response.header("server")?.lowercase().orEmpty()
        val cfMitigated = response.header("cf-mitigated")?.lowercase().orEmpty()
        val isCloudflareServer = server.contains("cloudflare") || response.header("cf-ray") != null
        return cfMitigated == "challenge" ||
            (isCloudflareServer && (
                snippet.contains("Just a moment...", ignoreCase = true) ||
                    snippet.contains("challenge-platform", ignoreCase = true) ||
                    snippet.contains("cf-browser-verification", ignoreCase = true) ||
                    snippet.contains("Attention Required! | Cloudflare", ignoreCase = true) ||
                    snippet.contains("cf_chl_", ignoreCase = true)
                ))
    }

    private fun peekHtmlSnippet(response: Response): String {
        val contentType = response.header("content-type")?.lowercase().orEmpty()
        val isHtml = contentType.isEmpty() || contentType.contains("text/html")
        return if (isHtml) {
            try {
                response.peekBody(16384L).string()
            } catch (_: Throwable) {
                ""
            }
        } else {
            ""
        }
    }

    override fun intercept(chain: Interceptor.Chain): Response {
        val request = chain.request()
        val response = chain.proceed(request)

        if (response.code != 403 && response.code != 503) {
            return response
        }

        val snippet = peekHtmlSnippet(response)
        val isCloudflareChallenge = isCloudflareChallengeResponse(response, snippet)

        if (isCloudflareChallenge) {
            val host = request.url.host.lowercase(Locale.ROOT)
            val activeRetries = inFlightIpFamilyRetry.get()
            // On dual-stack IPv4+IPv6 networks, macOS WKWebView may have solved
            // Cloudflare over IPv6 while JVM OkHttp connected over IPv4 (or vice
            // versa). Cloudflare binds cf_clearance to the client IP, so if we
            // already hold a valid user cf_clearance cookie for this host and both
            // address families exist, retry once on the alternate IP family.
            if (!activeRetries.contains(host) &&
                NetworkHelper.hasClearanceCookie(request.url) &&
                BridgeDns.hasBothAddressFamilies(host) &&
                BridgeDns.flipPreferredAddressFamily(host)
            ) {
                response.close()
                NetworkHelper.evictConnectionPoolsOnly()
                activeRetries.add(host)
                try {
                    val retryResponse = chain.proceed(request)
                    if (retryResponse.code != 403 && retryResponse.code != 503) {
                        return retryResponse
                    }
                    val retrySnippet = peekHtmlSnippet(retryResponse)
                    if (!isCloudflareChallengeResponse(retryResponse, retrySnippet)) {
                        return retryResponse
                    }
                    retryResponse.close()
                    BridgeDns.clearPreferredAddressFamily(host)
                    throw IOException("Cloudflare verification required")
                } finally {
                    activeRetries.remove(host)
                }
            }

            response.close()
            throw IOException("Cloudflare verification required")
        }

        if (response.code == 403 && snippet.isNotEmpty()) {
            if (snippet.contains("アクセスを制限しております") ||
                snippet.contains("一部の通信環境からのアクセスを制限") ||
                snippet.contains("support.comici.jp")
            ) {
                response.close()
                throw IOException("Region restricted (Japan IP required)")
            }
            if (snippet.contains("メンテナンス中")) {
                response.close()
                throw IOException("Site under maintenance")
            }
        }

        return response
    }
}
