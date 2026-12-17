package android.text;

import java.lang.reflect.Array;
import java.util.ArrayList;
import java.util.List;

public class SpannableString implements CharSequence, Spannable {
    private static final class SpanEntry {
        final Object span;
        final int start;
        final int end;
        final int flags;

        SpanEntry(Object span, int start, int end, int flags) {
            this.span = span;
            this.start = start;
            this.end = end;
            this.flags = flags;
        }
    }

    private final String text;
    private final List<SpanEntry> spans = new ArrayList<>();

    public SpannableString(CharSequence source) {
        this.text = source != null ? source.toString() : "";
    }

    public static SpannableString valueOf(CharSequence source) {
        if (source instanceof SpannableString) {
            return (SpannableString) source;
        }
        return new SpannableString(source);
    }

    @Override
    public int length() {
        return text.length();
    }

    @Override
    public char charAt(int index) {
        return text.charAt(index);
    }

    @Override
    public CharSequence subSequence(int start, int end) {
        return new SpannableString(text.subSequence(start, end));
    }

    @Override
    public String toString() {
        return text;
    }

    @Override
    public void setSpan(Object what, int start, int end, int flags) {
        removeSpan(what);
        spans.add(new SpanEntry(what, start, end, flags));
    }

    @Override
    public void removeSpan(Object what) {
        spans.removeIf(e -> e.span == what);
    }

    @SuppressWarnings("unchecked")
    @Override
    public <T> T[] getSpans(int start, int end, Class<T> type) {
        List<T> out = new ArrayList<>();
        for (SpanEntry e : spans) {
            if (e.end >= start && e.start <= end && (type == null || type.isInstance(e.span))) {
                out.add((T) e.span);
            }
        }
        Class<?> component = type != null ? type : Object.class;
        return out.toArray((T[]) Array.newInstance(component, out.size()));
    }

    @Override
    public int getSpanStart(Object tag) {
        for (SpanEntry e : spans) {
            if (e.span == tag) return e.start;
        }
        return -1;
    }

    @Override
    public int getSpanEnd(Object tag) {
        for (SpanEntry e : spans) {
            if (e.span == tag) return e.end;
        }
        return -1;
    }

    @Override
    public int getSpanFlags(Object tag) {
        for (SpanEntry e : spans) {
            if (e.span == tag) return e.flags;
        }
        return 0;
    }

    @Override
    public int nextSpanTransition(int start, int limit, Class type) {
        int next = limit;
        for (SpanEntry e : spans) {
            if (type == null || type.isInstance(e.span)) {
                if (e.start > start && e.start < next) next = e.start;
                if (e.end > start && e.end < next) next = e.end;
            }
        }
        return next;
    }
}
