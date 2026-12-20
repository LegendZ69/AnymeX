package android.webkit;

public class WebSettings {
    private String userAgent = "";
    private boolean blockNetworkImage = false;
    private boolean blockNetworkLoads = false;
    private int textZoom = 100;
    private boolean safeBrowsingEnabled = false;

    public void setJavaScriptEnabled(boolean flag) {}
    public void setDomStorageEnabled(boolean flag) {}
    public void setDatabaseEnabled(boolean flag) {}
    public void setUseWideViewPort(boolean flag) {}
    public void setLoadWithOverviewMode(boolean flag) {}
    public void setCacheMode(int mode) {}
    public void setUserAgentString(String ua) { this.userAgent = ua != null ? ua : ""; }
    public String getUserAgentString() { return userAgent; }
    public void setBlockNetworkImage(boolean flag) { this.blockNetworkImage = flag; }
    public boolean getBlockNetworkImage() { return blockNetworkImage; }
    public void setBlockNetworkLoads(boolean flag) { this.blockNetworkLoads = flag; }
    public boolean getBlockNetworkLoads() { return blockNetworkLoads; }
    public void setSupportZoom(boolean flag) {}
    public void setBuiltInZoomControls(boolean flag) {}
    public void setDisplayZoomControls(boolean flag) {}
    public void setLoadsImagesAutomatically(boolean flag) {}
    public void setMixedContentMode(int mode) {}
    public void setAllowFileAccess(boolean flag) {}
    public void setAllowContentAccess(boolean flag) {}
    public void setGeolocationEnabled(boolean flag) {}
    public void setMediaPlaybackRequiresUserGesture(boolean flag) {}
    public void setTextZoom(int textZoom) { this.textZoom = textZoom; }
    public int getTextZoom() { return textZoom; }
    public void setSafeBrowsingEnabled(boolean flag) { this.safeBrowsingEnabled = flag; }
    public boolean getSafeBrowsingEnabled() { return safeBrowsingEnabled; }
}
