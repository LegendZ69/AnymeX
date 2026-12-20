package com.anymex.desktop

import eu.kanade.tachiyomi.network.HttpException
import eu.kanade.tachiyomi.network.resolveUrl
import eu.kanade.tachiyomi.source.model.Page
import eu.kanade.tachiyomi.source.online.HttpSource
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import java.io.IOException
import java.io.OutputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.URLDecoder
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger
import kotlin.concurrent.thread

object MangaImageProxy {
    private var serverSocket: ServerSocket? = null
    private var workerPool: ExecutorService? = null
    var port: Int = 0
        private set

    private val threadCounter = AtomicInteger(1)

    @Synchronized
    fun start(): Int {
        val currentSocket = serverSocket
        if (currentSocket != null && !currentSocket.isClosed) {
            return port
        }
        try {
            val socket = ServerSocket(0, 64, InetAddress.getByName("127.0.0.1"))
            val pool = Executors.newCachedThreadPool { r ->
                Thread(r, "MangaImageProxy-Worker-${threadCounter.getAndIncrement()}").apply {
                    isDaemon = true
                }
            }
            serverSocket = socket
            workerPool = pool
            port = socket.localPort
            System.err.println("[INFO] MangaImageProxy started on port $port")
            thread(isDaemon = true, name = "MangaImageProxy-Accept") {
                try {
                    while (!socket.isClosed) {
                        val client = try {
                            socket.accept()
                        } catch (_: Exception) {
                            break
                        }
                        try {
                            pool.execute { handleClient(client) }
                        } catch (_: Throwable) {
                            try { client.close() } catch (_: Exception) {}
                        }
                    }
                } catch (e: Throwable) {
                    if (!socket.isClosed) {
                        System.err.println("[ERROR] MangaImageProxy server error: ${e.message}")
                    }
                } finally {
                    synchronized(MangaImageProxy) {
                        if (serverSocket === socket) {
                            stop()
                        }
                    }
                }
            }
        } catch (e: Throwable) {
            System.err.println("[ERROR] Failed to start MangaImageProxy: ${e.message}")
        }
        return port
    }

    @Synchronized
    fun stop() {
        try {
            serverSocket?.close()
        } catch (_: Exception) {}
        try {
            workerPool?.shutdownNow()
        } catch (_: Exception) {}
        workerPool = null
        serverSocket = null
        port = 0
    }

    private fun handleClient(client: Socket) {
        try {
            client.soTimeout = 30_000
            client.tcpNoDelay = true
            val reader = client.getInputStream().bufferedReader()
            val firstLine = reader.readLine() ?: return
            // Drain incoming HTTP request headers so closing the socket does not trigger TCP RST.
            while (true) {
                val headerLine = reader.readLine() ?: break
                if (headerLine.isEmpty()) break
            }

            val isHead = firstLine.startsWith("HEAD ")
            val isGet = firstLine.startsWith("GET ")
            if (!isGet && !isHead) {
                sendError(client.getOutputStream(), 400, "Bad Request")
                return
            }

            val path = firstLine.substringAfter(" ").substringBefore(" HTTP/")
            if (!path.startsWith("/image?")) {
                sendError(client.getOutputStream(), 404, "Not Found")
                return
            }

            val query = path.substringAfter("/image?")
            val params = parseQuery(query)

            val sourceId = params["sourceId"] ?: return sendError(client.getOutputStream(), 400, "Missing sourceId")
            val imageUrl = params["imageUrl"]?.let { URLDecoder.decode(it, "UTF-8") } ?: ""
            val pageUrl = params["pageUrl"]?.let { URLDecoder.decode(it, "UTF-8") } ?: ""
            if (imageUrl.isBlank() && pageUrl.isBlank()) {
                sendError(client.getOutputStream(), 400, "Missing imageUrl and pageUrl")
                return
            }
            val pageNumber = params["pageNumber"]?.toIntOrNull() ?: 0

            val fetchResult = fetchImage(sourceId, imageUrl, pageUrl, pageNumber)
            if (fetchResult.data == null) {
                sendError(
                    client.getOutputStream(),
                    fetchResult.statusCode,
                    fetchResult.errorMessage ?: "Failed to fetch image",
                )
                return
            }

            val responseData = fetchResult.data
            val out = client.getOutputStream()
            out.write("HTTP/1.1 200 OK\r\n".toByteArray())
            out.write("Content-Type: ${responseData.contentType}\r\n".toByteArray())
            out.write("Content-Length: ${responseData.bytes.size}\r\n".toByteArray())
            out.write("Access-Control-Allow-Origin: *\r\n".toByteArray())
            out.write("Connection: close\r\n".toByteArray())
            out.write("\r\n".toByteArray())
            if (!isHead) {
                out.write(responseData.bytes)
            }
            out.flush()
        } catch (e: Throwable) {
            e.printStackTrace()
            try {
                sendError(client.getOutputStream(), 500, "Internal Error: ${e.message ?: e.javaClass.simpleName}")
            } catch (_: Throwable) {}
        } finally {
            try { client.close() } catch (_: Exception) {}
        }
    }

