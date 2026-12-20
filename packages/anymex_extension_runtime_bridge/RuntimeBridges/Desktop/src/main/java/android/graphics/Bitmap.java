package android.graphics;

import java.awt.Graphics2D;
import java.awt.RenderingHints;
import java.awt.geom.AffineTransform;
import java.awt.geom.Rectangle2D;
import java.awt.image.BufferedImage;
import java.io.IOException;
import java.io.OutputStream;
import java.util.Iterator;
import javax.imageio.IIOImage;
import javax.imageio.ImageIO;
import javax.imageio.ImageWriteParam;
import javax.imageio.ImageWriter;
import javax.imageio.plugins.jpeg.JPEGImageWriteParam;
import javax.imageio.stream.ImageOutputStream;

public final class Bitmap {
    public enum Config {
        ALPHA_8,
        RGB_565,
        ARGB_4444,
        ARGB_8888,
        RGBA_F16,
        HARDWARE
    }

    public enum CompressFormat {
        JPEG(0),
        PNG(1),
        WEBP(2),
        WEBP_LOSSY(3),
        WEBP_LOSSLESS(4);

        final int nativeInt;

        CompressFormat(int nativeInt) {
            this.nativeInt = nativeInt;
        }
    }

    private BufferedImage image;
    private final int width;
    private final int height;
    private final Config config;
    private boolean mutable = true;
    private boolean recycled = false;
    private boolean hasAlpha = true;

    public Bitmap(BufferedImage image) {
        if (image == null) {
            throw new IllegalArgumentException("BufferedImage must not be null");
        }
        this.image = image;
        this.width = image.getWidth();
        this.height = image.getHeight();
        this.config = image.getColorModel().hasAlpha() ? Config.ARGB_8888 : Config.RGB_565;
        this.hasAlpha = image.getColorModel().hasAlpha();
    }

    public Bitmap(int width, int height, Config config) {
        if (width <= 0 || height <= 0) {
            throw new IllegalArgumentException("width and height must be > 0");
        }
        Config resolved = config != null ? config : Config.ARGB_8888;
        this.width = width;
        this.height = height;
        this.config = resolved;
        this.image = new BufferedImage(width, height, configToBufferedImageType(resolved));
        this.hasAlpha = this.image.getColorModel().hasAlpha();
    }

    private static int configToBufferedImageType(Config config) {
        if (config == null) return BufferedImage.TYPE_INT_ARGB;
        switch (config) {
            case ALPHA_8:
                return BufferedImage.TYPE_BYTE_GRAY;
            case RGB_565:
                return BufferedImage.TYPE_INT_RGB;
            case ARGB_4444:
            case ARGB_8888:
            case RGBA_F16:
            case HARDWARE:
            default:
                return BufferedImage.TYPE_INT_ARGB;
        }
    }

    public BufferedImage getImage() {
        return image;
    }

    public int getWidth() { return width; }
    public int getHeight() { return height; }
    public Config getConfig() { return config; }
    public boolean isMutable() { return mutable; }
    public boolean isRecycled() { return recycled; }
    public boolean hasAlpha() { return hasAlpha; }
    public void setHasAlpha(boolean hasAlpha) { this.hasAlpha = hasAlpha; }

    public int getByteCount() {
        int bpp = (config == Config.RGB_565) ? 2 : (config == Config.ALPHA_8 ? 1 : 4);
        return width * height * bpp;
    }

    public int getAllocationByteCount() {
        return getByteCount();
    }

    public void recycle() {
        recycled = true;
        image = null;
    }

    public void eraseColor(int c) {
        if (image == null) return;
        Graphics2D g = image.createGraphics();
        try {
            g.setComposite(java.awt.AlphaComposite.Src);
            g.setColor(new java.awt.Color(c, true));
            g.fillRect(0, 0, width, height);
        } finally {
            g.dispose();
        }
    }

    public int getPixel(int x, int y) {
        if (image == null) throw new IllegalStateException("Bitmap is recycled");
        return image.getRGB(x, y);
    }

    public void setPixel(int x, int y, int color) {
        if (image == null) throw new IllegalStateException("Bitmap is recycled");
        image.setRGB(x, y, color);
    }

    public void getPixels(int[] pixels, int offset, int stride, int x, int y, int width, int height) {
        if (image == null) throw new IllegalStateException("Bitmap is recycled");
        if (width == 0 || height == 0) return;
        image.getRGB(x, y, width, height, pixels, offset, stride);
    }

