package android.graphics;

import java.awt.Font;
import java.io.File;

public class Typeface {
    public static final int NORMAL = 0;
    public static final int BOLD = 1;
    public static final int ITALIC = 2;
    public static final int BOLD_ITALIC = 3;

    public static final Typeface DEFAULT = new Typeface(Font.SANS_SERIF, NORMAL);
    public static final Typeface DEFAULT_BOLD = new Typeface(Font.SANS_SERIF, BOLD);
    public static final Typeface SANS_SERIF = new Typeface(Font.SANS_SERIF, NORMAL);
    public static final Typeface SERIF = new Typeface(Font.SERIF, NORMAL);
    public static final Typeface MONOSPACE = new Typeface(Font.MONOSPACED, NORMAL);

    private final String family;
    private final int style;
    private final Font baseFont;

    private Typeface(String family, int style) {
        this.family = family;
        this.style = style;
        this.baseFont = new Font(family, toAwtStyle(style), 14);
    }

    private Typeface(Font baseFont, int style) {
        this.family = baseFont.getFamily();
        this.style = style;
        this.baseFont = baseFont;
    }

    private static int toAwtStyle(int androidStyle) {
        switch (androidStyle) {
            case BOLD: return Font.BOLD;
            case ITALIC: return Font.ITALIC;
            case BOLD_ITALIC: return Font.BOLD | Font.ITALIC;
            default: return Font.PLAIN;
        }
    }

    public Font toAwtFont(float size) {
        return baseFont.deriveFont(toAwtStyle(style), size > 0 ? size : 14f);
    }

    public int getStyle() {
        return style;
    }

    public boolean isBold() {
        return (style & BOLD) != 0;
    }

    public boolean isItalic() {
        return (style & ITALIC) != 0;
    }

    public static Typeface create(String familyName, int style) {
        if (familyName == null || familyName.isEmpty()) {
            return defaultFromStyle(style);
        }
        return new Typeface(familyName, style);
    }

    public static Typeface create(Typeface family, int style) {
        if (family == null) {
            return defaultFromStyle(style);
        }
        return new Typeface(family.baseFont, style);
    }

    public static Typeface defaultFromStyle(int style) {
        return new Typeface(Font.SANS_SERIF, style);
    }

    public static Typeface createFromFile(File path) {
        try {
            if (path != null && path.exists()) {
                Font f = Font.createFont(Font.TRUETYPE_FONT, path);
                return new Typeface(f, NORMAL);
            }
        } catch (Throwable ignored) {}
        return DEFAULT;
    }

    public static Typeface createFromFile(String path) {
        return path == null ? DEFAULT : createFromFile(new File(path));
    }
}
