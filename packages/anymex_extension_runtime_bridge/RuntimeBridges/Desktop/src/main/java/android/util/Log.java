package android.util;

public class Log {
    public static final int VERBOSE = 2;
    public static final int DEBUG = 3;
    public static final int INFO = 4;
    public static final int WARN = 5;
    public static final int ERROR = 6;
    public static final int ASSERT = 7;

    public static int println(int priority, String tag, String msg) {
        if (priority >= WARN) {
            System.err.println("LOG(" + priority + "): " + tag + ": " + msg);
        } else {
            System.out.println("LOG(" + priority + "): " + tag + ": " + msg);
        }
        return 0;
    }

    public static int d(String tag, String msg) {
        System.out.println("DEBUG: " + tag + ": " + msg);
        return 0;
    }

    public static int d(String tag, String msg, Throwable tr) {
        System.out.println("DEBUG: " + tag + ": " + msg);
        if (tr != null) tr.printStackTrace();
        return 0;
    }

    public static int e(String tag, String msg) {
        System.err.println("ERROR: " + tag + ": " + msg);
        return 0;
    }

    public static int e(String tag, String msg, Throwable tr) {
        System.err.println("ERROR: " + tag + ": " + msg);
        if (tr != null) tr.printStackTrace();
        return 0;
    }

    public static int i(String tag, String msg) {
        System.out.println("INFO: " + tag + ": " + msg);
        return 0;
    }

    public static int i(String tag, String msg, Throwable tr) {
        System.out.println("INFO: " + tag + ": " + msg);
        if (tr != null) tr.printStackTrace();
        return 0;
    }

    public static int v(String tag, String msg) {
        System.out.println("VERBOSE: " + tag + ": " + msg);
        return 0;
    }

    public static int v(String tag, String msg, Throwable tr) {
        System.out.println("VERBOSE: " + tag + ": " + msg);
        if (tr != null) tr.printStackTrace();
        return 0;
    }

    public static int w(String tag, String msg) {
        System.err.println("WARN: " + tag + ": " + msg);
        return 0;
    }

    public static int w(String tag, String msg, Throwable tr) {
        System.err.println("WARN: " + tag + ": " + msg);
        if (tr != null) tr.printStackTrace();
        return 0;
    }

    public static int w(String tag, Throwable tr) {
        System.err.println("WARN: " + tag);
        if (tr != null) tr.printStackTrace();
        return 0;
    }
}
