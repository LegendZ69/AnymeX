package android.graphics;

import java.awt.Font;
import java.awt.FontMetrics;
import java.awt.Graphics2D;
import java.awt.image.BufferedImage;

public class Paint {
    public static final int ANTI_ALIAS_FLAG = 0x01;
    public static final int FILTER_BITMAP_FLAG = 0x02;
    public static final int DITHER_FLAG = 0x04;
    public static final int UNDERLINE_TEXT_FLAG = 0x08;
    public static final int STRIKE_THRU_TEXT_FLAG = 0x10;
    public static final int FAKE_BOLD_TEXT_FLAG = 0x20;
    public static final int LINEAR_TEXT_FLAG = 0x40;
    public static final int SUBPIXEL_TEXT_FLAG = 0x80;

    public enum Style {
        FILL,
        STROKE,
        FILL_AND_STROKE
    }

    public enum Cap {
        BUTT,
        ROUND,
        SQUARE
    }

    public enum Join {
        MITER,
        ROUND,
        BEVEL
    }

    public enum Align {
        LEFT,
        CENTER,
        RIGHT
    }

    public static class FontMetrics {
        public float top;
        public float ascent;
        public float descent;
        public float bottom;
        public float leading;
    }

    public static class FontMetricsInt {
        public int top;
        public int ascent;
        public int descent;
        public int bottom;
        public int leading;
    }

    private static final BufferedImage METRICS_IMAGE =
        new BufferedImage(1, 1, BufferedImage.TYPE_INT_ARGB);

    private int flags;
    private int color = Color.BLACK;
    private Style style = Style.FILL;
    private float strokeWidth = 1.0f;
    private float textSize = 14.0f;
    private Typeface typeface = Typeface.DEFAULT;
    private Align textAlign = Align.LEFT;
    private Cap strokeCap = Cap.BUTT;
    private Join strokeJoin = Join.MITER;
    private Xfermode xfermode;
    private ColorFilter colorFilter;
    private float letterSpacing = 0f;
    private float textScaleX = 1f;

    public Paint() {}

    public Paint(int flags) {
        this.flags = flags;
    }

    public Paint(Paint paint) {
        set(paint);
    }

    public void reset() {
        flags = 0;
        color = Color.BLACK;
        style = Style.FILL;
        strokeWidth = 1.0f;
        textSize = 14.0f;
        typeface = Typeface.DEFAULT;
        textAlign = Align.LEFT;
        strokeCap = Cap.BUTT;
        strokeJoin = Join.MITER;
        xfermode = null;
        colorFilter = null;
        letterSpacing = 0f;
        textScaleX = 1f;
    }

    public void set(Paint src) {
        if (src == null) return;
        this.flags = src.flags;
        this.color = src.color;
        this.style = src.style;
        this.strokeWidth = src.strokeWidth;
        this.textSize = src.textSize;
        this.typeface = src.typeface;
        this.textAlign = src.textAlign;
        this.strokeCap = src.strokeCap;
        this.strokeJoin = src.strokeJoin;
        this.xfermode = src.xfermode;
        this.colorFilter = src.colorFilter;
        this.letterSpacing = src.letterSpacing;
        this.textScaleX = src.textScaleX;
    }

    public int getFlags() { return flags; }
    public void setFlags(int flags) { this.flags = flags; }

    public boolean isAntiAlias() { return (flags & ANTI_ALIAS_FLAG) != 0; }
    public void setAntiAlias(boolean aa) {
        if (aa) flags |= ANTI_ALIAS_FLAG;
        else flags &= ~ANTI_ALIAS_FLAG;
    }

    public boolean isFilterBitmap() { return (flags & FILTER_BITMAP_FLAG) != 0; }
    public void setFilterBitmap(boolean filter) {
        if (filter) flags |= FILTER_BITMAP_FLAG;
        else flags &= ~FILTER_BITMAP_FLAG;
    }

    public boolean isDither() { return (flags & DITHER_FLAG) != 0; }
    public void setDither(boolean dither) {
        if (dither) flags |= DITHER_FLAG;
        else flags &= ~DITHER_FLAG;
    }

    public boolean isFakeBoldText() { return (flags & FAKE_BOLD_TEXT_FLAG) != 0; }
    public void setFakeBoldText(boolean fakeBoldText) {
        if (fakeBoldText) flags |= FAKE_BOLD_TEXT_FLAG;
        else flags &= ~FAKE_BOLD_TEXT_FLAG;
    }

    public void setUnderlineText(boolean underline) {
        if (underline) flags |= UNDERLINE_TEXT_FLAG;
        else flags &= ~UNDERLINE_TEXT_FLAG;
    }

    public void setStrikeThruText(boolean strike) {
        if (strike) flags |= STRIKE_THRU_TEXT_FLAG;
        else flags &= ~STRIKE_THRU_TEXT_FLAG;
    }

    public void setSubpixelText(boolean subpixel) {
        if (subpixel) flags |= SUBPIXEL_TEXT_FLAG;
        else flags &= ~SUBPIXEL_TEXT_FLAG;
    }

    public int getColor() { return color; }
    public void setColor(int color) { this.color = color; }

