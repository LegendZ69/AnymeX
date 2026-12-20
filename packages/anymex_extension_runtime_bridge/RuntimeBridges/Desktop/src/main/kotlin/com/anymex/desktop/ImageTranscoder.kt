package com.anymex.desktop

import java.io.File
import java.util.Locale
import java.util.concurrent.TimeUnit

object ImageTranscoder {
    data class TranscodedImage(val bytes: ByteArray, val contentType: String)

    private val isMacOs: Boolean =
        System.getProperty("os.name").orEmpty().lowercase(Locale.ROOT).contains("mac")

    private val sipsPath: String? by lazy {
        if (!isMacOs) return@lazy null
        val f = File("/usr/bin/sips")
        if (f.isFile && f.canExecute()) f.absolutePath else null
    }

    private val ffmpegPath: String? by lazy {
        val candidates = listOf(
            "/opt/homebrew/bin/ffmpeg",
            "/usr/local/bin/ffmpeg",
            "/usr/bin/ffmpeg",
            "ffmpeg",
        )
        for (c in candidates) {
            if (c.startsWith("/")) {
                val f = File(c)
                if (f.isFile && f.canExecute()) return@lazy f.absolutePath
            } else {
                try {
                    val p = ProcessBuilder(c, "-version").redirectErrorStream(true).start()
                    if (p.waitFor(3, TimeUnit.SECONDS) && p.exitValue() == 0) {
                        return@lazy c
                    }
                    p.destroyForcibly()
                } catch (_: Throwable) {}
            }
        }
        null
    }

    @JvmStatic
    fun isStandardFlutterImage(bytes: ByteArray): Boolean {
        if (bytes.size < 4) return false
        val b0 = bytes[0].toInt() and 0xFF
        val b1 = bytes[1].toInt() and 0xFF
        val b2 = bytes[2].toInt() and 0xFF
        val b3 = bytes[3].toInt() and 0xFF
        // JPEG
        if (b0 == 0xFF && b1 == 0xD8 && b2 == 0xFF) return true
        // PNG
        if (bytes.size >= 8 && b0 == 0x89 && b1 == 0x50 && b2 == 0x4E && b3 == 0x47 &&
            (bytes[4].toInt() and 0xFF) == 0x0D && (bytes[5].toInt() and 0xFF) == 0x0A &&
            (bytes[6].toInt() and 0xFF) == 0x1A && (bytes[7].toInt() and 0xFF) == 0x0A
        ) return true
        // WEBP (RIFF....WEBP)
        if (bytes.size >= 12 && b0 == 0x52 && b1 == 0x49 && b2 == 0x46 && b3 == 0x46 &&
            bytes[8].toInt() == 'W'.code && bytes[9].toInt() == 'E'.code &&
            bytes[10].toInt() == 'B'.code && bytes[11].toInt() == 'P'.code
        ) return true
        // GIF
        if (bytes.size >= 6 && b0 == 'G'.code && b1 == 'I'.code && b2 == 'F'.code && b3 == '8'.code &&
            (bytes[4].toInt() == '7'.code || bytes[4].toInt() == '9'.code) && bytes[5].toInt() == 'a'.code
        ) return true
        // BMP
        if (b0 == 0x42 && b1 == 0x4D) return true
        return false
    }

    @JvmStatic
    fun isAvifOrHeifOrJxl(bytes: ByteArray, contentType: String? = null): Boolean {
        if (isStandardFlutterImage(bytes)) return false
        if (bytes.size >= 12 &&
            bytes[4].toInt() == 'f'.code && bytes[5].toInt() == 't'.code &&
            bytes[6].toInt() == 'y'.code && bytes[7].toInt() == 'p'.code
        ) {
            val brand = String(bytes, 8, 4, Charsets.US_ASCII).lowercase(Locale.ROOT)
            if (brand in setOf("avif", "avis", "heic", "heix", "hevc", "hevx", "mif1", "msf1")) {
                return true
            }
        }
        // JPEG XL codestream or container
        if (bytes.size >= 2 && (bytes[0].toInt() and 0xFF) == 0xFF && (bytes[1].toInt() and 0xFF) == 0x0A) {
            return true
        }
        if (bytes.size >= 12 &&
            bytes[0].toInt() == 0x00 && bytes[1].toInt() == 0x00 &&
            bytes[2].toInt() == 0x00 && bytes[3].toInt() == 0x0C &&
            bytes[4].toInt() == 'J'.code && bytes[5].toInt() == 'X'.code &&
            bytes[6].toInt() == 'L'.code && bytes[7].toInt() == ' '.code
        ) {
            return true
        }
        val ct = contentType?.lowercase(Locale.ROOT).orEmpty()
        return ct.contains("image/avif") || ct.contains("image/heic") ||
            ct.contains("image/heif") || ct.contains("image/jxl")
    }

