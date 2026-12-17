package android.graphics;

import java.awt.geom.Path2D;

public class Path {
    public enum Direction {
        CW,
        CCW
    }

    public enum FillType {
        WINDING,
        EVEN_ODD,
        INVERSE_WINDING,
        INVERSE_EVEN_ODD
    }

    private final Path2D.Float path = new Path2D.Float();

    public Path() {}

    public Path(Path src) {
        if (src != null) {
            path.append(src.path, false);
        }
    }

    public Path2D.Float toPath2D() {
        return path;
    }

    public void reset() {
        path.reset();
    }

    public void moveTo(float x, float y) {
        path.moveTo(x, y);
    }

    public void lineTo(float x, float y) {
        path.lineTo(x, y);
    }

    public void quadTo(float x1, float y1, float x2, float y2) {
        path.quadTo(x1, y1, x2, y2);
    }

    public void cubicTo(float x1, float y1, float x2, float y2, float x3, float y3) {
        path.curveTo(x1, y1, x2, y2, x3, y3);
    }

    public void close() {
        path.closePath();
    }

    public void addRect(float left, float top, float right, float bottom, Direction dir) {
        path.append(new java.awt.geom.Rectangle2D.Float(left, top, right - left, bottom - top), false);
    }

    public void addRect(RectF rect, Direction dir) {
        addRect(rect.left, rect.top, rect.right, rect.bottom, dir);
    }

    public void addRoundRect(RectF rect, float rx, float ry, Direction dir) {
        path.append(
            new java.awt.geom.RoundRectangle2D.Float(
                rect.left, rect.top, rect.width(), rect.height(), rx * 2f, ry * 2f
            ),
            false
        );
    }

    public void addCircle(float x, float y, float radius, Direction dir) {
        path.append(
            new java.awt.geom.Ellipse2D.Float(x - radius, y - radius, radius * 2f, radius * 2f),
            false
        );
    }
}
