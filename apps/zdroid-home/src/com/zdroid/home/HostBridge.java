package com.zdroid.home;

import android.system.Os;
import android.system.OsConstants;

import java.io.BufferedReader;
import java.io.File;
import java.io.FileDescriptor;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.InputStreamReader;
import java.nio.charset.StandardCharsets;
import java.util.HashMap;
import java.util.Map;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.ThreadFactory;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicLong;

/**
 * Lightweight host IPC bridge over /dev/kfb (bind-mounted from host /dev/shm/zdroid-kpw4/kfb).
 * Zero external dependencies; FIFO writes use O_NONBLOCK to prevent permanent kernel deadlocks.
 */
public final class HostBridge {
    public static final String KFB_DIR = "/dev/kfb";
    public static final String CTL_DIR = KFB_DIR + "/ctl";
    public static final String HOME_DIR = KFB_DIR + "/home";
    public static final String CMD_FIFO = CTL_DIR + "/cmd";
    public static final String STATUS_FILE = CTL_DIR + "/status";
    public static final String SETTINGS_FILE = KFB_DIR + "/settings";
    public static final String FG_FILE = KFB_DIR + "/fg";
    public static final String CLEAN_RESULT_FILE = CTL_DIR + "/mini-clean.result";
    public static final String UNINSTALL_RESULT_FILE = CTL_DIR + "/uninstall.result";
    public static final String MEM_HINT_FILE = CTL_DIR + "/mem_hint";
    public static final String WEREAD_CLOSE_RESULT_FILE = CTL_DIR + "/weread_close.result";
    public static final String ACT_PANEL_FILE = HOME_DIR + "/act.panel";

    private static final AtomicLong REQ_SEQ = new AtomicLong((System.nanoTime() & 0x7FFFFFFFL) + 1L);

    private static final ExecutorService IO = Executors.newSingleThreadExecutor(new ThreadFactory() {
        @Override
        public Thread newThread(Runnable r) {
            Thread t = new Thread(r, "zdroid-host-io");
            t.setDaemon(true);
            return t;
        }
    });

