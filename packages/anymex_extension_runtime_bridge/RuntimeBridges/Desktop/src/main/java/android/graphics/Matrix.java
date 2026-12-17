package android.graphics;

import java.awt.geom.AffineTransform;

public class Matrix {
    private final AffineTransform transform = new AffineTransform();

    public Matrix() {}

    public Matrix(Matrix src) {
        if (src != null) {
            this.transform.setTransform(src.transform);
        }
    }

    public AffineTransform toAffineTransform() {
        return new AffineTransform(transform);
    }

    public boolean isIdentity() {
        return transform.isIdentity();
    }

    public void reset() {
        transform.setToIdentity();
    }

    public void set(Matrix src) {
        if (src == null) {
            reset();
        } else {
            transform.setTransform(src.transform);
        }
    }

    public void setTranslate(float dx, float dy) {
        transform.setToTranslation(dx, dy);
    }

    public boolean preTranslate(float dx, float dy) {
        transform.translate(dx, dy);
        return true;
    }

    public boolean postTranslate(float dx, float dy) {
        AffineTransform t = AffineTransform.getTranslateInstance(dx, dy);
        t.concatenate(transform);
        transform.setTransform(t);
        return true;
    }

    public void setScale(float sx, float sy) {
        transform.setToScale(sx, sy);
    }

    public void setScale(float sx, float sy, float px, float py) {
        transform.setToIdentity();
        transform.translate(px, py);
        transform.scale(sx, sy);
        transform.translate(-px, -py);
    }

    public boolean preScale(float sx, float sy) {
        transform.scale(sx, sy);
        return true;
    }

    public boolean preScale(float sx, float sy, float px, float py) {
        transform.translate(px, py);
        transform.scale(sx, sy);
        transform.translate(-px, -py);
        return true;
    }

    public boolean postScale(float sx, float sy) {
        AffineTransform t = AffineTransform.getScaleInstance(sx, sy);
        t.concatenate(transform);
        transform.setTransform(t);
        return true;
    }

    public boolean postScale(float sx, float sy, float px, float py) {
        AffineTransform t = new AffineTransform();
        t.translate(px, py);
        t.scale(sx, sy);
        t.translate(-px, -py);
        t.concatenate(transform);
        transform.setTransform(t);
        return true;
    }

    public void setRotate(float degrees) {
        transform.setToRotation(Math.toRadians(degrees));
    }

    public void setRotate(float degrees, float px, float py) {
        transform.setToRotation(Math.toRadians(degrees), px, py);
    }

    public boolean preRotate(float degrees) {
        transform.rotate(Math.toRadians(degrees));
        return true;
    }

    public boolean preRotate(float degrees, float px, float py) {
        transform.rotate(Math.toRadians(degrees), px, py);
        return true;
    }

    public boolean postRotate(float degrees) {
        AffineTransform t = AffineTransform.getRotateInstance(Math.toRadians(degrees));
        t.concatenate(transform);
        transform.setTransform(t);
        return true;
    }

    public boolean postRotate(float degrees, float px, float py) {
        AffineTransform t = AffineTransform.getRotateInstance(Math.toRadians(degrees), px, py);
        t.concatenate(transform);
        transform.setTransform(t);
        return true;
    }

    public boolean preConcat(Matrix other) {
        if (other != null) transform.concatenate(other.transform);
        return true;
    }

    public boolean postConcat(Matrix other) {
        if (other != null) {
            AffineTransform t = new AffineTransform(other.transform);
            t.concatenate(transform);
            transform.setTransform(t);
        }
        return true;
    }

    public void getValues(float[] values) {
        if (values == null || values.length < 9) {
            throw new ArrayIndexOutOfBoundsException();
        }
        double[] m = new double[6];
        transform.getMatrix(m);
        values[0] = (float) m[0];
        values[1] = (float) m[2];
        values[2] = (float) m[4];
        values[3] = (float) m[1];
        values[4] = (float) m[3];
        values[5] = (float) m[5];
        values[6] = 0f;
        values[7] = 0f;
        values[8] = 1f;
    }

    public void setValues(float[] values) {
        if (values == null || values.length < 9) {
            throw new ArrayIndexOutOfBoundsException();
        }
        transform.setTransform(values[0], values[3], values[1], values[4], values[2], values[5]);
    }
}