    public void setPixels(int[] pixels, int offset, int stride, int x, int y, int width, int height) {
        if (image == null) throw new IllegalStateException("Bitmap is recycled");
        if (width == 0 || height == 0) return;
        image.setRGB(x, y, width, height, pixels, offset, stride);
    }

    public void copyPixelsFromBuffer(java.nio.Buffer src) {
        if (image == null) throw new IllegalStateException("Bitmap is recycled");
        if (src == null) throw new IllegalArgumentException("Buffer must not be null");
        int totalPixels = width * height;
        int[] argb = new int[totalPixels];
        if (src instanceof java.nio.ByteBuffer) {
            java.nio.ByteBuffer bb = (java.nio.ByteBuffer) src;
            if (config == Config.ALPHA_8) {
                for (int i = 0; i < totalPixels && bb.hasRemaining(); i++) {
                    int a = bb.get() & 0xFF;
                    argb[i] = (a << 24);
                }
            } else if (config == Config.RGB_565) {
                for (int i = 0; i < totalPixels && bb.remaining() >= 2; i++) {
                    int lo = bb.get() & 0xFF;
                    int hi = bb.get() & 0xFF;
                    int p = (hi << 8) | lo;
                    int r = ((p >> 11) & 0x1F) * 255 / 31;
                    int g = ((p >> 5) & 0x3F) * 255 / 63;
                    int b = (p & 0x1F) * 255 / 31;
                    argb[i] = 0xFF000000 | (r << 16) | (g << 8) | b;
                }
            } else {
                // Android ARGB_8888 ByteBuffer stores bytes in R, G, B, A order.
                for (int i = 0; i < totalPixels && bb.remaining() >= 4; i++) {
                    int r = bb.get() & 0xFF;
                    int g = bb.get() & 0xFF;
                    int b = bb.get() & 0xFF;
                    int a = bb.get() & 0xFF;
                    argb[i] = (a << 24) | (r << 16) | (g << 8) | b;
                }
            }
        } else if (src instanceof java.nio.IntBuffer) {
            java.nio.IntBuffer ib = (java.nio.IntBuffer) src;
            for (int i = 0; i < totalPixels && ib.hasRemaining(); i++) {
                int v = ib.get();
                // Native little-endian RGBA_8888 int: 0xAABBGGRR -> Java ARGB 0xAARRGGBB
                int r = v & 0xFF;
                int g = (v >> 8) & 0xFF;
                int b = (v >> 16) & 0xFF;
                int a = (v >>> 24) & 0xFF;
                argb[i] = (a << 24) | (r << 16) | (g << 8) | b;
            }
        } else if (src instanceof java.nio.ShortBuffer) {
            java.nio.ShortBuffer sb = (java.nio.ShortBuffer) src;
            for (int i = 0; i < totalPixels && sb.hasRemaining(); i++) {
                int p = sb.get() & 0xFFFF;
                int r = ((p >> 11) & 0x1F) * 255 / 31;
                int g = ((p >> 5) & 0x3F) * 255 / 63;
                int b = (p & 0x1F) * 255 / 31;
                argb[i] = 0xFF000000 | (r << 16) | (g << 8) | b;
            }
        }
        image.setRGB(0, 0, width, height, argb, 0, width);
    }

    public void copyPixelsToBuffer(java.nio.Buffer dst) {
        if (image == null) throw new IllegalStateException("Bitmap is recycled");
        if (dst == null) throw new IllegalArgumentException("Buffer must not be null");
        int totalPixels = width * height;
        int[] argb = new int[totalPixels];
        image.getRGB(0, 0, width, height, argb, 0, width);
        if (dst instanceof java.nio.ByteBuffer) {
            java.nio.ByteBuffer bb = (java.nio.ByteBuffer) dst;
            if (config == Config.ALPHA_8) {
                for (int i = 0; i < totalPixels && bb.hasRemaining(); i++) {
                    bb.put((byte) ((argb[i] >>> 24) & 0xFF));
                }
            } else if (config == Config.RGB_565) {
                for (int i = 0; i < totalPixels && bb.remaining() >= 2; i++) {
                    int c = argb[i];
                    int r = ((c >> 16) & 0xFF) >> 3;
                    int g = ((c >> 8) & 0xFF) >> 2;
                    int b = (c & 0xFF) >> 3;
                    int p = (r << 11) | (g << 5) | b;
                    bb.put((byte) (p & 0xFF));
                    bb.put((byte) ((p >> 8) & 0xFF));
                }
            } else {
                for (int i = 0; i < totalPixels && bb.remaining() >= 4; i++) {
                    int c = argb[i];
                    bb.put((byte) ((c >> 16) & 0xFF));
                    bb.put((byte) ((c >> 8) & 0xFF));
                    bb.put((byte) (c & 0xFF));
                    bb.put((byte) ((c >>> 24) & 0xFF));
                }
            }
        } else if (dst instanceof java.nio.IntBuffer) {
            java.nio.IntBuffer ib = (java.nio.IntBuffer) dst;
            for (int i = 0; i < totalPixels && ib.hasRemaining(); i++) {
                int c = argb[i];
                int a = (c >>> 24) & 0xFF;
                int r = (c >> 16) & 0xFF;
                int g = (c >> 8) & 0xFF;
                int b = c & 0xFF;
                ib.put((a << 24) | (b << 16) | (g << 8) | r);
            }
        }
    }

