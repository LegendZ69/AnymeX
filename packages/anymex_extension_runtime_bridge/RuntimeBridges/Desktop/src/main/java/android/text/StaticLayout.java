package android.text;

import android.graphics.Canvas;
import android.graphics.Paint;
import java.util.ArrayList;
import java.util.List;

public class StaticLayout extends Layout {
    private final List<String> lines = new ArrayList<>();
    private final int lineHeight;
    private final int baselineOffset;

    public StaticLayout(
        CharSequence source,
        TextPaint paint,
        int width,
        Alignment align,
        float spacingmult,
        float spacingadd,
        boolean includepad
    ) {
        this(source, 0, source != null ? source.length() : 0, paint, width, align, spacingmult, spacingadd, includepad);
    }

    public StaticLayout(
        CharSequence source,
        int bufstart,
        int bufend,
        TextPaint paint,
        int outerwidth,
        Alignment align,
        float spacingmult,
        float spacingadd,
        boolean includepad
    ) {
        super(
            source != null ? source.subSequence(Math.max(0, bufstart), Math.min(source.length(), bufend)) : "",
            paint,
            outerwidth,
            align,
            spacingmult,
            spacingadd
        );
        Paint.FontMetrics fm = this.paint.getFontMetrics();
        float rawLineHeight = Math.max(1f, (fm.descent - fm.ascent) * (spacingmult > 0f ? spacingmult : 1f) + spacingadd);
        this.lineHeight = Math.max(1, (int) Math.ceil(rawLineHeight));
        this.baselineOffset = Math.max(1, (int) Math.ceil(-fm.ascent));
        layoutLines();
    }

    private void layoutLines() {
        String raw = text.toString();
        if (raw.isEmpty()) {
            lines.add("");
            return;
        }
        String[] paragraphs = raw.split("\n", -1);
        float maxW = width > 0 ? width : Float.MAX_VALUE;
        for (String para : paragraphs) {
            if (para.isEmpty()) {
                lines.add("");
                continue;
            }
            if (paint.measureText(para) <= maxW) {
                lines.add(para);
                continue;
            }
            StringBuilder cur = new StringBuilder();
            int i = 0;
            while (i < para.length()) {
                int cp = para.codePointAt(i);
                int charCount = Character.charCount(cp);
                String ch = para.substring(i, i + charCount);
                String candidate = cur.toString() + ch;
                if (cur.length() > 0 && paint.measureText(candidate) > maxW) {
                    lines.add(cur.toString());
                    cur.setLength(0);
                    if (!ch.equals(" ")) {
                        cur.append(ch);
                    }
                } else {
                    cur.append(ch);
                }
                i += charCount;
            }
            if (cur.length() > 0) {
                lines.add(cur.toString());
            }
        }
        if (lines.isEmpty()) {
            lines.add("");
        }
    }

    @Override
    public int getLineCount() {
        return lines.size();
    }

    @Override
    public int getHeight() {
        return Math.max(lineHeight, lines.size() * lineHeight);
    }

    @Override
    public int getLineTop(int line) {
        return Math.max(0, line) * lineHeight;
    }

    @Override
    public int getLineBottom(int line) {
        return (Math.max(0, line) + 1) * lineHeight;
    }

    @Override
    public int getLineBaseline(int line) {
        return getLineTop(line) + baselineOffset;
    }

    @Override
    public float getLineWidth(int line) {
        if (line < 0 || line >= lines.size()) return 0f;
        return paint.measureText(lines.get(line));
    }

    @Override
    public void draw(Canvas canvas) {
        if (canvas == null) return;
        for (int i = 0; i < lines.size(); i++) {
            String line = lines.get(i);
            if (line.isEmpty()) continue;
            float x = 0f;
            if (alignment == Alignment.ALIGN_CENTER && width > 0) {
                x = Math.max(0f, (width - paint.measureText(line)) / 2f);
            } else if (alignment == Alignment.ALIGN_OPPOSITE && width > 0) {
                x = Math.max(0f, width - paint.measureText(line));
            }
            float y = getLineBaseline(i);
            canvas.drawText(line, x, y, paint);
        }
    }

    public static final class Builder {
        private final CharSequence source;
        private final int start;
        private final int end;
        private final TextPaint paint;
        private final int width;
        private Alignment alignment = Alignment.ALIGN_NORMAL;
        private float spacingMult = 1.0f;
        private float spacingAdd = 0.0f;
        private boolean includePad = true;

        private Builder(CharSequence source, int start, int end, TextPaint paint, int width) {
            this.source = source;
            this.start = start;
            this.end = end;
            this.paint = paint;
            this.width = width;
        }

        public static Builder obtain(CharSequence source, int start, int end, TextPaint paint, int width) {
            return new Builder(source, start, end, paint, width);
        }

        public Builder setAlignment(Alignment alignment) {
            this.alignment = alignment != null ? alignment : Alignment.ALIGN_NORMAL;
            return this;
        }

        public Builder setLineSpacing(float spacingAdd, float spacingMult) {
            this.spacingAdd = spacingAdd;
            this.spacingMult = spacingMult;
            return this;
        }

        public Builder setIncludePad(boolean includePad) {
            this.includePad = includePad;
            return this;
        }

        public Builder setMaxLines(int maxLines) {
            return this;
        }

        public Builder setBreakStrategy(int breakStrategy) {
            return this;
        }

        public Builder setHyphenationFrequency(int hyphenationFrequency) {
            return this;
        }

        public StaticLayout build() {
            return new StaticLayout(source, start, end, paint, width, alignment, spacingMult, spacingAdd, includePad);
        }
    }
}
