package android.os;

public class Looper {
    private static final Looper MAIN_LOOPER = new Looper();
    private static final ThreadLocal<Looper> sThreadLocal = new ThreadLocal<>();

    public static Looper getMainLooper() {
        return MAIN_LOOPER;
    }

    public static Looper myLooper() {
        return sThreadLocal.get();
    }

    static Looper swapThreadLooper(Looper next) {
        Looper prev = sThreadLocal.get();
        if (next == null) {
            sThreadLocal.remove();
        } else {
            sThreadLocal.set(next);
        }
        return prev;
    }

    public static void prepare() {
        if (sThreadLocal.get() == null) {
            sThreadLocal.set(new Looper());
        }
    }

    public static void prepareMainLooper() {
        sThreadLocal.set(MAIN_LOOPER);
    }

    public static void loop() {
    }

    public void quit() {
    }

    public void quitSafely() {
    }

    public Thread getThread() {
        return Thread.currentThread();
    }

    public boolean isCurrentThread() {
        return sThreadLocal.get() == this;
    }
}
