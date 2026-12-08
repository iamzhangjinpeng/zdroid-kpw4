package com.zdroid.home;

import java.io.BufferedReader;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.InputStreamReader;
import java.nio.charset.StandardCharsets;
import java.util.HashMap;
import java.util.Map;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.ThreadFactory;

/**
 * Lightweight host IPC bridge over /dev/kfb (bind-mounted from host /dev/shm/zdroid-kpw4/kfb).
 * Zero external dependencies; all blocking file/FIFO writes execute on a single background thread.
 */
public final class HostBridge {
    public static final String KFB_DIR = "/dev/kfb";
    public static final String CTL_DIR = KFB_DIR + "/ctl";
    public static final String HOME_DIR = KFB_DIR + "/home";
    public static final String CMD_FIFO = CTL_DIR + "/cmd";
    public static final String STATUS_FILE = CTL_DIR + "/status";
    public static final String SETTINGS_FILE = KFB_DIR + "/settings";
    public static final String CLEAN_RESULT_FILE = CTL_DIR + "/mini-clean.result";
    public static final String UNINSTALL_RESULT_FILE = CTL_DIR + "/uninstall.result";
    public static final String ACT_PANEL_FILE = HOME_DIR + "/act.panel";

    private static final ExecutorService IO = Executors.newSingleThreadExecutor(new ThreadFactory() {
        @Override
        public Thread newThread(Runnable r) {
            Thread t = new Thread(r, "zdroid-host-io");
            t.setDaemon(true);
            return t;
        }
    });

    public static final class Status {
        public int battery = -1;
        public boolean charging = false;
        public int light = 0;
        public int lightMax = 24;
        public boolean wifi = false;
        public boolean invert = false;
        public boolean fastMode = false;
        public int memAvailMb = -1;
        public int diskFreeMb = -1;
        public boolean valid = false;
    }

    public interface StatusCallback {
        void onStatus(Status status);
    }

    public interface CleanCallback {
        void onCleanResult(boolean ok, int freedMb);
    }

    public interface UninstallCallback {
        void onUninstallResult(boolean ok, String pkg);
    }

    private HostBridge() {}

    public static void sendCmd(final String cmd) {
        sendCmd(cmd, null);
    }

    public static void sendCmd(final String cmd, final Runnable afterSend) {
        IO.execute(new Runnable() {
            @Override
            public void run() {
                writeFifo(cmd);
                if (afterSend != null) {
                    afterSend.run();
                }
            }
        });
    }

    public static void requestStatusAndRead(final long delayMs, final StatusCallback cb) {
        IO.execute(new Runnable() {
            @Override
            public void run() {
                writeFifo("status");
                if (delayMs > 0) {
                    sleepQuiet(delayMs);
                }
                final Status st = readStatusSync();
                if (cb != null) {
                    cb.onStatus(st);
                }
            }
        });
    }

    public static void readStatusAsync(final StatusCallback cb) {
        IO.execute(new Runnable() {
            @Override
            public void run() {
                final Status st = readStatusSync();
                if (cb != null) {
                    cb.onStatus(st);
                }
            }
        });
    }

    public static void cleanCacheAsync(final CleanCallback cb) {
        IO.execute(new Runnable() {
            @Override
            public void run() {
                String prev = readFirstLine(CLEAN_RESULT_FILE);
                long prevMod = new File(CLEAN_RESULT_FILE).lastModified();
                writeFifo("mini-clean-cache");

                long deadline = System.currentTimeMillis() + 8000L;
                while (System.currentTimeMillis() < deadline) {
                    sleepQuiet(250L);
                    File f = new File(CLEAN_RESULT_FILE);
                    if (!f.exists()) continue;
                    String line = readFirstLine(CLEAN_RESULT_FILE);
                    long mod = f.lastModified();
                    if (line != null && line.startsWith("OK|")) {
                        if (!line.equals(prev) || mod != prevMod) {
                            String[] parts = line.split("\\|");
                            int mb = (parts.length >= 2) ? parseInt(parts[1], 0) : 0;
                            if (cb != null) cb.onCleanResult(true, mb);
                            return;
                        }
                    }
                }
                if (cb != null) cb.onCleanResult(false, 0);
            }
        });
    }