    @JvmStatic
    fun looksLikeNonImageMarkup(bytes: ByteArray, contentType: String? = null): Boolean {
        if (bytes.isEmpty()) return true
        if (isStandardFlutterImage(bytes) || isAvifOrHeifOrJxl(bytes, contentType)) return false

        val ct = contentType?.lowercase(Locale.ROOT).orEmpty()
        if (ct.startsWith("text/html") || ct.startsWith("application/xhtml")) {
            return true
        }

        val scanLen = minOf(bytes.size, 512)
        var offset = 0
        if (scanLen >= 3 && (bytes[0].toInt() and 0xFF) == 0xEF &&
            (bytes[1].toInt() and 0xFF) == 0xBB && (bytes[2].toInt() and 0xFF) == 0xBF
        ) {
            offset = 3
        }
        while (offset < scanLen && bytes[offset].toInt().let { it == ' '.code || it == '\t'.code || it == '\r'.code || it == '\n'.code }) {
            offset++
        }
        if (offset >= scanLen) return true

        val head = String(bytes, offset, scanLen - offset, Charsets.UTF_8).lowercase(Locale.ROOT)
        if (head.startsWith("<!doctype") || head.startsWith("<html") || head.startsWith("<head") ||
            head.startsWith("<body") || head.startsWith("<script") || head.startsWith("<title") ||
            head.startsWith("<error")
        ) {
            return true
        }
        if (head.startsWith("<?xml") && !head.contains("<svg")) {
            return true
        }
        if (head.startsWith("{") && (ct.contains("json") || head.contains("\"error\"") || head.contains("\"message\""))) {
            return true
        }
        return false
    }

    @JvmStatic
    fun sniffContentType(bytes: ByteArray, fallback: String? = null): String {
        if (bytes.size >= 4) {
            val b0 = bytes[0].toInt() and 0xFF
            val b1 = bytes[1].toInt() and 0xFF
            val b2 = bytes[2].toInt() and 0xFF
            val b3 = bytes[3].toInt() and 0xFF
            if (b0 == 0xFF && b1 == 0xD8 && b2 == 0xFF) return "image/jpeg"
            if (bytes.size >= 8 && b0 == 0x89 && b1 == 0x50 && b2 == 0x4E && b3 == 0x47) return "image/png"
            if (bytes.size >= 12 && b0 == 0x52 && b1 == 0x49 && b2 == 0x46 && b3 == 0x46 &&
                bytes[8].toInt() == 'W'.code && bytes[9].toInt() == 'E'.code &&
                bytes[10].toInt() == 'B'.code && bytes[11].toInt() == 'P'.code
            ) return "image/webp"
            if (bytes.size >= 6 && b0 == 'G'.code && b1 == 'I'.code && b2 == 'F'.code && b3 == '8'.code) return "image/gif"
            if (b0 == 0x42 && b1 == 0x4D) return "image/bmp"
        }
        val cleanFallback = fallback?.substringBefore(';')?.trim()?.lowercase(Locale.ROOT).orEmpty()
        if (cleanFallback.startsWith("image/")) {
            return cleanFallback
        }
        return "image/jpeg"
    }

    @JvmStatic
    fun transcodeToStandardImage(bytes: ByteArray, contentType: String? = null): TranscodedImage? {
        val ext = when {
            bytes.size >= 12 && bytes[4].toInt() == 'f'.code && bytes[5].toInt() == 't'.code -> {
                val brand = String(bytes, 8, 4, Charsets.US_ASCII).lowercase(Locale.ROOT)
                if (brand.startsWith("hei") || brand.startsWith("hev")) ".heic" else ".avif"
            }
            contentType?.lowercase(Locale.ROOT)?.contains("jxl") == true -> ".jxl"
            else -> ".avif"
        }

        val inFile = File.createTempFile("anymex_img_in_", ext)
        val outFile = File.createTempFile("anymex_img_out_", ".jpg")
        try {
            inFile.writeBytes(bytes)
            // On macOS, sips uses Apple ImageIO/CoreGraphics which natively decodes AVIF/HEIF quickly.
            val sips = sipsPath
            if (sips != null && ext != ".jxl") {
                val ok = runTool(
                    listOf(sips, "-s", "format", "jpeg", "-s", "formatOptions", "92", inFile.absolutePath, "--out", outFile.absolutePath),
                    15,
                )
                if (ok && outFile.exists() && outFile.length() > 0) {
                    val outBytes = outFile.readBytes()
                    if (isStandardFlutterImage(outBytes)) {
                        return TranscodedImage(outBytes, sniffContentType(outBytes, "image/jpeg"))
                    }
                }
            }

            // Cross-platform fallback via ffmpeg (handles AVIF, HEIF, JXL, etc.).
            val ffmpeg = ffmpegPath
            if (ffmpeg != null) {
                val ok = runTool(
                    listOf(ffmpeg, "-y", "-loglevel", "error", "-i", inFile.absolutePath, "-frames:v", "1", "-q:v", "2", outFile.absolutePath),
                    20,
                )
                if (ok && outFile.exists() && outFile.length() > 0) {
                    val outBytes = outFile.readBytes()
                    if (isStandardFlutterImage(outBytes)) {
                        return TranscodedImage(outBytes, sniffContentType(outBytes, "image/jpeg"))
                    }
                }
            }
            return null
        } catch (e: Throwable) {
            System.err.println("[WARN] ImageTranscoder failed ($ext): ${e.message}")
            return null
        } finally {
            try { inFile.delete() } catch (_: Throwable) {}
            try { outFile.delete() } catch (_: Throwable) {}
        }
    }

    private fun runTool(command: List<String>, timeoutSeconds: Long): Boolean {
        val proc = ProcessBuilder(command)
            .redirectErrorStream(true)
            .start()
        try {
            // Drain output so the child process never blocks on a full pipe buffer.
            proc.inputStream.use { it.readBytes() }
            if (!proc.waitFor(timeoutSeconds, TimeUnit.SECONDS)) {
                proc.destroyForcibly()
                return false
            }
            return proc.exitValue() == 0
        } catch (_: Throwable) {
            proc.destroyForcibly()
            return false
        }
    }
}
