package com.anymex.desktop

import android.net.Uri
import android.webkit.JavascriptInterface
import android.webkit.ValueCallback
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebView
import com.google.gson.Gson
import com.google.gson.JsonObject
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import java.lang.reflect.Method
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicLong

/**
 * Bridges `android.webkit.WebView` calls from Aniyomi/Mihon extensions running
 * inside the Desktop JVM sidecar to the host Flutter app's native headless
 * WebView (e.g. macOS `WKWebView`) over the existing stdout/stdin JSON-RPC pipe.
 */
object DesktopWebViewBridge {
    private val gson = Gson()
    private val sessionSeq = AtomicLong(1L)
    private val evalSeq = AtomicLong(1L)
    private val callbackScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    @Volatile
    var emitEvent: ((String) -> Unit)? = null

    @Volatile
    var hostUnsupported: Boolean = false

    private class Session(
        val id: String,
        val webView: WebView,
    ) {
        val jsInterfaces = ConcurrentHashMap<String, Any>()
        val pendingEvals = ConcurrentHashMap<String, ValueCallback<String>>()
        @Volatile
        var createdOnHost: Boolean = false
        @Volatile
        var destroyed: Boolean = false
        @Volatile
        var userAgent: String? = null
    }

    private val sessions = ConcurrentHashMap<String, Session>()

    fun registerWebView(webView: WebView): String {
        val id = "wv_${sessionSeq.getAndIncrement()}"
        sessions[id] = Session(id, webView)
        return id
    }

    private fun ensureHostSession(session: Session): Boolean {
        if (session.destroyed || hostUnsupported) return false
        val emitter = emitEvent ?: return false
        if (!session.createdOnHost) {
            synchronized(session) {
                if (!session.createdOnHost && !session.destroyed) {
                    val payload = JsonObject().apply {
                        addProperty("event", "webview")
                        addProperty("op", "create")
                        addProperty("sessionId", session.id)
                        session.userAgent?.takeIf { it.isNotBlank() }?.let {
                            addProperty("userAgent", it)
                        }
                    }
                    emitter(gson.toJson(payload))
                    session.createdOnHost = true
                }
            }
        }
        return true
    }

    fun setUserAgent(sessionId: String, userAgent: String?) {
        val session = sessions[sessionId] ?: return
        if (session.destroyed) return
        val ua = userAgent?.trim().orEmpty()
        session.userAgent = ua
        val emitter = emitEvent ?: return
        if (hostUnsupported) return
        ensureHostSession(session)
        val payload = JsonObject().apply {
            addProperty("event", "webview")
            addProperty("op", "setUserAgent")
            addProperty("sessionId", sessionId)
            addProperty("userAgent", ua)
        }
        emitter(gson.toJson(payload))
    }

    fun addJavascriptInterface(sessionId: String, target: Any?, name: String?) {
        if (target == null || name.isNullOrBlank()) return
        val session = sessions[sessionId] ?: return
        if (session.destroyed) return
        session.jsInterfaces[name] = target

        val methodNames = linkedSetOf<String>()
        try {
            for (m in target.javaClass.methods) {
                if (m.isAnnotationPresent(JavascriptInterface::class.java)) {
                    methodNames.add(m.name)
                }
            }
            for (m in target.javaClass.declaredMethods) {
                if (m.isAnnotationPresent(JavascriptInterface::class.java)) {
                    methodNames.add(m.name)
                }
            }
        } catch (_: Throwable) {}
        if (methodNames.isEmpty()) {
            // Fallback for obfuscated/proxied bridges where annotation retention may be stripped.
            try {
                for (m in target.javaClass.declaredMethods) {
                    if (java.lang.reflect.Modifier.isPublic(m.modifiers) &&
                        !m.isSynthetic &&
                        m.declaringClass != Any::class.java
                    ) {
                        methodNames.add(m.name)
                    }
                }
            } catch (_: Throwable) {}
        }
        if (methodNames.isEmpty()) {
            methodNames.add("postMessage")
        }

        val emitter = emitEvent ?: return
        if (hostUnsupported) return
        ensureHostSession(session)
        val payload = JsonObject().apply {
            addProperty("event", "webview")
            addProperty("op", "addJavascriptInterface")
            addProperty("sessionId", sessionId)
            addProperty("name", name)
            add("methods", gson.toJsonTree(methodNames.toList()))
        }
        emitter(gson.toJson(payload))
    }

    fun removeJavascriptInterface(sessionId: String, name: String?) {
        if (name.isNullOrBlank()) return
        val session = sessions[sessionId] ?: return
        session.jsInterfaces.remove(name)
        val emitter = emitEvent ?: return
        if (!session.createdOnHost || session.destroyed || hostUnsupported) return
        val payload = JsonObject().apply {
            addProperty("event", "webview")
            addProperty("op", "removeJavascriptInterface")
            addProperty("sessionId", sessionId)
            addProperty("name", name)
        }
        emitter(gson.toJson(payload))
    }

