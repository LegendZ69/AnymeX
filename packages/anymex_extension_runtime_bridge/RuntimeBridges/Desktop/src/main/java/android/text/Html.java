package android.text;

import org.jsoup.Jsoup;

public class Html {
    public static final int FROM_HTML_MODE_LEGACY = 0;
    public static final int FROM_HTML_MODE_COMPACT = 63;

    public static Spanned fromHtml(String source) {
        return fromHtml(source, FROM_HTML_MODE_LEGACY);
    }

    public static Spanned fromHtml(String source, int flags) {
        if (source == null) return new SpannableString("");
        String plain = Jsoup.parse(source).wholeText();
        return new SpannableString(plain);
    }
}
