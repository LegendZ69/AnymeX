package android.graphics;

import java.awt.AlphaComposite;
import java.awt.BasicStroke;
import java.awt.Composite;
import java.awt.Graphics2D;
import java.awt.RenderingHints;
import java.awt.Shape;
import java.awt.geom.AffineTransform;
import java.awt.geom.Ellipse2D;
import java.awt.geom.Line2D;
import java.awt.geom.Rectangle2D;
import java.awt.geom.RoundRectangle2D;
import java.awt.image.BufferedImage;
import java.util.ArrayDeque;
import java.util.Deque;

public class Canvas {
    private static final class SavedState {
        final AffineTransform transform;
        final Shape clip;

        SavedState(AffineTransform transform, Shape clip) {
            this.transform = transform;
            this.clip = clip;
        }
    }

    private BufferedImage targetImage;
    private Graphics2D g2d;
    private final Deque<SavedState> stateStack = new ArrayDeque<>();

    public Canvas() {}

    public Canvas(Bitmap bitmap) {
        setBitmap(bitmap);
    }

    public void setBitmap(Bitmap bitmap) {
        if (this.g2d != null) {
            this.g2d.dispose();
            this.g2d = null;
        }
        this.stateStack.clear();
        if (bitmap == null || bitmap.getImage() == null) {
            this.targetImage = null;
            return;
        }
        this.targetImage = bitmap.getImage();
        this.g2d = this.targetImage.createGraphics();
    }

    public Graphics2D getGraphics2D() {
        return g2d;
    }

    public int getWidth() {
        return targetImage != null ? targetImage.getWidth() : 0;
    }

    public int getHeight() {
        return targetImage != null ? targetImage.getHeight() : 0;
    }

    public void drawBitmap(Bitmap bitmap, float left, float top, Paint paint) {
        if (g2d == null || bitmap == null || bitmap.getImage() == null) return;
        Composite prevComp = g2d.getComposite();
        try {
            applyBitmapPaint(paint);
            g2d.drawImage(bitmap.getImage(), Math.round(left), Math.round(top), null);
        } finally {
            g2d.setComposite(prevComp);
        }
    }

    public void drawBitmap(Bitmap bitmap, Rect src, Rect dst, Paint paint) {
        if (g2d == null || bitmap == null || bitmap.getImage() == null || dst == null) return;
        BufferedImage img = bitmap.getImage();
        int sx1 = src != null ? src.left : 0;
        int sy1 = src != null ? src.top : 0;
        int sx2 = src != null ? src.right : img.getWidth();
        int sy2 = src != null ? src.bottom : img.getHeight();
        Composite prevComp = g2d.getComposite();
        try {
            applyBitmapPaint(paint);
            g2d.drawImage(img, dst.left, dst.top, dst.right, dst.bottom, sx1, sy1, sx2, sy2, null);
        } finally {
            g2d.setComposite(prevComp);
        }
    }

    public void drawBitmap(Bitmap bitmap, Rect src, RectF dst, Paint paint) {
        if (dst == null) return;
        drawBitmap(
            bitmap,
            src,
            new Rect(Math.round(dst.left), Math.round(dst.top), Math.round(dst.right), Math.round(dst.bottom)),
            paint
        );
    }

    public void drawBitmap(Bitmap bitmap, Matrix matrix, Paint paint) {
        if (g2d == null || bitmap == null || bitmap.getImage() == null) return;
        Composite prevComp = g2d.getComposite();
        try {
            applyBitmapPaint(paint);
            if (matrix != null) {
                g2d.drawImage(bitmap.getImage(), matrix.toAffineTransform(), null);
            } else {
                g2d.drawImage(bitmap.getImage(), 0, 0, null);
            }
        } finally {
            g2d.setComposite(prevComp);
        }
    }

    public void drawColor(int color) {
        drawColor(color, PorterDuff.Mode.SRC_OVER);
    }

    public void drawColor(long color) {
        drawColor((int) color, PorterDuff.Mode.SRC_OVER);
    }

    public void drawColor(int color, PorterDuff.Mode mode) {
        if (g2d == null || targetImage == null) return;
        Composite prevComp = g2d.getComposite();
        try {
            g2d.setComposite(toAlphaComposite(mode, 1.0f));
            g2d.setColor(new java.awt.Color(color, true));
            g2d.fillRect(0, 0, targetImage.getWidth(), targetImage.getHeight());
        } finally {
            g2d.setComposite(prevComp);
        }
    }

    public void drawARGB(int a, int r, int g, int b) {
        drawColor(Color.argb(a, r, g, b));
    }

    public void drawRGB(int r, int g, int b) {
        drawColor(Color.rgb(r, g, b));
    }

    public void drawRect(float left, float top, float right, float bottom, Paint paint) {
        if (g2d == null) return;
        Rectangle2D.Float rect = new Rectangle2D.Float(left, top, right - left, bottom - top);
        drawShape(rect, paint);
    }

    public void drawRect(Rect r, Paint paint) {
        if (r == null) return;
        drawRect(r.left, r.top, r.right, r.bottom, paint);
    }

