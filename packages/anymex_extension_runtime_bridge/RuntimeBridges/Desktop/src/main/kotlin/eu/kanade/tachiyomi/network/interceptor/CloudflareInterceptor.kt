package eu.kanade.tachiyomi.network.interceptor

import android.content.Context
import okhttp3.Interceptor
import okhttp3.Response
import java.io.IOException

open class CloudflareInterceptor @JvmOverloads constructor(
    context: Context? = null
) : WebViewInterceptor(context) {

    override fun intercept(chain: Interceptor.Chain): Response {
        val request = chain.request()
        val response = chain.proceed(request)

        if (response.code != 403 && response.code != 503) {
            return response
        }

        val server = response.header("server")?.lowercase().orEmpty()
        val cfMitigated = response.header("cf-mitigated")?.lowercase().orEmpty()
        val contentType = response.header("content-type")?.lowercase().orEmpty()

        val isHtml = contentType.isEmpty() || contentType.contains("text/html")
        val snippet = if (isHtml) {
            try {
                response.peekBody(16384L).string()
            } catch (_: Throwable) {
                ""
            }
        } else {
            ""
        }

        val isCloudflareServer = server.contains("cloudflare") || response.header("cf-ray") != null
        val isCloudflareChallenge =
            cfMitigated == "challenge" ||
                (isCloudflareServer && (
                    snippet.contains("Just a moment...", ignoreCase = true) ||
                        snippet.contains("challenge-platform", ignoreCase = true) ||
                        snippet.contains("cf-browser-verification", ignoreCase = true) ||
                        snippet.contains("Attention Required! | Cloudflare", ignoreCase = true) ||
                        snippet.contains("cf_chl_", ignoreCase = true)
                    ))

        if (isCloudflareChallenge) {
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
