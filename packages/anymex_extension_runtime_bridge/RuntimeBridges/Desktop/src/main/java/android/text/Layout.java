package android.text;

import android.graphics.Canvas;

public abstract class Layout {
    public enum Alignment {
        ALIGN_NORMAL,
        ALIGN_OPPOSITE,
        ALIGN_CENTER
    }

    protected final CharSequence text;
    protected final TextPaint paint;
    protected final int width;
    protected final Alignment alignment;
    protected final float spacingMult;
    protected final float spacingAdd;

    protected Layout(
        CharSequence text,
        TextPaint paint,
        int width,
        Alignment align,
        float spacingMult,
        float spacingAdd
    ) {
        this.text = text != null ? text : "";
        this.paint = paint != null ? paint : new TextPaint();
        this.width = Math.max(0, width);
        this.alignment = align != null ? align : Alignment.ALIGN_NORMAL;
        this.spacingMult = spacingMult;
        this.spacingAdd = spacingAdd;
    }

    public final CharSequence getText() { return text; }
    public final TextPaint getPaint() { return paint; }
    public final int getWidth() { return width; }
    public final Alignment getAlignment() { return alignment; }
    public final float getSpacingMultiplier() { return spacingMult; }
    public final float getSpacingAdd() { return spacingAdd; }

    public abstract int getLineCount();
    public abstract int getHeight();
    public abstract int getLineTop(int line);
    public abstract int getLineBottom(int line);
    public abstract int getLineBaseline(int line);
    public abstract float getLineWidth(int line);
    public abstract void draw(Canvas canvas);
}
