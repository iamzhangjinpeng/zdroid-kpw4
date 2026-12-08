package com.zdroid.home;

import android.app.Service;
import android.content.Intent;
import android.os.FileObserver;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;

import java.io.File;

/**
 * Zero-polling kernel inotify watcher on /dev/kfb/home.
 * Consumes act.panel immediately (<50ms) and opens PanelActivity without spawning an `am` process.
 */
public class PanelTriggerService extends Service {
    public static volatile boolean sRunning = false;

    private FileObserver mObserver;
    private Handler mHandler;
    private long mLastLaunchMs = 0L;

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
        if (mObserver != null) {
            try { mObserver.stopWatching(); } catch (Throwable ignored) {}
            mObserver = null;
        }
        super.onDestroy();
    }

    private void startWatching() {
        File dir = new File(HostBridge.HOME_DIR);
        if (!dir.isDirectory() || !dir.canRead()) return;
        int mask = FileObserver.CREATE | FileObserver.MOVED_TO | FileObserver.CLOSE_WRITE;
        mObserver = new FileObserver(dir.getAbsolutePath(), mask) {
            @Override
            public void onEvent(int event, String path) {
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
        try {
            mObserver.startWatching();
        } catch (Throwable ignored) {
            mObserver = null;
        }
    }

    private void checkPendingTrigger() {
        File trig = new File(HostBridge.ACT_PANEL_FILE);
        if (!trig.exists()) return;
        if (!trig.delete()) {
            return;
        }
        long now = System.currentTimeMillis();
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
