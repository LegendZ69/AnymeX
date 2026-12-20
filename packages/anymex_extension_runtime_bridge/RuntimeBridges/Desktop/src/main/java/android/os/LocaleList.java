package android.os;

import java.util.Locale;

public final class LocaleList {
    private final Locale[] locales;

    public LocaleList(Locale... list) {
        this.locales = list != null && list.length > 0 ? list.clone() : new Locale[] { Locale.getDefault() };
    }

    public static LocaleList getDefault() {
        return new LocaleList(Locale.getDefault());
    }

    public static LocaleList getAdjustedDefault() {
        return getDefault();
    }

    public static LocaleList getEmptyLocaleList() {
        return new LocaleList(new Locale[0]);
    }

    public Locale get(int index) {
        return (index >= 0 && index < locales.length) ? locales[index] : null;
    }

    public boolean isEmpty() {
        return locales.length == 0;
    }

    public int size() {
        return locales.length;
    }

    public String toLanguageTags() {
        StringBuilder sb = new StringBuilder();
        for (int i = 0; i < locales.length; i++) {
            if (i > 0) sb.append(',');
            sb.append(locales[i].toLanguageTag());
        }
        return sb.toString();
    }
}