    public int getAlpha() { return (color >>> 24) & 0xFF; }
    public void setAlpha(int a) {
        this.color = ((a & 0xFF) << 24) | (this.color & 0x00FFFFFF);
    }

    public void setARGB(int a, int r, int g, int b) {
        this.color = Color.argb(a, r, g, b);
    }

    public Style getStyle() { return style; }
    public void setStyle(Style style) { this.style = style != null ? style : Style.FILL; }

    public float getStrokeWidth() { return strokeWidth; }
    public void setStrokeWidth(float width) { this.strokeWidth = width; }

    public Cap getStrokeCap() { return strokeCap; }
    public void setStrokeCap(Cap cap) { this.strokeCap = cap != null ? cap : Cap.BUTT; }

    public Join getStrokeJoin() { return strokeJoin; }
    public void setStrokeJoin(Join join) { this.strokeJoin = join != null ? join : Join.MITER; }

    public float getTextSize() { return textSize; }
    public void setTextSize(float textSize) { this.textSize = textSize; }

    public Typeface getTypeface() { return typeface; }
    public Typeface setTypeface(Typeface typeface) {
        this.typeface = typeface != null ? typeface : Typeface.DEFAULT;
        return this.typeface;
    }

    public Align getTextAlign() { return textAlign; }
    public void setTextAlign(Align align) { this.textAlign = align != null ? align : Align.LEFT; }

    public Xfermode getXfermode() { return xfermode; }
    public Xfermode setXfermode(Xfermode xfermode) {
        this.xfermode = xfermode;
        return xfermode;
    }

    public ColorFilter getColorFilter() { return colorFilter; }
    public ColorFilter setColorFilter(ColorFilter filter) {
        this.colorFilter = filter;
        return filter;
    }

    public float getLetterSpacing() { return letterSpacing; }
    public void setLetterSpacing(float letterSpacing) { this.letterSpacing = letterSpacing; }

    public float getTextScaleX() { return textScaleX; }
    public void setTextScaleX(float scaleX) { this.textScaleX = scaleX; }

    public Font toAwtFont() {
        Typeface tf = typeface != null ? typeface : Typeface.DEFAULT;
        Font f = tf.toAwtFont(textSize);
        if (isFakeBoldText() && !f.isBold()) {
            f = f.deriveFont(f.getStyle() | Font.BOLD);
        }
        return f;
    }

    public java.awt.Color toAwtColor() {
        return new java.awt.Color(color, true);
    }

    public boolean hasGlyph(String string) {
        if (string == null || string.isEmpty()) return false;
        Font f = toAwtFont();
        return f.canDisplayUpTo(string) == -1;
    }

    public float measureText(String text) {
        if (text == null || text.isEmpty()) return 0f;
        Graphics2D g = METRICS_IMAGE.createGraphics();
        try {
            java.awt.FontMetrics fm = g.getFontMetrics(toAwtFont());
            return fm.stringWidth(text);
        } finally {
            g.dispose();
        }
    }

    public float measureText(CharSequence text, int start, int end) {
        if (text == null || start >= end) return 0f;
        return measureText(text.subSequence(start, end).toString());
    }

    public float measureText(char[] text, int index, int count) {
        if (text == null || count <= 0) return 0f;
        return measureText(new String(text, index, count));
    }

    public float getFontMetrics(FontMetrics metrics) {
        Graphics2D g = METRICS_IMAGE.createGraphics();
        try {
            java.awt.FontMetrics fm = g.getFontMetrics(toAwtFont());
            float ascent = -fm.getAscent();
            float descent = fm.getDescent();
            float leading = fm.getLeading();
            if (metrics != null) {
                metrics.top = -fm.getMaxAscent();
                metrics.ascent = ascent;
                metrics.descent = descent;
                metrics.bottom = fm.getMaxDescent();
                metrics.leading = leading;
            }
            return descent - ascent + leading;
        } finally {
            g.dispose();
        }
    }

    public FontMetrics getFontMetrics() {
        FontMetrics fm = new FontMetrics();
        getFontMetrics(fm);
        return fm;
    }

    public int getFontMetricsInt(FontMetricsInt fmi) {
        FontMetrics fm = getFontMetrics();
        if (fmi != null) {
            fmi.top = (int) Math.floor(fm.top);
            fmi.ascent = (int) Math.round(fm.ascent);
            fmi.descent = (int) Math.round(fm.descent);
            fmi.bottom = (int) Math.ceil(fm.bottom);
            fmi.leading = (int) Math.round(fm.leading);
        }
        return (int) Math.ceil(fm.descent - fm.ascent + fm.leading);
    }

    public FontMetricsInt getFontMetricsInt() {
        FontMetricsInt fmi = new FontMetricsInt();
        getFontMetricsInt(fmi);
        return fmi;
    }

    public float ascent() {
        return getFontMetrics().ascent;
    }

    public float descent() {
        return getFontMetrics().descent;
    }

    public void getTextBounds(String text, int start, int end, Rect bounds) {
        if (bounds == null) return;
        if (text == null || start >= end) {
            bounds.set(0, 0, 0, 0);
            return;
        }
        String sub = text.substring(start, end);
        FontMetrics fm = getFontMetrics();
        int w = Math.round(measureText(sub));
        bounds.set(0, Math.round(fm.ascent), w, Math.round(fm.descent));
    }
}
