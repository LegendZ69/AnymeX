package android.graphics;

import java.io.IOException;
import java.io.InputStream;

public final class BitmapRegionDecoder {
    private Bitmap fullBitmap;
    private boolean recycled = false;

    private BitmapRegionDecoder(Bitmap bitmap) {
        this.fullBitmap = bitmap;
    }

    public static BitmapRegionDecoder newInstance(InputStream is, boolean isShareable) throws IOException {
        Bitmap bmp = BitmapFactory.decodeStream(is);
        if (bmp == null) {
            throw new IOException("Failed to decode image stream");
        }
        return new BitmapRegionDecoder(bmp);
    }

    public static BitmapRegionDecoder newInstance(byte[] data, int offset, int length, boolean isShareable) throws IOException {
        Bitmap bmp = BitmapFactory.decodeByteArray(data, offset, length);
        if (bmp == null) {
            throw new IOException("Failed to decode image byte array");
        }
        return new BitmapRegionDecoder(bmp);
    }

    public static BitmapRegionDecoder newInstance(String pathName, boolean isShareable) throws IOException {
        Bitmap bmp = BitmapFactory.decodeFile(pathName);
        if (bmp == null) {
            throw new IOException("Failed to decode image file: " + pathName);
        }
        return new BitmapRegionDecoder(bmp);
    }

    public Bitmap decodeRegion(Rect rect, BitmapFactory.Options options) {
        if (recycled || fullBitmap == null) {
            throw new IllegalStateException("BitmapRegionDecoder is recycled");
        }
        if (rect == null || rect.isEmpty()) {
            return null;
        }
        int x = Math.max(0, rect.left);
        int y = Math.max(0, rect.top);
        int right = Math.min(fullBitmap.getWidth(), rect.right);
        int bottom = Math.min(fullBitmap.getHeight(), rect.bottom);
        int w = right - x;
        int h = bottom - y;
        if (w <= 0 || h <= 0) {
            return null;
        }
        if (options != null) {
            options.outWidth = w;
            options.outHeight = h;
            if (options.inJustDecodeBounds) {
                return null;
            }
        }
        Bitmap region = Bitmap.createBitmap(fullBitmap, x, y, w, h);
        if (options != null && options.inSampleSize > 1) {
            int sw = Math.max(1, w / options.inSampleSize);
            int sh = Math.max(1, h / options.inSampleSize);
            Bitmap scaled = Bitmap.createScaledBitmap(region, sw, sh, true);
            region.recycle();
            options.outWidth = sw;
            options.outHeight = sh;
            return scaled;
        }
        return region;
    }

    public int getWidth() {
        return fullBitmap != null ? fullBitmap.getWidth() : 0;
    }

    public int getHeight() {
        return fullBitmap != null ? fullBitmap.getHeight() : 0;
    }

    public boolean isRecycled() {
        return recycled;
    }

    public void recycle() {
        recycled = true;
        if (fullBitmap != null) {
            fullBitmap.recycle();
            fullBitmap = null;
        }
    }
}
