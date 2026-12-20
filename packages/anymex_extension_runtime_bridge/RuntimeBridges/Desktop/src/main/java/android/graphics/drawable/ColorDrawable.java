package android.graphics.drawable;

public class ColorDrawable {
    private int color;

    public ColorDrawable() {
        this(0);
    }

    public ColorDrawable(int color) {
        this.color = color;
    }

    public int getColor() {
        return color;
    }

    public void setColor(int color) {
        this.color = color;
    }
}
