package android.webkit;

import java.net.URI;
import java.util.LinkedHashMap;
import java.util.Locale;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;

public class CookieManager {
    private static CookieManager instance;
    private final Map<String, Map<String, String>> cookiesByDomain = new ConcurrentHashMap<>();

    public static synchronized CookieManager getInstance() {
        if (instance == null) {
            instance = new CookieManager();
        }
        return instance;
    }

    private static String extractHost(String url) {
        if (url == null || url.isEmpty()) return "";
        String trimmed = url.trim();
        try {
            URI uri = URI.create(trimmed.contains("://") ? trimmed : "https://" + trimmed);
            String host = uri.getHost();
            if (host != null && !host.isEmpty()) {
                return host.toLowerCase(Locale.ROOT);
            }
        } catch (Exception ignored) {
        }
        return trimmed.toLowerCase(Locale.ROOT).replaceFirst("^\\.", "");
    }

    private static boolean domainMatches(String requestHost, String storedDomain) {
        if (requestHost.isEmpty() || storedDomain.isEmpty()) return false;
        String cleanStored = storedDomain.startsWith(".") ? storedDomain.substring(1) : storedDomain;
        if (requestHost.equals(cleanStored)) return true;
        return requestHost.endsWith("." + cleanStored);
    }

    public String getCookie(String url) {
        String host = extractHost(url);
        if (host.isEmpty()) return "";
        Map<String, String> merged = new LinkedHashMap<>();
        for (Map.Entry<String, Map<String, String>> entry : cookiesByDomain.entrySet()) {
            if (domainMatches(host, entry.getKey())) {
                synchronized (entry.getValue()) {
                    merged.putAll(entry.getValue());
                }
            }
        }
        if (merged.isEmpty()) return "";
        StringBuilder sb = new StringBuilder();
        for (Map.Entry<String, String> c : merged.entrySet()) {
            if (sb.length() > 0) sb.append("; ");
            sb.append(c.getKey()).append("=").append(c.getValue());
        }
        return sb.toString();
    }

    public void setCookie(String url, String value) {
        if (url == null || value == null || value.trim().isEmpty()) return;
        String domain = extractHost(url);
        if (domain.isEmpty()) return;

        // Handle either a Set-Cookie header ("name=val; Path=/; Domain=.example.com")
        // or a single "name=val" pair.
        String[] parts = value.split(";");
        String first = parts[0].trim();
        int eq = first.indexOf('=');
        if (eq <= 0) return;

        String name = first.substring(0, eq).trim();
        String cookieVal = first.substring(eq + 1).trim();
        if (name.isEmpty()) return;

        for (int i = 1; i < parts.length; i++) {
            String attr = parts[i].trim();
            int idx = attr.indexOf('=');
            if (idx > 0 && attr.substring(0, idx).trim().equalsIgnoreCase("domain")) {
                String attrDomain = attr.substring(idx + 1).trim().toLowerCase(Locale.ROOT);
                if (!attrDomain.isEmpty()) {
                    domain = attrDomain;
                }
            }
        }

        Map<String, String> domainCookies = cookiesByDomain.computeIfAbsent(domain, k -> new LinkedHashMap<>());
        synchronized (domainCookies) {
            domainCookies.put(name, cookieVal);
        }
    }

    public void setCookiePair(String domain, String name, String value) {
        if (domain == null || domain.trim().isEmpty() || name == null || name.trim().isEmpty()) return;
        String key = domain.trim().toLowerCase(Locale.ROOT);
        Map<String, String> domainCookies = cookiesByDomain.computeIfAbsent(key, k -> new LinkedHashMap<>());
        synchronized (domainCookies) {
            domainCookies.put(name.trim(), value != null ? value : "");
        }
    }

    public void removeCookiePair(String domain, String name) {
        if (domain == null || domain.trim().isEmpty() || name == null || name.trim().isEmpty()) return;
        String cleanTarget = domain.trim().toLowerCase(Locale.ROOT).replaceFirst("^\\.", "");
        String targetName = name.trim();
        for (Map.Entry<String, Map<String, String>> entry : cookiesByDomain.entrySet()) {
            String keyClean = entry.getKey().replaceFirst("^\\.", "");
            if (keyClean.equals(cleanTarget)) {
                synchronized (entry.getValue()) {
                    entry.getValue().remove(targetName);
                }
            }
        }
    }

    public void removeCookiesForUrl(String url) {
        String host = extractHost(url);
        if (host.isEmpty()) return;
        String cleanHost = host.startsWith("www.") ? host.substring(4) : host;
        cookiesByDomain.keySet().removeIf(stored ->
            domainMatches(host, stored) || domainMatches(stored.replaceFirst("^\\.", ""), cleanHost)
        );
    }

    public void setAcceptCookie(boolean accept) {
    }

    public void setAcceptThirdPartyCookies(WebView webview, boolean accept) {
    }

    public void flush() {
    }

    public void removeAllCookies(Object callback) {
        cookiesByDomain.clear();
    }
}