    public void drawRect(RectF r, Paint paint) {
        if (r == null) return;
        drawRect(r.left, r.top, r.right, r.bottom, paint);
    }

    public void drawRoundRect(RectF rect, float rx, float ry, Paint paint) {
        if (rect == null) return;
        drawRoundRect(rect.left, rect.top, rect.right, rect.bottom, rx, ry, paint);
    }

    public void drawRoundRect(float left, float top, float right, float bottom, float rx, float ry, Paint paint) {
        if (g2d == null) return;
        RoundRectangle2D.Float rr = new RoundRectangle2D.Float(left, top, right - left, bottom - top, rx * 2f, ry * 2f);
        drawShape(rr, paint);
    }

    public void drawCircle(float cx, float cy, float radius, Paint paint) {
        if (g2d == null) return;
        Ellipse2D.Float circle = new Ellipse2D.Float(cx - radius, cy - radius, radius * 2f, radius * 2f);
        drawShape(circle, paint);
    }

    public void drawLine(float startX, float startY, float stopX, float stopY, Paint paint) {
        if (g2d == null) return;
        Composite prevComp = g2d.getComposite();
        try {
            applyPaint(paint);
            g2d.draw(new Line2D.Float(startX, startY, stopX, stopY));
        } finally {
            g2d.setComposite(prevComp);
        }
    }

    public void drawPath(Path path, Paint paint) {
        if (g2d == null || path == null) return;
        drawShape(path.toPath2D(), paint);
    }

    public void drawText(String text, float x, float y, Paint paint) {
        if (g2d == null || text == null || text.isEmpty()) return;
        Composite prevComp = g2d.getComposite();
        try {
            applyPaint(paint);
            float drawX = x;
            if (paint != null && paint.getTextAlign() != Paint.Align.LEFT) {
                float w = paint.measureText(text);
                if (paint.getTextAlign() == Paint.Align.CENTER) drawX -= w / 2f;
                else if (paint.getTextAlign() == Paint.Align.RIGHT) drawX -= w;
            }
            g2d.drawString(text, drawX, y);
        } finally {
            g2d.setComposite(prevComp);
        }
    }

    public void drawText(String text, int start, int end, float x, float y, Paint paint) {
        if (text == null || start >= end) return;
        drawText(text.substring(start, end), x, y, paint);
    }

    public void drawText(CharSequence text, int start, int end, float x, float y, Paint paint) {
        if (text == null || start >= end) return;
        drawText(text.subSequence(start, end).toString(), x, y, paint);
    }

    public void drawText(char[] text, int index, int count, float x, float y, Paint paint) {
        if (text == null || count <= 0) return;
        drawText(new String(text, index, count), x, y, paint);
    }

    public void translate(float dx, float dy) {
        if (g2d != null) g2d.translate(dx, dy);
    }

    public void scale(float sx, float sy) {
        if (g2d != null) g2d.scale(sx, sy);
    }

    public final void scale(float sx, float sy, float px, float py) {
        if (g2d == null) return;
        translate(px, py);
        scale(sx, sy);
        translate(-px, -py);
    }

    public void rotate(float degrees) {
        if (g2d != null) g2d.rotate(Math.toRadians(degrees));
    }

    public final void rotate(float degrees, float px, float py) {
        if (g2d == null) return;
        translate(px, py);
        rotate(degrees);
        translate(-px, -py);
    }

    public void concat(Matrix matrix) {
        if (g2d != null && matrix != null) {
            g2d.transform(matrix.toAffineTransform());
        }
    }

    public void setMatrix(Matrix matrix) {
        if (g2d != null) {
            if (matrix == null) g2d.setTransform(new AffineTransform());
            else g2d.setTransform(matrix.toAffineTransform());
        }
    }

    public boolean clipRect(float left, float top, float right, float bottom) {
        if (g2d == null) return false;
        g2d.clip(new Rectangle2D.Float(left, top, right - left, bottom - top));
        return g2d.getClipBounds() != null && !g2d.getClipBounds().isEmpty();
    }

    public boolean clipRect(int left, int top, int right, int bottom) {
        return clipRect((float) left, (float) top, (float) right, (float) bottom);
    }

    public boolean clipRect(Rect rect) {
        return rect != null && clipRect(rect.left, rect.top, rect.right, rect.bottom);
    }

    public boolean clipRect(RectF rect) {
        return rect != null && clipRect(rect.left, rect.top, rect.right, rect.bottom);
    }

    public boolean getClipBounds(Rect bounds) {
        if (bounds == null) return false;
        if (g2d == null || targetImage == null) {
            bounds.setEmpty();
            return false;
        }
        java.awt.Rectangle clip = g2d.getClipBounds();
        if (clip == null) {
            bounds.set(0, 0, targetImage.getWidth(), targetImage.getHeight());
            return !bounds.isEmpty();
        }
        bounds.set(clip.x, clip.y, clip.x + clip.width, clip.y + clip.height);
        return !bounds.isEmpty();
    }

