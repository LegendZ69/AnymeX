package android.os;

import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.ScheduledFuture;
import java.util.concurrent.TimeUnit;

public class Handler {
    private static final ScheduledExecutorService SCHEDULER = Executors.newSingleThreadScheduledExecutor(r -> {
        Thread t = new Thread(r, "AndroidHandler-Scheduler");
        t.setDaemon(true);
        return t;
    });

    private final Looper looper;
    private final ConcurrentHashMap<Runnable, ScheduledFuture<?>> pending = new ConcurrentHashMap<>();

    public Handler() {
        this(Looper.myLooper());
    }

    public Handler(Looper looper) {
        this.looper = looper != null ? looper : Looper.getMainLooper();
    }

    public static Handler createAsync(Looper looper) {
        return new Handler(looper);
    }

    public Looper getLooper() {
        return looper;
    }

    public boolean post(Runnable r) {
        if (r != null) {
            Looper prev = Looper.swapThreadLooper(this.looper);
            try {
                r.run();
            } finally {
                Looper.swapThreadLooper(prev);
            }
        }
        return true;
    }

    public boolean postAtFrontOfQueue(Runnable r) {
        return post(r);
    }

    public boolean postDelayed(Runnable r, long delayMillis) {
        if (r == null) return false;
        long delay = Math.max(0L, delayMillis);
        ScheduledFuture<?> future = SCHEDULER.schedule(() -> {
            pending.remove(r);
            Looper prev = Looper.swapThreadLooper(this.looper);
            try {
                r.run();
            } catch (Throwable ignored) {
            } finally {
                Looper.swapThreadLooper(prev);
            }
        }, delay, TimeUnit.MILLISECONDS);
        ScheduledFuture<?> previous = pending.put(r, future);
        if (previous != null) {
            previous.cancel(false);
        }
        return true;
    }

    public void removeCallbacks(Runnable r) {
        if (r == null) return;
        ScheduledFuture<?> future = pending.remove(r);
        if (future != null) {
            future.cancel(false);
        }
    }

    public void removeCallbacksAndMessages(Object token) {
        for (ScheduledFuture<?> future : pending.values()) {
            future.cancel(false);
        }
        pending.clear();
    }
}
