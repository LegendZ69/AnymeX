package android.webkit;

import android.content.Context;
import com.anymex.desktop.DesktopWebViewBridge;
import java.util.Map;

public class WebView {
    private final String sessionId;
    private final WebSettings settings;
    private volatile String currentUrl;
    private volatile WebViewClient webViewClient;
    private volatile WebChromeClient webChromeClient;

    public WebView(Context context) {
        this.sessionId = DesktopWebViewBridge.INSTANCE.registerWebView(this);
        this.settings = new WebSettings(this.sessionId);
    }

    public WebViewClient getWebViewClient() {
        return webViewClient;
    }

    public WebChromeClient getWebChromeClient() {
        return webChromeClient;
    }

    public void updateCurrentUrl(String url) {
        if (url != null && !url.isEmpty()) {
            this.currentUrl = url;
        }
    }

    public void loadUrl(String url) {
        this.currentUrl = url;
        DesktopWebViewBridge.INSTANCE.loadUrl(sessionId, url, null);
    }

    public void loadUrl(String url, Map<String, String> additionalHttpHeaders) {
        this.currentUrl = url;
        DesktopWebViewBridge.INSTANCE.loadUrl(sessionId, url, additionalHttpHeaders);
    }

    public WebSettings getSettings() {
        return settings;
    }

    public void setWebViewClient(WebViewClient client) {
        this.webViewClient = client;
    }

    public void setWebChromeClient(WebChromeClient client) {
        this.webChromeClient = client;
    }

    public void evaluateJavascript(String script, ValueCallback<String> callback) {
        DesktopWebViewBridge.INSTANCE.evaluateJavascript(sessionId, script, callback);
    }

    public void addJavascriptInterface(Object object, String name) {
        DesktopWebViewBridge.INSTANCE.addJavascriptInterface(sessionId, object, name);
    }

    public void removeJavascriptInterface(String name) {
        DesktopWebViewBridge.INSTANCE.removeJavascriptInterface(sessionId, name);
    }

    public void stopLoading() {
        DesktopWebViewBridge.INSTANCE.stopLoading(sessionId);
    }

    public void reload() {
        if (currentUrl != null && !currentUrl.isEmpty()) {
            loadUrl(currentUrl);
        }
    }

    public void goBack() {
    }

    public boolean canGoBack() {
        return false;
    }

    public String getUrl() {
        return currentUrl;
    }

    public void clearCache(boolean includeDiskFiles) {
    }

    public void destroy() {
        DesktopWebViewBridge.INSTANCE.destroy(sessionId);
    }

    public void loadData(String data, String mimeType, String encoding) {
        DesktopWebViewBridge.INSTANCE.loadDataWithBaseURL(sessionId, null, data, mimeType, encoding, null);
    }

    public void loadDataWithBaseURL(String baseUrl, String data, String mimeType, String encoding, String historyUrl) {
        this.currentUrl = baseUrl;
        DesktopWebViewBridge.INSTANCE.loadDataWithBaseURL(sessionId, baseUrl, data, mimeType, encoding, historyUrl);
    }

    public void post(Runnable action) {
        if (action != null) {
            action.run();
        }
    }

    public void onPause() {
    }

    public void onResume() {
    }

    public void setLayoutParams(android.view.ViewGroup.LayoutParams params) {
    }

    public void setBackgroundColor(int color) {
    }

    public void removeAllViews() {
    }

    public static ClassLoader getWebViewClassLoader() {
        return WebView.class.getClassLoader();
    }

    public static void setWebContentsDebuggingEnabled(boolean enabled) {
    }
}