    public int save() {
        int count = stateStack.size() + 1;
        if (g2d != null) {
            stateStack.push(new SavedState(new AffineTransform(g2d.getTransform()), g2d.getClip()));
        } else {
            stateStack.push(new SavedState(new AffineTransform(), null));
        }
        return count;
    }

    public int getSaveCount() {
        return stateStack.size() + 1;
    }

    public void restore() {
        if (stateStack.isEmpty()) return;
        SavedState state = stateStack.pop();
        if (g2d != null) {
            g2d.setTransform(state.transform);
            g2d.setClip(state.clip);
        }
    }

    public void restoreToCount(int saveCount) {
        int target = Math.max(1, saveCount);
        while (getSaveCount() > target) {
            restore();
        }
    }

    private void drawShape(Shape shape, Paint paint) {
        Composite prevComp = g2d.getComposite();
        try {
            applyPaint(paint);
            Paint.Style style = paint != null ? paint.getStyle() : Paint.Style.FILL;
            if (style == Paint.Style.FILL || style == Paint.Style.FILL_AND_STROKE) {
                g2d.fill(shape);
            }
            if (style == Paint.Style.STROKE || style == Paint.Style.FILL_AND_STROKE) {
                g2d.draw(shape);
            }
        } finally {
            g2d.setComposite(prevComp);
        }
    }

    private void applyBitmapPaint(Paint paint) {
        if (paint == null) {
            g2d.setComposite(AlphaComposite.SrcOver);
            g2d.setRenderingHint(RenderingHints.KEY_INTERPOLATION, RenderingHints.VALUE_INTERPOLATION_BILINEAR);
            return;
        }
        float alpha = paint.getAlpha() / 255.0f;
        PorterDuff.Mode mode = PorterDuff.Mode.SRC_OVER;
        if (paint.getXfermode() instanceof PorterDuffXfermode) {
            mode = ((PorterDuffXfermode) paint.getXfermode()).mode;
        }
        g2d.setComposite(toAlphaComposite(mode, alpha));
        g2d.setRenderingHint(
            RenderingHints.KEY_INTERPOLATION,
            paint.isFilterBitmap()
                ? RenderingHints.VALUE_INTERPOLATION_BILINEAR
                : RenderingHints.VALUE_INTERPOLATION_NEAREST_NEIGHBOR
        );
    }

    private void applyPaint(Paint paint) {
        if (paint == null) return;
        g2d.setColor(paint.toAwtColor());
        g2d.setFont(paint.toAwtFont());
        g2d.setStroke(new BasicStroke(Math.max(0.5f, paint.getStrokeWidth())));
        g2d.setRenderingHint(
            RenderingHints.KEY_ANTIALIASING,
            paint.isAntiAlias() ? RenderingHints.VALUE_ANTIALIAS_ON : RenderingHints.VALUE_ANTIALIAS_OFF
        );
        g2d.setRenderingHint(
            RenderingHints.KEY_TEXT_ANTIALIASING,
            paint.isAntiAlias() ? RenderingHints.VALUE_TEXT_ANTIALIAS_ON : RenderingHints.VALUE_TEXT_ANTIALIAS_OFF
        );
        if (paint.getXfermode() instanceof PorterDuffXfermode) {
            PorterDuff.Mode mode = ((PorterDuffXfermode) paint.getXfermode()).mode;
            g2d.setComposite(toAlphaComposite(mode, 1.0f));
        }
    }

    private static AlphaComposite toAlphaComposite(PorterDuff.Mode mode, float alpha) {
        float clamped = Math.max(0.0f, Math.min(1.0f, alpha));
        if (mode == null) return AlphaComposite.getInstance(AlphaComposite.SRC_OVER, clamped);
        switch (mode) {
            case CLEAR: return AlphaComposite.getInstance(AlphaComposite.CLEAR, clamped);
            case SRC: return AlphaComposite.getInstance(AlphaComposite.SRC, clamped);
            case DST: return AlphaComposite.getInstance(AlphaComposite.DST, clamped);
            case DST_OVER: return AlphaComposite.getInstance(AlphaComposite.DST_OVER, clamped);
            case SRC_IN: return AlphaComposite.getInstance(AlphaComposite.SRC_IN, clamped);
            case DST_IN: return AlphaComposite.getInstance(AlphaComposite.DST_IN, clamped);
            case SRC_OUT: return AlphaComposite.getInstance(AlphaComposite.SRC_OUT, clamped);
            case DST_OUT: return AlphaComposite.getInstance(AlphaComposite.DST_OUT, clamped);
            case SRC_ATOP: return AlphaComposite.getInstance(AlphaComposite.SRC_ATOP, clamped);
            case DST_ATOP: return AlphaComposite.getInstance(AlphaComposite.DST_ATOP, clamped);
            case XOR: return AlphaComposite.getInstance(AlphaComposite.XOR, clamped);
            case SRC_OVER:
            default:
                return AlphaComposite.getInstance(AlphaComposite.SRC_OVER, clamped);
        }
    }
}