    fun loadUrl(sessionId: String, url: String?, headers: Map<String, String>?) {
        if (url.isNullOrBlank()) return
        val session = sessions[sessionId] ?: return
        if (!ensureHostSession(session)) {
            dispatchPageError(session, url, -1, "WebView is not supported on this host")
            return
        }
        val emitter = emitEvent ?: return
        val payload = JsonObject().apply {
            addProperty("event", "webview")
            addProperty("op", "loadUrl")
            addProperty("sessionId", sessionId)
            addProperty("url", url)
            if (!headers.isNullOrEmpty()) {
                add("headers", gson.toJsonTree(headers))
            }
        }
        emitter(gson.toJson(payload))
    }

    fun loadDataWithBaseURL(
        sessionId: String,
        baseUrl: String?,
        data: String?,
        mimeType: String?,
        encoding: String?,
        historyUrl: String?,
    ) {
        val session = sessions[sessionId] ?: return
        if (!ensureHostSession(session)) {
            dispatchPageError(session, baseUrl ?: "about:blank", -1, "WebView is not supported on this host")
            return
        }
        val emitter = emitEvent ?: return
        val payload = JsonObject().apply {
            addProperty("event", "webview")
            addProperty("op", "loadDataWithBaseURL")
            addProperty("sessionId", sessionId)
            if (baseUrl != null) addProperty("baseUrl", baseUrl)
            addProperty("data", data ?: "")
            addProperty("mimeType", mimeType ?: "text/html")
            addProperty("encoding", encoding ?: "UTF-8")
            if (historyUrl != null) addProperty("historyUrl", historyUrl)
        }
        emitter(gson.toJson(payload))
    }

    fun evaluateJavascript(
        sessionId: String,
        script: String?,
        callback: ValueCallback<String>?,
    ) {
        if (script == null) {
            callback?.onReceiveValue("null")
            return
        }
        val session = sessions[sessionId]
        if (session == null || session.destroyed) {
            callback?.onReceiveValue("null")
            return
        }
        val emitter = emitEvent
        if (emitter == null || hostUnsupported) {
            throw UnsupportedOperationException(
                "Android WebView JavaScript execution is not supported on this host",
            )
        }
        if (!ensureHostSession(session)) {
            callback?.onReceiveValue("null")
            return
        }
        val evalId = "ev_${evalSeq.getAndIncrement()}"
        if (callback != null) {
            session.pendingEvals[evalId] = callback
        }
        val payload = JsonObject().apply {
            addProperty("event", "webview")
            addProperty("op", "evaluateJavascript")
            addProperty("sessionId", sessionId)
            addProperty("evalId", evalId)
            addProperty("script", script)
        }
        emitter(gson.toJson(payload))
    }

    fun stopLoading(sessionId: String) {
        val session = sessions[sessionId] ?: return
        if (!session.createdOnHost || session.destroyed || hostUnsupported) return
        val emitter = emitEvent ?: return
        val payload = JsonObject().apply {
            addProperty("event", "webview")
            addProperty("op", "stopLoading")
            addProperty("sessionId", sessionId)
        }
        emitter(gson.toJson(payload))
    }

    fun destroy(sessionId: String) {
        val session = sessions.remove(sessionId) ?: return
        session.destroyed = true
        val pending = session.pendingEvals.values.toList()
        session.pendingEvals.clear()
        for (cb in pending) {
            try {
                cb.onReceiveValue("null")
            } catch (_: Throwable) {}
        }
        session.jsInterfaces.clear()
        if (!session.createdOnHost || hostUnsupported) return
        val emitter = emitEvent ?: return
        val payload = JsonObject().apply {
            addProperty("event", "webview")
            addProperty("op", "destroy")
            addProperty("sessionId", sessionId)
        }
        emitter(gson.toJson(payload))
    }