    public Bitmap copy(Config config, boolean isMutable) {
        if (image == null) return null;
        Config targetConfig = config != null ? config : Config.ARGB_8888;
        BufferedImage copy = new BufferedImage(width, height, configToBufferedImageType(targetConfig));
        Graphics2D g = copy.createGraphics();
        try {
            g.drawImage(image, 0, 0, null);
        } finally {
            g.dispose();
        }
        Bitmap result = new Bitmap(copy);
        result.mutable = isMutable;
        return result;
    }

    public boolean compress(CompressFormat format, int quality, OutputStream stream) {
        if (stream == null || image == null || recycled) {
            return false;
        }
        int clampedQuality = Math.max(0, Math.min(100, quality));
        CompressFormat fmt = format != null ? format : CompressFormat.JPEG;
        try {
            switch (fmt) {
                case JPEG:
                    return writeJpeg(image, clampedQuality, stream);
                case PNG:
                    boolean wrotePng = ImageIO.write(image, "png", stream);
                    stream.flush();
                    return wrotePng;
                case WEBP:
                case WEBP_LOSSY:
                case WEBP_LOSSLESS: {
                    Iterator<ImageWriter> writers = ImageIO.getImageWritersByFormatName("webp");
                    if (writers.hasNext()) {
                        ImageWriter writer = writers.next();
                        try (ImageOutputStream ios = ImageIO.createImageOutputStream(stream)) {
                            writer.setOutput(ios);
                            ImageWriteParam param = writer.getDefaultWriteParam();
                            if (param.canWriteCompressed()) {
                                param.setCompressionMode(ImageWriteParam.MODE_EXPLICIT);
                                param.setCompressionQuality(clampedQuality / 100.0f);
                            }
                            writer.write(null, new IIOImage(image, null, null), param);
                            ios.flush();
                        } finally {
                            writer.dispose();
                        }
                        stream.flush();
                        return true;
                    }
                    // Pure-Java fallback when no native WebP encoder is available:
                    // PNG for lossless/transparent images, high-quality JPEG for opaque lossy WebP.
                    if (fmt == CompressFormat.WEBP_LOSSY && !image.getColorModel().hasAlpha()) {
                        return writeJpeg(image, clampedQuality, stream);
                    }
                    boolean wroteFallback = ImageIO.write(image, "png", stream);
                    stream.flush();
                    return wroteFallback;
                }
                default:
                    return writeJpeg(image, clampedQuality, stream);
            }
        } catch (IOException e) {
            System.err.println("[ERROR] Bitmap.compress(" + fmt + ") failed: " + e.getMessage());
            return false;
        }
    }

    private static boolean writeJpeg(BufferedImage src, int quality, OutputStream stream) throws IOException {
        // Java's ImageIO JPEG writer requires a 3-channel RGB image without alpha.
        // Passing TYPE_INT_ARGB directly produces corrupt colors or IIOException.
        BufferedImage rgbImage;
        if (src.getType() == BufferedImage.TYPE_INT_RGB || src.getType() == BufferedImage.TYPE_3BYTE_BGR) {
            rgbImage = src;
        } else {
            rgbImage = new BufferedImage(src.getWidth(), src.getHeight(), BufferedImage.TYPE_INT_RGB);
            Graphics2D g = rgbImage.createGraphics();
            try {
                g.setColor(java.awt.Color.WHITE);
                g.fillRect(0, 0, src.getWidth(), src.getHeight());
                g.drawImage(src, 0, 0, null);
            } finally {
                g.dispose();
            }
        }

        Iterator<ImageWriter> writers = ImageIO.getImageWritersByFormatName("jpeg");
        if (!writers.hasNext()) {
            boolean ok = ImageIO.write(rgbImage, "jpg", stream);
            stream.flush();
            return ok;
        }
        ImageWriter writer = writers.next();
        try (ImageOutputStream ios = ImageIO.createImageOutputStream(stream)) {
            writer.setOutput(ios);
            JPEGImageWriteParam jpegParams = new JPEGImageWriteParam(null);
            jpegParams.setCompressionMode(ImageWriteParam.MODE_EXPLICIT);
            jpegParams.setCompressionQuality(quality / 100.0f);
            writer.write(null, new IIOImage(rgbImage, null, null), jpegParams);
            ios.flush();
        } finally {
            writer.dispose();
        }
        stream.flush();
        return true;
    }