    private fun sendError(out: OutputStream, code: Int, message: String) {
        try {
            val safeReason = when (code) {
                400 -> "Bad Request"
                401 -> "Unauthorized"
                403 -> "Forbidden"
                404 -> "Not Found"
                410 -> "Gone"
                429 -> "Too Many Requests"
                502 -> "Bad Gateway"
                503 -> "Service Unavailable"
                504 -> "Gateway Timeout"
                else -> "Internal Server Error"
            }
            val bodyBytes = message.toByteArray(Charsets.UTF_8)
            out.write("HTTP/1.1 $code $safeReason\r\n".toByteArray())
            out.write("Content-Type: text/plain; charset=utf-8\r\n".toByteArray())
            out.write("Content-Length: ${bodyBytes.size}\r\n".toByteArray())
            out.write("Access-Control-Allow-Origin: *\r\n".toByteArray())
            out.write("Connection: close\r\n".toByteArray())
            out.write("\r\n".toByteArray())
            out.write(bodyBytes)
            out.flush()
        } catch (_: Throwable) {}
    }

    private fun parseQuery(query: String): Map<String, String> {
        val result = mutableMapOf<String, String>()
        val pairs = query.split("&")
        for (pair in pairs) {
            val idx = pair.indexOf("=")
            if (idx > 0) {
                val key = pair.substring(0, idx)
                val value = pair.substring(idx + 1)
                result[key] = value
            }
        }
        return result
    }

    private fun findHttpExceptionCode(error: Throwable): Int? {
        var cur: Throwable? = error
        var depth = 0
        while (cur != null && depth < 8) {
            if (cur is HttpException) return cur.code
            val msg = cur.message
            if (msg != null && msg.startsWith("HTTP error ")) {
                msg.removePrefix("HTTP error ").trim().toIntOrNull()?.let { return it }
            }
            cur = cur.cause
            depth++
        }
        return null
    }

    private fun isRetryableStatus(code: Int): Boolean =
        code == 408 || code == 429 || code == 500 || code == 502 || code == 503 || code == 504