    fun handleHostEvent(args: JsonObject) {
        val op = args.get("op")?.takeIf { it.isJsonPrimitive }?.asString ?: return
        if (op == "unsupported") {
            hostUnsupported = true
            val all = sessions.values.toList()
            for (s in all) {
                val pending = s.pendingEvals.values.toList()
                s.pendingEvals.clear()
                for (cb in pending) {
                    callbackScope.launch {
                        try { cb.onReceiveValue("null") } catch (_: Throwable) {}
                    }
                }
            }
            return
        }

        val sessionId = args.get("sessionId")?.takeIf { it.isJsonPrimitive }?.asString ?: return
        val session = sessions[sessionId] ?: return
        if (session.destroyed) return

        when (op) {
            "evalResult" -> {
                val evalId = args.get("evalId")?.takeIf { it.isJsonPrimitive }?.asString ?: return
                val result = args.get("result")?.takeIf { it.isJsonPrimitive }?.asString ?: "null"
                val cb = session.pendingEvals.remove(evalId) ?: return
                callbackScope.launch {
                    try {
                        cb.onReceiveValue(result)
                    } catch (t: Throwable) {
                        System.err.println("[WebViewBridge] evalResult callback error: ${t.message}")
                    }
                }
            }
            "jsCallback" -> {
                val interfaceName = args.get("interfaceName")?.takeIf { it.isJsonPrimitive }?.asString ?: return
                val methodName = args.get("methodName")?.takeIf { it.isJsonPrimitive }?.asString ?: return
                val rawArgs = mutableListOf<String?>()
                val argsArr = args.get("args")?.takeIf { it.isJsonArray }?.asJsonArray
                if (argsArr != null) {
                    for (el in argsArr) {
                        rawArgs.add(if (el.isJsonNull) null else if (el.isJsonPrimitive) el.asString else el.toString())
                    }
                }
                val target = session.jsInterfaces[interfaceName] ?: return
                callbackScope.launch {
                    invokeJsInterfaceMethod(target, methodName, rawArgs)
                }
            }
            "pageStarted" -> {
                val url = args.get("url")?.takeIf { it.isJsonPrimitive }?.asString ?: session.webView.url
                session.webView.updateCurrentUrl(url)
                val client = session.webView.webViewClient ?: return
                callbackScope.launch {
                    try {
                        client.onPageStarted(session.webView, url, null)
                    } catch (t: Throwable) {
                        System.err.println("[WebViewBridge] onPageStarted error: ${t.message}")
                    }
                }
            }
            "pageFinished" -> {
                val url = args.get("url")?.takeIf { it.isJsonPrimitive }?.asString ?: session.webView.url
                session.webView.updateCurrentUrl(url)
                val client = session.webView.webViewClient ?: return
                callbackScope.launch {
                    try {
                        client.onPageFinished(session.webView, url)
                    } catch (t: Throwable) {
                        System.err.println("[WebViewBridge] onPageFinished error: ${t.message}")
                    }
                }
            }
            "pageError" -> {
                val url = args.get("url")?.takeIf { it.isJsonPrimitive }?.asString ?: session.webView.url
                val code = args.get("errorCode")?.takeIf { it.isJsonPrimitive && it.asJsonPrimitive.isNumber }?.asInt ?: -1
                val description = args.get("description")?.takeIf { it.isJsonPrimitive }?.asString ?: "WebView load error"
                dispatchPageError(session, url, code, description)
            }
        }
    }

    private fun dispatchPageError(session: Session, url: String?, code: Int, description: String) {
        val client = session.webView.webViewClient ?: return
        val resolvedUrl = url ?: "about:blank"
        val request = object : WebResourceRequest {
            override fun getUrl(): Uri = Uri.parse(resolvedUrl)
            override fun isForMainFrame(): Boolean = true
            override fun isRedirect(): Boolean = false
            override fun hasGesture(): Boolean = false
            override fun getMethod(): String = "GET"
            override fun getRequestHeaders(): Map<String, String> = emptyMap()
        }
        val error = object : WebResourceError() {
            override fun getErrorCode(): Int = code
            override fun getDescription(): CharSequence = description
        }
        callbackScope.launch {
            try {
                client.onReceivedError(session.webView, request, error)
            } catch (t: Throwable) {
                System.err.println("[WebViewBridge] onReceivedError error: ${t.message}")
            }
        }
    }

    private fun invokeJsInterfaceMethod(target: Any, methodName: String, rawArgs: List<String?>) {
        try {
            val candidates = (target.javaClass.methods.toList() + target.javaClass.declaredMethods.toList())
                .distinct()
                .filter { it.name == methodName }
            val method: Method = candidates.firstOrNull { it.parameterCount == rawArgs.size }
                ?: candidates.firstOrNull()
                ?: return
            method.isAccessible = true
            val paramTypes = method.parameterTypes
            val converted = Array<Any?>(paramTypes.size) { idx ->
                val raw = rawArgs.getOrNull(idx)
                convertArg(raw, paramTypes[idx])
            }
            method.invoke(target, *converted)
        } catch (t: Throwable) {
            val cause = t.cause ?: t
            System.err.println("[WebViewBridge] JS interface call $methodName failed: ${cause.javaClass.simpleName}: ${cause.message}")
        }
    }

    private fun convertArg(raw: String?, type: Class<*>): Any? {
        if (type == String::class.java || type == CharSequence::class.java || type == Any::class.java) {
            return raw
        }
        return when (type) {
            java.lang.Boolean.TYPE, java.lang.Boolean::class.java -> raw?.toBoolean() ?: false
            java.lang.Integer.TYPE, java.lang.Integer::class.java -> raw?.toIntOrNull() ?: 0
            java.lang.Long.TYPE, java.lang.Long::class.java -> raw?.toLongOrNull() ?: 0L
            java.lang.Double.TYPE, java.lang.Double::class.java -> raw?.toDoubleOrNull() ?: 0.0
            java.lang.Float.TYPE, java.lang.Float::class.java -> raw?.toFloatOrNull() ?: 0f
            else -> raw
        }
    }
}