    public static Bitmap createBitmap(int width, int height, Config config) {
        return new Bitmap(width, height, config);
    }

    public static Bitmap createBitmap(Bitmap src) {
        return createBitmap(src, 0, 0, src.getWidth(), src.getHeight());
    }

    public static Bitmap createBitmap(Bitmap source, int x, int y, int width, int height) {
        return createBitmap(source, x, y, width, height, null, false);
    }

    public static Bitmap createBitmap(
        Bitmap source,
        int x,
        int y,
        int width,
        int height,
        Matrix m,
        boolean filter
    ) {
        if (source == null || source.image == null) {
            throw new IllegalArgumentException("Source bitmap is null or recycled");
        }
        if (x < 0 || y < 0 || width <= 0 || height <= 0 ||
            x + width > source.width || y + height > source.height) {
            throw new IllegalArgumentException(
                "Invalid crop bounds (" + x + "," + y + "," + width + "," + height +
                    ") for bitmap " + source.width + "x" + source.height
            );
        }
        int type = source.image.getColorModel().hasAlpha()
            ? BufferedImage.TYPE_INT_ARGB
            : BufferedImage.TYPE_INT_RGB;

        BufferedImage cropped = new BufferedImage(width, height, type);
        Graphics2D cg = cropped.createGraphics();
        try {
            cg.drawImage(source.image, 0, 0, width, height, x, y, x + width, y + height, null);
        } finally {
            cg.dispose();
        }

        if (m == null || m.isIdentity()) {
            return new Bitmap(cropped);
        }

        AffineTransform at = m.toAffineTransform();
        Rectangle2D bounds = at.createTransformedShape(new Rectangle2D.Double(0, 0, width, height)).getBounds2D();
        int dstW = Math.max(1, (int) Math.round(bounds.getWidth()));
        int dstH = Math.max(1, (int) Math.round(bounds.getHeight()));
        BufferedImage transformed = new BufferedImage(dstW, dstH, BufferedImage.TYPE_INT_ARGB);
        Graphics2D tg = transformed.createGraphics();
        try {
            if (filter) {
                tg.setRenderingHint(RenderingHints.KEY_INTERPOLATION, RenderingHints.VALUE_INTERPOLATION_BILINEAR);
            }
            tg.translate(-bounds.getX(), -bounds.getY());
            tg.transform(at);
            tg.drawImage(cropped, 0, 0, null);
        } finally {
            tg.dispose();
        }
        return new Bitmap(transformed);
    }

    public static Bitmap createBitmap(int[] colors, int width, int height, Config config) {
        return createBitmap(colors, 0, width, width, height, config);
    }

    public static Bitmap createBitmap(int[] colors, int offset, int stride, int width, int height, Config config) {
        Bitmap bmp = new Bitmap(width, height, config);
        bmp.setPixels(colors, offset, stride, 0, 0, width, height);
        return bmp;
    }

    public static Bitmap createScaledBitmap(Bitmap src, int dstWidth, int dstHeight, boolean filter) {
        if (src == null || src.image == null) {
            throw new IllegalArgumentException("Source bitmap is null or recycled");
        }
        int w = Math.max(1, dstWidth);
        int h = Math.max(1, dstHeight);
        int type = src.image.getColorModel().hasAlpha()
            ? BufferedImage.TYPE_INT_ARGB
            : BufferedImage.TYPE_INT_RGB;
        BufferedImage scaled = new BufferedImage(w, h, type);
        Graphics2D g = scaled.createGraphics();
        try {
            g.setRenderingHint(
                RenderingHints.KEY_INTERPOLATION,
                filter ? RenderingHints.VALUE_INTERPOLATION_BILINEAR : RenderingHints.VALUE_INTERPOLATION_NEAREST_NEIGHBOR
            );
            g.drawImage(src.image, 0, 0, w, h, null);
        } finally {
            g.dispose();
        }
        return new Bitmap(scaled);
    }
}
