package com.zdroid.home;

import android.app.Service;
import android.content.Intent;
import android.os.FileObserver;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;
import android.os.SystemClock;

import java.io.File;

/**
 * Zero-polling kernel inotify watcher on /dev/kfb/home.
 * Consumes act.panel immediately (<50ms) and opens PanelActivity without spawning an `am` process.
 * Recovers automatically if /dev/kfb/home is recreated or initially unreadable before host chown.
 */
public class PanelTriggerService extends Service {
    public static volatile boolean sRunning = false;
    private static final int IN_IGNORED = 0x00008000;
    private static final int MAX_RETRY = 10;

    private FileObserver mObserver;
    private Handler mHandler;
    private long mLastLaunchMs = -1000L;
    private int mRetryCount = 0;

    private final Runnable mRetryWatch = new Runnable() {
        @Override
        public void run() {
            if (sRunning && mObserver == null) {
                startWatching();
            }
        }
    };

    @Override
    public void onCreate() {
        super.onCreate();
        sRunning = true;
        mHandler = new Handler(Looper.getMainLooper());
        startWatching();
    }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        sRunning = true;
        mRetryCount = 0;
        if (mObserver == null) {
            startWatching();
        }
        checkPendingTrigger();
        return START_STICKY;
    }

    @Override
    public IBinder onBind(Intent intent) {
        return null;
    }

    @Override
    public void onDestroy() {
        sRunning = false;
        if (mHandler != null) {
            mHandler.removeCallbacksAndMessages(null);
        }
        stopObserver();
        super.onDestroy();
    }

    private void stopObserver() {
        if (mObserver != null) {
            try { mObserver.stopWatching(); } catch (Throwable ignored) {}
            mObserver = null;
        }
    }

    private void scheduleRetry() {
        if (!sRunning || mHandler == null) return;
        long delayMs = (mRetryCount < MAX_RETRY) ? 1500L : 30000L;
        if (mRetryCount < MAX_RETRY) {
            mRetryCount++;
        }
        mHandler.removeCallbacks(mRetryWatch);
        mHandler.postDelayed(mRetryWatch, delayMs);
    }

    private void startWatching() {
        stopObserver();
        File dir = new File(HostBridge.HOME_DIR);
        if (!dir.isDirectory() || !dir.canRead()) {
            scheduleRetry();
            return;
        }
        int mask = FileObserver.CREATE
                | FileObserver.MOVED_TO
                | FileObserver.CLOSE_WRITE
                | FileObserver.DELETE_SELF
                | FileObserver.MOVE_SELF;
        final FileObserver obs = new FileObserver(dir.getAbsolutePath(), mask) {
            @Override
            public void onEvent(int event, String path) {
                if ((event & (FileObserver.DELETE_SELF | FileObserver.MOVE_SELF | IN_IGNORED)) != 0) {
                    final FileObserver self = this;
                    mHandler.post(new Runnable() {
                        @Override
                        public void run() {
                            if (mObserver != self) return;
                            stopObserver();
                            mRetryCount = 0;
                            scheduleRetry();
                        }
                    });
                    return;
                }
                if ("act.panel".equals(path)) {
                    mHandler.post(new Runnable() {
                        @Override
                        public void run() {
                            checkPendingTrigger();
                        }
                    });
                }
            }
        };
        mObserver = obs;
        try {
            mObserver.startWatching();
            mRetryCount = 0;
            mHandler.post(new Runnable() {
                @Override
                public void run() {
                    checkPendingTrigger();
                }
            });
        } catch (Throwable ignored) {
            mObserver = null;
            scheduleRetry();
        }
    }

    private void checkPendingTrigger() {
        if (!sRunning) return;
        File trig = new File(HostBridge.ACT_PANEL_FILE);
        if (!trig.exists()) return;
        if (!trig.delete()) {
            return;
        }
        long now = SystemClock.elapsedRealtime();
        if (now - mLastLaunchMs < 350L) return;
        mLastLaunchMs = now;

        Intent i = new Intent(this, PanelActivity.class);
        i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK
                | Intent.FLAG_ACTIVITY_SINGLE_TOP
                | Intent.FLAG_ACTIVITY_NO_ANIMATION);
        try {
            startActivity(i);
        } catch (Throwable ignored) {
        }
    }
}
