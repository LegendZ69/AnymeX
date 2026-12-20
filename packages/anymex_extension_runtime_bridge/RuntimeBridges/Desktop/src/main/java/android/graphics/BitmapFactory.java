package android.graphics;

import java.awt.Graphics2D;
import java.awt.RenderingHints;
import java.awt.image.BufferedImage;
import java.io.ByteArrayInputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.util.Iterator;
import javax.imageio.ImageIO;
import javax.imageio.ImageReader;
import javax.imageio.spi.IIORegistry;
import javax.imageio.spi.ImageReaderSpi;
import javax.imageio.stream.ImageInputStream;

public class BitmapFactory {
    static {
        // Avoid writing temp cache files for every decoded manga page.
        ImageIO.setUseCache(false);
        // Explicitly register TwelveMonkeys WebP reader SPI in case fat-JAR merging drops META-INF/services.
        try {
            Class<?> spiClass = Class.forName("com.twelvemonkeys.imageio.plugins.webp.WebPImageReaderSpi");
            Object spi = spiClass.getDeclaredConstructor().newInstance();
            if (spi instanceof ImageReaderSpi) {
                IIORegistry.getDefaultInstance().registerServiceProvider((ImageReaderSpi) spi);
            }
        } catch (Throwable ignored) {}
    }

    public static class Options {
        public Bitmap.Config inPreferredConfig = Bitmap.Config.ARGB_8888;
        public int inSampleSize = 1;
        public boolean inJustDecodeBounds = false;
        public boolean inScaled = false;
        public boolean inMutable = false;
        public boolean inPremultiplied = true;
        public int inDensity = 0;
        public int inTargetDensity = 0;
        public int outWidth = -1;
        public int outHeight = -1;
        public String outMimeType = null;
    }

    public static Bitmap decodeStream(InputStream is) {
        return decodeStream(is, null, null);
    }

    public static Bitmap decodeStream(InputStream is, Rect outPadding, Options opts) {
        if (is == null) return null;
        try {
            return decodeInternal(is, opts);
        } catch (Throwable e) {
            System.err.println("[ERROR] BitmapFactory.decodeStream failed: " + e.getMessage());
            return null;
        }
    }

    public static Bitmap decodeByteArray(byte[] data, int offset, int length) {
        return decodeByteArray(data, offset, length, null);
    }

    public static Bitmap decodeByteArray(byte[] data, int offset, int length, Options opts) {
        if (data == null || offset < 0 || length <= 0 || offset + length > data.length) {
            return null;
        }
        try (ByteArrayInputStream bais = new ByteArrayInputStream(data, offset, length)) {
            return decodeInternal(bais, opts);
        } catch (Throwable e) {
            System.err.println("[ERROR] BitmapFactory.decodeByteArray failed: " + e.getMessage());
            return null;
        }
    }

    public static Bitmap decodeFile(String pathName) {
        return decodeFile(pathName, null);
    }

    public static Bitmap decodeFile(String pathName, Options opts) {
        if (pathName == null || pathName.isEmpty()) return null;
        File file = new File(pathName);
        if (!file.exists()) return null;
        try (FileInputStream fis = new FileInputStream(file)) {
            return decodeInternal(fis, opts);
        } catch (Throwable e) {
            System.err.println("[ERROR] BitmapFactory.decodeFile failed: " + e.getMessage());
            return null;
        }
    }

    private static Bitmap decodeInternal(InputStream is, Options opts) throws IOException {
        byte[] bytes = is.readAllBytes();
        if (bytes.length == 0) {
            return null;
        }
        Bitmap decoded = decodeBytesWithImageIO(bytes, opts);
        if (decoded != null || (opts != null && opts.inJustDecodeBounds && opts.outWidth > 0)) {
            return decoded;
        }
        // Fallback for formats not supported by ImageIO (e.g. AVIF / HEIF / JXL).
        if (com.anymex.desktop.ImageTranscoder.isAvifOrHeifOrJxl(bytes, null)) {
            com.anymex.desktop.ImageTranscoder.TranscodedImage transcoded =
                com.anymex.desktop.ImageTranscoder.transcodeToStandardImage(bytes, null);
            if (transcoded != null && transcoded.getBytes().length > 0) {
                return decodeBytesWithImageIO(transcoded.getBytes(), opts);
            }
        }
        return null;
    }