    public static void uninstallAppAsync(final String pkg, final UninstallCallback cb) {
        if (pkg == null || pkg.isEmpty() || !pkg.matches("[A-Za-z0-9_.]+")) {
            if (cb != null) cb.onUninstallResult(false, pkg);
            return;
        }
        // Snapshot prior result and enqueue command on IO, then poll on a dedicated daemon thread
        // so long pm uninstall operations never block other panel/home HostBridge commands.
        IO.execute(new Runnable() {
            @Override
            public void run() {
                final String prev = readFirstLine(UNINSTALL_RESULT_FILE);
                final long prevMod = new File(UNINSTALL_RESULT_FILE).lastModified();
                writeFifo("uninstall " + pkg);

                Thread waiter = new Thread(new Runnable() {
                    @Override
                    public void run() {
                        String okPrefix = "OK|" + pkg + "|";
                        String errPrefix = "ERR|" + pkg + "|";
                        long deadline = System.currentTimeMillis() + 20000L;
                        while (System.currentTimeMillis() < deadline) {
                            sleepQuiet(250L);
                            File f = new File(UNINSTALL_RESULT_FILE);
                            if (!f.exists()) continue;
                            String line = readFirstLine(UNINSTALL_RESULT_FILE);
                            long mod = f.lastModified();
                            if (line == null) continue;
                            if (!line.equals(prev) || mod != prevMod) {
                                if (line.startsWith(okPrefix)) {
                                    if (cb != null) cb.onUninstallResult(true, pkg);
                                    return;
                                }
                                if (line.startsWith(errPrefix)) {
                                    if (cb != null) cb.onUninstallResult(false, pkg);
                                    return;
                                }
                            }
                        }
                        if (cb != null) cb.onUninstallResult(false, pkg);
                    }
                }, "zdroid-uninstall-wait");
                waiter.setDaemon(true);
                waiter.start();
            }
        });
    }

    public static Status readStatusSync() {
        Status st = new Status();
        Map<String, String> m = readKeyValues(STATUS_FILE);
        Map<String, String> s = readKeyValues(SETTINGS_FILE);

        if (!m.isEmpty()) {
            st.valid = true;
            st.battery = parseInt(m.get("battery"), -1);
            st.charging = "1".equals(m.get("charging"));
            st.light = parseInt(m.get("light"), 0);
            st.lightMax = Math.max(1, parseInt(m.get("lightmax"), 24));
            st.wifi = "1".equals(m.get("wifi"));
            st.invert = "1".equals(m.get("invert"));
            st.memAvailMb = parseInt(m.get("memavail_mb"), parseInt(m.get("memfree_mb"), -1));
            st.diskFreeMb = parseInt(m.get("diskfree_mb"), -1);
        }
        if (!s.isEmpty()) {
            int smooth = parseInt(s.get("KFB_SMOOTH"), 0);
            int mode = parseInt(s.get("KFB_MODE"), 0);
            st.fastMode = (mode == 2 || smooth == 4 || smooth == 1);
            if (!m.containsKey("invert") && s.containsKey("KFB_INVERT")) {
                st.invert = "1".equals(s.get("KFB_INVERT"));
            }
        }
        return st;
    }

    private static void writeFifo(String cmd) {
        if (cmd == null || cmd.isEmpty()) return;
        File fifo = new File(CMD_FIFO);
        if (!fifo.exists()) return;
        FileOutputStream fos = null;
        try {
            fos = new FileOutputStream(fifo);
            fos.write((cmd + "\n").getBytes(StandardCharsets.UTF_8));
            fos.flush();
        } catch (Throwable ignored) {
        } finally {
            if (fos != null) {
                try { fos.close(); } catch (Throwable ignored) {}
            }
        }
    }

    private static Map<String, String> readKeyValues(String path) {
        Map<String, String> map = new HashMap<String, String>();
        File f = new File(path);
        if (!f.canRead()) return map;
        BufferedReader br = null;
        try {
            br = new BufferedReader(new InputStreamReader(new FileInputStream(f), StandardCharsets.UTF_8));
            String line;
            while ((line = br.readLine()) != null) {
                int eq = line.indexOf('=');
                if (eq > 0) {
                    map.put(line.substring(0, eq).trim(), line.substring(eq + 1).trim());
                }
            }
        } catch (Throwable ignored) {
        } finally {
            if (br != null) {
                try { br.close(); } catch (Throwable ignored) {}
            }
        }
        return map;
    }

    private static String readFirstLine(String path) {
        File f = new File(path);
        if (!f.canRead()) return null;
        BufferedReader br = null;
        try {
            br = new BufferedReader(new InputStreamReader(new FileInputStream(f), StandardCharsets.UTF_8));
            return br.readLine();
        } catch (Throwable ignored) {
            return null;
        } finally {
            if (br != null) {
                try { br.close(); } catch (Throwable ignored) {}
            }
        }
    }

    private static int parseInt(String s, int def) {
        if (s == null || s.isEmpty()) return def;
        try {
            return Integer.parseInt(s.trim());
        } catch (Throwable ignored) {
            return def;
        }
    }

    private static void sleepQuiet(long ms) {
        try {
            Thread.sleep(ms);
        } catch (InterruptedException ignored) {
        }
    }
}