    private fun fetchImage(
        sourceId: String,
        imageUrl: String,
        pageUrl: String,
        pageNumber: Int
    ): FetchResult {
        val src = DesktopExtensionLoader.loadedMangaSources[sourceId] as? HttpSource
            ?: return FetchResult(null, 404, "Manga source $sourceId not loaded")

        return runBlocking {
            val maxAttempts = 2
            var lastFailure: FetchResult? = null

            for (attempt in 1..maxAttempts) {
                val page = Page(
                    index = pageNumber,
                    url = pageUrl,
                    imageUrl = imageUrl.takeIf { it.isNotBlank() }
                )
                try {
                    if (page.imageUrl.isNullOrBlank()) {
                        val resolved = src.getImageUrl(page)
                        if (resolved.isNotBlank()) {
                            page.imageUrl = resolveUrl(src.baseUrl, resolved)
                        }
                    } else if (!page.imageUrl!!.startsWith("http://") && !page.imageUrl!!.startsWith("https://")) {
                        page.imageUrl = resolveUrl(src.baseUrl, page.imageUrl!!)
                    }

                    val effectiveImageUrl = page.imageUrl.orEmpty()
                    if (effectiveImageUrl.isBlank()) {
                        return@runBlocking FetchResult(null, 502, "Extension returned empty image URL")
                    }

                    val response = try {
                        src.getImage(page)
                    } catch (e: Throwable) {
                        val canFallbackToDirectGet =
                            (e is UnsupportedOperationException ||
                                e is AbstractMethodError ||
                                e is NoSuchMethodError) &&
                                (effectiveImageUrl.startsWith("http://") || effectiveImageUrl.startsWith("https://"))
                        if (canFallbackToDirectGet) {
                            src.client.newCall(eu.kanade.tachiyomi.network.GET(effectiveImageUrl, src.headers)).execute()
                        } else {
                            throw e
                        }
                    }

                    val result = response.use { res ->
                        if (res.isSuccessful) {
                            var bytes = res.body.bytes()
                            val rawContentType = res.body.contentType()?.toString()
                            if (bytes.isEmpty()) {
                                System.err.println("[ERROR] MangaImageProxy received empty body for source=$sourceId url=$effectiveImageUrl")
                                FetchResult(null, 502, "Extension returned empty image data")
                            } else if (ImageTranscoder.looksLikeNonImageMarkup(bytes, rawContentType)) {
                                System.err.println("[ERROR] MangaImageProxy received non-image markup (${rawContentType ?: "unknown"}) for source=$sourceId url=$effectiveImageUrl")
                                FetchResult(null, 502, "Upstream returned HTML/markup instead of an image")
                            } else {
                                var finalContentType = ImageTranscoder.sniffContentType(bytes, rawContentType)
                                if (ImageTranscoder.isAvifOrHeifOrJxl(bytes, rawContentType)) {
                                    val transcoded = ImageTranscoder.transcodeToStandardImage(bytes, rawContentType)
                                    if (transcoded != null) {
                                        bytes = transcoded.bytes
                                        finalContentType = transcoded.contentType
                                    } else {
                                        System.err.println("[WARN] MangaImageProxy could not transcode ${rawContentType ?: "AVIF/HEIF"} for source=$sourceId url=$effectiveImageUrl")
                                    }
                                }
                                FetchResult(ResponseData(bytes, finalContentType), 200, null)
                            }
                        } else {
                            System.err.println("[ERROR] MangaImageProxy HTTP ${res.code} for source=$sourceId url=$effectiveImageUrl")
                            val proxyStatus = if (res.code in 400..599) res.code else 502
                            FetchResult(null, proxyStatus, "Upstream HTTP ${res.code}")
                        }
                    }

                    if (result.data != null) {
                        return@runBlocking result
                    }
                    lastFailure = result
                    if (attempt < maxAttempts && isRetryableStatus(result.statusCode)) {
                        delay(if (result.statusCode == 429) 1000L else 350L)
                        continue
                    }
                    return@runBlocking result
                } catch (e: Throwable) {
                    val upstreamCode = findHttpExceptionCode(e)
                    val targetUrl = page.imageUrl ?: imageUrl.ifBlank { pageUrl }
                    System.err.println("[ERROR] fetchImage failed in proxy (attempt $attempt/$maxAttempts, source=$sourceId url=$targetUrl): ${e.javaClass.simpleName}: ${e.message}")
                    if (attempt == maxAttempts || (upstreamCode != null && !isRetryableStatus(upstreamCode))) {
                        e.printStackTrace()
                    }
                    val statusCode = if (upstreamCode != null && upstreamCode in 400..599) upstreamCode else 502
                    val msg = if (upstreamCode != null) {
                        "Upstream HTTP $upstreamCode"
                    } else {
                        "Proxy fetch failed: ${e.message ?: e.javaClass.simpleName}"
                    }
                    lastFailure = FetchResult(null, statusCode, msg)
                    val shouldRetry = attempt < maxAttempts && (
                        (upstreamCode != null && isRetryableStatus(upstreamCode)) ||
                            (upstreamCode == null && e is IOException)
                        )
                    if (shouldRetry) {
                        delay(if (upstreamCode == 429) 1000L else 400L)
                        continue
                    }
                    return@runBlocking lastFailure
                }
            }
            lastFailure ?: FetchResult(null, 502, "Failed to fetch image")
        }
    }

    private class FetchResult(
        val data: ResponseData?,
        val statusCode: Int,
        val errorMessage: String?,
    )

    class ResponseData(val bytes: ByteArray, val contentType: String)
}