    private static final ScheduledExecutorService SCHED = Executors.newSingleThreadScheduledExecutor(new ThreadFactory() {
        @Override
        public Thread newThread(Runnable r) {
            Thread t = new Thread(r, "zdroid-host-sched");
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
        public String wifiSsid = "";
        public boolean invert = false;
        public boolean hdMode = false;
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

    public interface SendCallback {
        void onSent(boolean ok);
    }

    public static final class MemHint {
        public boolean valid = false;
        public boolean suggest = false;
        public int pssMb = 0;
        public int memAvailMb = 0;
        public int pssThresholdMb = 180;
        public int memThresholdMb = 80;
        public int cooldownSec = 1800;
    }

    public interface MemHintCallback {
        void onHint(MemHint hint);
    }

    public interface CloseWeReadCallback {
        void onResult(boolean ok);
    }

    private HostBridge() {}

    /** 关：已关闭。开但未连接：已开启。已连接：网络名，超过 10 个字截断。 */
    public static String wifiLabel(boolean on, String ssid) {
        if (!on) return "已关闭";
        if (ssid == null) return "已开启";
        String name = ssid.trim();
        if (name.length() == 0) return "已开启";
        final int max = 10;
        if (name.length() <= max) return name;
        return name.substring(0, max) + "…";
    }

    public static void sendCmd(final String cmd) {
        sendCmd(cmd, null);
    }

    public static void writeForegroundPkg(final String pkg) {
        if (pkg == null || pkg.isEmpty()) return;
        IO.execute(new Runnable() {
            @Override
            public void run() {
                FileOutputStream fos = null;
                try {
                    fos = new FileOutputStream(FG_FILE, false);
                    fos.write((pkg + "\n").getBytes(StandardCharsets.UTF_8));
                    fos.flush();
                } catch (Throwable ignored) {
                } finally {
                    if (fos != null) {
                        try { fos.close(); } catch (Throwable ignored) {}
                    }
                }
            }
        });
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

    public static void sendCmdWithRetry(final String cmd, final SendCallback cb) {
        IO.execute(new Runnable() {
            @Override
            public void run() {
                if (writeFifo(cmd)) {
                    if (cb != null) cb.onSent(true);
                    return;
                }
                SCHED.schedule(new Runnable() {
                    @Override
                    public void run() {
                        IO.execute(new Runnable() {
                            @Override
                            public void run() {
                                boolean ok = writeFifo(cmd);
                                if (cb != null) cb.onSent(ok);
                            }
                        });
                    }
                }, 200L, TimeUnit.MILLISECONDS);
            }
        });
    }

    public static void sendCmdDelayed(final String cmd, final long delayMs) {
        SCHED.schedule(new Runnable() {
            @Override
            public void run() {
                sendCmd(cmd);
            }
        }, Math.max(0L, delayMs), TimeUnit.MILLISECONDS);
    }

    public static void requestStatusAndRead(final long delayMs, final StatusCallback cb) {
        IO.execute(new Runnable() {
            @Override
            public void run() {
                final String before = readFileText(STATUS_FILE);
                writeFifo("status");
                final long startNs = System.nanoTime();
                SCHED.schedule(new Runnable() {
                    @Override
                    public void run() {
                        long elapsedMs = (System.nanoTime() - startNs) / 1000000L;
                        String current = readFileText(STATUS_FILE);
                        boolean updated = current != null && !current.equals(before);
                        if (!updated && elapsedMs < 1600L) {
                            SCHED.schedule(this, 80L, TimeUnit.MILLISECONDS);
                            return;
                        }
                        final Status st = readStatusSync();
                        if (cb != null) cb.onStatus(st);
                    }
                }, Math.max(0L, delayMs), TimeUnit.MILLISECONDS);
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

    public static void checkMemoryHintAsync(final MemHintCallback cb) {
        final String tok = "m" + REQ_SEQ.incrementAndGet();
        IO.execute(new Runnable() {
            @Override
            public void run() {
                if (!writeFifo("home_check " + tok)) {
                    if (cb != null) cb.onHint(null);
                    return;
                }
                final long startNs = System.nanoTime();
                SCHED.schedule(new Runnable() {
                    @Override
                    public void run() {
                        Map<String, String> m = readKeyValues(MEM_HINT_FILE);
                        if (tok.equals(m.get("seq"))) {
                            MemHint h = new MemHint();
                            h.valid = true;
                            h.suggest = "1".equals(m.get("suggest"));
                            h.pssMb = parseInt(m.get("pss"), 0);
                            h.memAvailMb = parseInt(m.get("memavail"), 0);
                            h.pssThresholdMb = parseInt(m.get("pss_thr"), 180);
                            h.memThresholdMb = parseInt(m.get("mem_thr"), 80);
                            h.cooldownSec = Math.max(0, parseInt(m.get("cooldown_s"), 1800));
                            if (cb != null) cb.onHint(h);
                            return;
                        }
                        if ((System.nanoTime() - startNs) / 1000000L < 4000L) {
                            SCHED.schedule(this, 80L, TimeUnit.MILLISECONDS);
                            return;
                        }
                        if (cb != null) cb.onHint(null);
                    }
                }, 60L, TimeUnit.MILLISECONDS);
            }
        });
    }

    public static void closeWeReadAsync(final CloseWeReadCallback cb) {
        final String tok = "w" + REQ_SEQ.incrementAndGet();
        IO.execute(new Runnable() {
            @Override
            public void run() {
                if (!writeFifo("weread_close " + tok)) {
                    if (cb != null) cb.onResult(false);
                    return;
                }
                final long startNs = System.nanoTime();
                SCHED.schedule(new Runnable() {
                    @Override
                    public void run() {
                        String line = readFirstLine(WEREAD_CLOSE_RESULT_FILE);
                        if (("OK|" + tok).equals(line)) {
                            if (cb != null) cb.onResult(true);
                            return;
                        }
                        if (("ERR|" + tok).equals(line)) {
                            if (cb != null) cb.onResult(false);
                            return;
                        }
                        // 宿主最坏耗时：adb_sh_t 15s + 退出等待 15×1s fallback = 30s，这里留 5s 余量
                        if ((System.nanoTime() - startNs) / 1000000L < 35000L) {
                            SCHED.schedule(this, 150L, TimeUnit.MILLISECONDS);
                            return;
                        }
                        if (cb != null) cb.onResult(false);
                    }
                }, 120L, TimeUnit.MILLISECONDS);
            }
        });
    }

    public static void cleanCacheAsync(final CleanCallback cb) {
        final String tok = "c" + REQ_SEQ.incrementAndGet();
        IO.execute(new Runnable() {
            @Override
            public void run() {
                if (!writeFifo("mini-clean-cache " + tok)) {
                    if (cb != null) cb.onCleanResult(false, 0);
                    return;
                }
                Thread waiter = new Thread(new Runnable() {
                    @Override
                    public void run() {
                        String suffix = "|" + tok;
                        long deadlineNs = System.nanoTime() + TimeUnit.SECONDS.toNanos(10L);
                        while (System.nanoTime() < deadlineNs) {
                            sleepQuiet(250L);
                            String line = readFirstLine(CLEAN_RESULT_FILE);
                            if (line != null && line.startsWith("OK|") && line.endsWith(suffix)) {
                                String[] parts = line.split("\\|");
                                int mb = (parts.length >= 2) ? parseInt(parts[1], 0) : 0;
                                if (cb != null) cb.onCleanResult(true, mb);
                                return;
                            }
                        }
                        if (cb != null) cb.onCleanResult(false, 0);
                    }
                }, "zdroid-clean-wait");
                waiter.setDaemon(true);
                waiter.start();
            }
        });
    }

    public static void uninstallAppAsync(final String pkg, final UninstallCallback cb) {
        if (pkg == null || pkg.isEmpty() || !pkg.matches("[A-Za-z0-9_.]+")) {
            if (cb != null) cb.onUninstallResult(false, pkg);
            return;
        }
        final String tok = "u" + REQ_SEQ.incrementAndGet();
        IO.execute(new Runnable() {
            @Override
            public void run() {
                if (!writeFifo("uninstall " + pkg + " " + tok)) {
                    if (cb != null) cb.onUninstallResult(false, pkg);
                    return;
                }
                Thread waiter = new Thread(new Runnable() {
                    @Override
                    public void run() {
                        String okLine = "OK|" + pkg + "|" + tok;
                        String errLine = "ERR|" + pkg + "|" + tok;
                        long deadlineNs = System.nanoTime() + TimeUnit.SECONDS.toNanos(65L);
                        while (System.nanoTime() < deadlineNs) {
                            sleepQuiet(250L);
                            String line = readFirstLine(UNINSTALL_RESULT_FILE);
                            if (line == null) continue;
                            if (okLine.equals(line)) {
                                if (cb != null) cb.onUninstallResult(true, pkg);
                                return;
                            }
                            if (errLine.equals(line)) {
                                if (cb != null) cb.onUninstallResult(false, pkg);
                                return;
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
            st.wifiSsid = m.get("wifissid");
            if (st.wifiSsid == null) st.wifiSsid = "";
            st.invert = "1".equals(m.get("invert"));
            st.memAvailMb = parseInt(m.get("memavail_mb"), parseInt(m.get("memfree_mb"), -1));
            st.diskFreeMb = parseInt(m.get("diskfree_mb"), -1);
        }
        if (!s.isEmpty()) {
            int smooth = parseInt(s.get("KFB_SMOOTH"), 0);
            int mode = parseInt(s.get("KFB_MODE"), 0);
            st.hdMode = (mode == 1 || smooth == 3);
            if (!m.containsKey("invert") && s.containsKey("KFB_INVERT")) {
                st.invert = "1".equals(s.get("KFB_INVERT"));
            }
        }
        return st;
    }

    private static boolean writeFifo(String cmd) {
        if (cmd == null || cmd.isEmpty()) return false;
        FileDescriptor fd = null;
        try {
            fd = Os.open(CMD_FIFO, OsConstants.O_WRONLY | OsConstants.O_NONBLOCK, 0);
            if (!OsConstants.S_ISFIFO(Os.fstat(fd).st_mode)) {
                return false;
            }
            byte[] data = (cmd + "\n").getBytes(StandardCharsets.UTF_8);
            int off = 0;
            while (off < data.length) {
                int n = Os.write(fd, data, off, data.length - off);
                if (n <= 0) return false;
                off += n;
            }
            return true;
        } catch (Throwable ignored) {
            return false;
        } finally {
            if (fd != null) {
                try { Os.close(fd); } catch (Throwable ignored) {}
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

    private static String readFileText(String path) {
        File f = new File(path);
        if (!f.canRead()) return null;
        BufferedReader br = null;
        try {
            br = new BufferedReader(new InputStreamReader(new FileInputStream(f), StandardCharsets.UTF_8));
            StringBuilder sb = new StringBuilder();
            String line;
            while ((line = br.readLine()) != null) {
                sb.append(line).append('\n');
            }
            return sb.toString();
        } catch (Throwable ignored) {
            return null;
        } finally {
            if (br != null) {
                try { br.close(); } catch (Throwable ignored) {}
            }
        }
    }

    private static String readFirstLine(String path) {
        File f = new File(path);
        if (!f.canRead()) return null;
        BufferedReader br = null;
        try {
            br = new BufferedReader(new InputStreamReader(new FileInputStream(f), StandardCharsets.UTF_8));
            String line = br.readLine();
            return (line != null) ? line.trim() : null;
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
            return Integer.parseInt(s);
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
