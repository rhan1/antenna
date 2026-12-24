package android.text;

/** The two questions the library's track selector asks, answered as on a device. */
public class TextUtils {
    public static boolean isEmpty(CharSequence text) { return text == null || text.length() == 0; }
    public static boolean equals(CharSequence a, CharSequence b) { return a == null ? b == null : b != null && a.toString().contentEquals(b); }
}