    private static Bitmap decodeBytesWithImageIO(byte[] bytes, Options opts) throws IOException {
        try (ImageInputStream iis = ImageIO.createImageInputStream(new ByteArrayInputStream(bytes))) {
            if (iis == null) {
                return null;
            }
            Iterator<ImageReader> readers = ImageIO.getImageReaders(iis);
            if (!readers.hasNext()) {
                return null;
            }
            ImageReader reader = readers.next();
            try {
                reader.setInput(iis, true, true);
                int width = reader.getWidth(0);
                int height = reader.getHeight(0);
                String formatName = reader.getFormatName();

                if (opts != null) {
                    opts.outWidth = width;
                    opts.outHeight = height;
                    opts.outMimeType = mimeForFormat(formatName);
                    if (opts.inJustDecodeBounds) {
                        return null;
                    }
                }

                BufferedImage raw = reader.read(0);
                if (raw == null) return null;

                int sampleSize = (opts != null && opts.inSampleSize > 1) ? opts.inSampleSize : 1;
                if (sampleSize > 1) {
                    int sw = Math.max(1, raw.getWidth() / sampleSize);
                    int sh = Math.max(1, raw.getHeight() / sampleSize);
                    raw = resizeToStandard(raw, sw, sh, opts);
                    if (opts != null) {
                        opts.outWidth = sw;
                        opts.outHeight = sh;
                    }
                } else {
                    raw = normalizeBufferedImage(raw, opts);
                }

                return new Bitmap(raw);
            } finally {
                reader.dispose();
            }
        }
    }

    private static BufferedImage normalizeBufferedImage(BufferedImage src, Options opts) {
        int desiredType = preferredImageType(src, opts);
        if (src.getType() == desiredType &&
            (desiredType == BufferedImage.TYPE_INT_ARGB || desiredType == BufferedImage.TYPE_INT_RGB)) {
            return src;
        }
        return resizeToStandard(src, src.getWidth(), src.getHeight(), opts);
    }

    private static BufferedImage resizeToStandard(BufferedImage src, int w, int h, Options opts) {
        int targetType = preferredImageType(src, opts);
        BufferedImage out = new BufferedImage(w, h, targetType);
        Graphics2D g = out.createGraphics();
        try {
            if (w != src.getWidth() || h != src.getHeight()) {
                g.setRenderingHint(RenderingHints.KEY_INTERPOLATION, RenderingHints.VALUE_INTERPOLATION_BILINEAR);
            }
            g.drawImage(src, 0, 0, w, h, null);
        } finally {
            g.dispose();
        }
        return out;
    }

    private static int preferredImageType(BufferedImage src, Options opts) {
        if (opts != null && opts.inPreferredConfig == Bitmap.Config.RGB_565) {
            return BufferedImage.TYPE_INT_RGB;
        }
        return src.getColorModel().hasAlpha() ? BufferedImage.TYPE_INT_ARGB : BufferedImage.TYPE_INT_RGB;
    }

    private static String mimeForFormat(String formatName) {
        if (formatName == null) return null;
        switch (formatName.toLowerCase(java.util.Locale.ROOT)) {
            case "jpg":
            case "jpeg":
                return "image/jpeg";
            case "png":
                return "image/png";
            case "webp":
                return "image/webp";
            case "gif":
                return "image/gif";
            case "bmp":
                return "image/bmp";
            default:
                return "image/" + formatName.toLowerCase(java.util.Locale.ROOT);
        }
    }
}
