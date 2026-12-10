#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# ZDroid KPW4 — 本机性能与健康一键诊断工具（在 KPW4 上运行）
# 用法：
#   sh diag-kpw4.sh          在终端打印精简全景概览
#   sh diag-kpw4.sh --dump   导出完整诊断报告到 /mnt/base-us/zdroid-kpw4/logs/diag-<时间>.txt（USB 可直看）
ZD=${ZD:-/mnt/base-us/zdroid-kpw4}
SYS=/mnt/base-us/system/zdroid-kpw4
W=/dev/shm/zdroid-kpw4
PKG=com.tencent.weread.eink
if [ -f "$ZD/runtime/lib/core.sh" ]; then
    . "$ZD/runtime/lib/core.sh"
    zd_load_conf 2>/dev/null || true
    PKG=${WEREAD_PKG:-com.tencent.weread.eink}
fi

DUMP=0
[ "${1:-}" = "--dump" ] && DUMP=1

dump_file() { # title path lines
    echo "--- $1 ($2) ---"
    if [ -r "$2" ]; then
        tail -n "${3:-60}" "$2" 2>/dev/null || true
    else
        echo "  (not present)"
    fi
    echo
}

run_overview() {
    echo "================ ZDroid KPW4 Diagnostics ================"
    echo "Date:   $(date '+%F %T')"
    echo "Kernel: $(uname -r) | $(uname -v)"
    echo "Uptime: $(cat /proc/uptime 2>/dev/null)"
    echo

    echo "--- 1. Container & Daemons ---"
    for _n in pid epd.pid input.pid cmd.pid sleep.pid watchdog.pid dedup.pid vdmemd.pid shutw.pid vdkaf.pid minipanel.pid; do
        _p=$(cat "$W/$_n" 2>/dev/null || true)
        if [ -n "$_p" ] && kill -0 "$_p" 2>/dev/null; then
            printf "  %-14s ALIVE (pid=%s)\n" "$_n" "$_p"
        else
            printf "  %-14s -\n" "$_n"
        fi
    done
    echo "  frozen=$([ -f "$W/frozen" ] && echo 1 || echo 0)  saver_frozen=$([ -f "$W/saver_frozen" ] && echo 1 || echo 0)  booted=$([ -f "$W/booted" ] && echo 1 || echo 0)"
    _zh=$(pidof com.zdroid.home 2>/dev/null | awk '{print $1}')
    echo "  zdroid-home:   ${_zh:--}"
    echo

    echo "--- 2. Memory & Swap ---"
    free -m 2>/dev/null || grep -E 'MemTotal|MemFree|MemAvailable|Buffers|Cached|SwapTotal|SwapFree' /proc/meminfo
    echo
    cat /proc/swaps 2>/dev/null || true
    echo "  swappiness=$(cat /proc/sys/vm/swappiness 2>/dev/null)  ksm=$(cat /sys/kernel/mm/ksm/run 2>/dev/null || echo n/a)"
    echo

    echo "--- 3. CPU & Battery & Wi-Fi ---"
    _gov=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null || echo ?)
    _cur=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq 2>/dev/null || echo ?)
    _min=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_min_freq 2>/dev/null || echo ?)
    echo "  cpu0: gov=$_gov cur=${_cur}kHz min=${_min}kHz"
    _bat=$(lipc-get-prop com.lab126.powerd battLevel 2>/dev/null || echo ?)
    _chg=$(lipc-get-prop com.lab126.powerd isCharging 2>/dev/null || echo ?)
    _pst=$(lipc-get-prop com.lab126.powerd state 2>/dev/null || echo ?)
    echo "  powerd: battery=${_bat}% charging=${_chg} state=${_pst}"
    if command -v iw >/dev/null 2>&1; then
        echo "  wlan0: $(iw dev wlan0 get power_save 2>/dev/null || echo n/a)"
    fi
    echo

    echo "--- 4. WeRead AOT & Storage ---"
    if [ -f "$ZD/runtime/zdroid-aot.sh" ]; then
        ZD="$ZD" sh "$ZD/runtime/zdroid-aot.sh" status 2>/dev/null | sed 's/^/  /'
    fi
    df -h /mnt/base-us "$SYS" 2>/dev/null | sed 's/^/  /'
    _vd_want=$(command -v vdloop_want >/dev/null 2>&1 && vdloop_want || echo "${LOOP_KMOD:-0}")
    _vd_st=$(cat "$ZD/state/loop-kmod" 2>/dev/null || echo "-")
    _vd_pd=$(cat "$ZD/state/loop-kmod.pending" 2>/dev/null || echo "0")
    _vd_ld=$(grep -q '^vdloop ' /proc/modules 2>/dev/null && echo "yes" || echo "no")
    _vd_ko=$(command -v vdloop_ko >/dev/null 2>&1 && vdloop_ko 2>/dev/null || echo "none")
    echo "  vdloop: want=$_vd_want state=$_vd_st pending=$_vd_pd loaded=$_vd_ld ko=${_vd_ko#$ZD/}"
    for _ld in /sys/block/loopd[0-9]*; do
        [ -d "$_ld" ] || continue
        echo "  ${_ld##*/}: mode=$(cat "$_ld/loop/vd_mode" 2>/dev/null || echo ?) dio=$(cat "$_ld/loop/dio" 2>/dev/null || echo ?) extents=$(cat "$_ld/loop/vd_extents" 2>/dev/null || echo ?) backing=$(cat "$_ld/loop/backing_file" 2>/dev/null || echo -)"
    done
    echo
}

if [ "$DUMP" = 0 ]; then
    run_overview
    dump_file "5. Recent zdroid.log" "$SYS/zdroid.log" 25
    echo "Tip: run 'sh $0 --dump' to export a full USB-readable diagnostic file."
    exit 0
fi

mkdir -p "$ZD/logs" 2>/dev/null || true
OUT="$ZD/logs/diag-$(date '+%Y%m%d-%H%M%S').txt"

# 若系统盘未挂载（例如 KINDLE_UI=stop 彻底退出后在书架点诊断），临时挂载读取日志与 dropbox 崩溃记录后再安全卸载
_diag_mnt=0
_did_thaw=0
_diag_cleaned=0
diag_cleanup() {
    [ "$_diag_cleaned" = 1 ] && return 0
    _diag_cleaned=1
    if [ "$_did_thaw" = 1 ]; then
        android_freeze >/dev/null 2>&1 || true
        _did_thaw=0
    fi
    if [ "$_diag_mnt" = 1 ]; then
        storage_umount >/dev/null 2>&1 || true
        _diag_mnt=0
    fi
}
trap 'diag_cleanup; exit 130' INT
trap 'diag_cleanup; exit 143' TERM HUP
trap diag_cleanup EXIT

if ! grep -q " $SYS " /proc/mounts 2>/dev/null && [ -f /mnt/base-us/zdroid-kpw4-sys.img ]; then
    # Kindle 界面还在用这块 eMMC。vdloop Mode 2 会绕过 vfat 直写分区，曾把 cvm 打崩并白屏。
    ZD_VDLOOP_SKIP=1
    export ZD_VDLOOP_SKIP
    if command -v storage_mount >/dev/null 2>&1 && storage_mount >/dev/null 2>&1; then
        _diag_mnt=1
        command -v t >/dev/null 2>&1 && t "diag: temporary mount via standard loop (vdloop skipped, Kindle UI is up)"
    fi
fi

{
    run_overview

    echo "--- 5. Mounts (zdroid / loop) ---"
    grep -E 'zdroid|loop|/mnt/base-us' /proc/mounts 2>/dev/null || true
    _vd_dm=$(dmesg 2>/dev/null | grep vdloop | tail -n 10 || true)
    if [ -n "$_vd_dm" ]; then
        echo "[dmesg vdloop]"
        printf '%s\n' "$_vd_dm"
    fi
    echo

    dump_file "6. Active zdroid.conf" "$ZD/config/zdroid.conf" 120
    dump_file "7. User overrides (user.conf)" "$SYS/user.conf" 100
    dump_file "8. Main zdroid.log" "$SYS/zdroid.log" 150
    dump_file "9. Host start.log" "$ZD/logs/start.log" 80
    dump_file "10. Host install.log" "$ZD/logs/install.log" 80
    dump_file "11. Host fsck.log" "$ZD/logs/fsck.log" 40
    dump_file "12. Host last-run.log" "$ZD/logs/last-run.log" 100
    dump_file "13. Stop log" "/tmp/zdroid-kpw4-stop.log" 60
    dump_file "13b. Saved stop log" "$ZD/logs/stop.log" 60
    # 运行中优先读 tmpfs；Stop 后看 last-run 里的 touchtrace 段
    dump_file "14. Touchtrace (live tmpfs)" "$W/touchtrace.log" 80
    dump_file "15. EPD bridge log" "$W/epd.log" 80
    dump_file "16. Input log" "$W/input.log" 60
    dump_file "17. Input stderr" "$W/input.err" 40
    dump_file "18. Actions log" "/dev/shm/zdroid-kpw4-actions.log" 60
    dump_file "18b. Exit reason (live)" "$W/exit.reason" 10
    dump_file "18c. Exit history" "$ZD/logs/exit.log" 40
    dump_file "18d. Watchdog death dump" "$ZD/logs/watchdog-death.log" 120
    dump_file "19. vdmemd log" "$W/vdmemd.log" 60
    dump_file "20. vdkaf log" "$W/vdkaf.log" 40
    dump_file "21. shutw log" "$W/shutw.log" 40
    dump_file "21b. minipanel log" "$W/minipanel.log" 40

    echo "--- 22. Android crash dropbox / ANR / tombstones / logcat ---"
    if [ -d "$SYS/data/system/dropbox" ]; then
        for _df in $(ls -t "$SYS/data/system/dropbox"/*crash* "$SYS/data/system/dropbox"/*anr* "$SYS/data/system/dropbox"/*wtf* 2>/dev/null | head -n 4); do
            [ -f "$_df" ] || continue
            echo "[dropbox: $(basename "$_df")]"
            case "$_df" in
                *.gz) gzip -dc "$_df" 2>/dev/null | head -n 60 || true ;;
                *)    head -n 60 "$_df" 2>/dev/null || true ;;
            esac
            echo
        done
    fi
    if [ -f "$SYS/data/anr/traces.txt" ]; then
        echo "[anr/traces.txt $PKG main thread]"
        awk -v pkg="$PKG" '/^----- pid /{p=0} index($0, "Cmd line: " pkg) > 0{p=1} p && /^"main" /{m=1} p && m{print; c++; if(c>=45){exit}}' "$SYS/data/anr/traces.txt" 2>/dev/null || true
        echo
    fi
    for _tf in $(ls -t "$SYS/data/tombstones"/tombstone_* 2>/dev/null | head -n 2); do
        [ -f "$_tf" ] || continue
        echo "[tombstone: $(basename "$_tf")]"
        head -n 45 "$_tf" 2>/dev/null || true
        echo
    done

    _cp=$(cat "$W/pid" 2>/dev/null || true)
    if [ -n "$_cp" ] && kill -0 "$_cp" 2>/dev/null; then
        if [ -f "$W/frozen" ] || [ -f "$W/saver_frozen" ]; then
            [ -f "$ZD/runtime/lib/container.sh" ] && . "$ZD/runtime/lib/container.sh"
            [ -f "$ZD/runtime/lib/sleep.sh" ] && . "$ZD/runtime/lib/sleep.sh"
            touch "$W/kfb/ctl/sleep" 2>/dev/null || true
            if command -v android_thaw >/dev/null 2>&1 && android_thaw >/dev/null 2>&1; then
                _did_thaw=1
                usleep 400000 2>/dev/null || sleep 1
            fi
        fi
        _run_lc() {
            if command -v zd_timeout >/dev/null 2>&1; then
                zd_timeout 10 "$@"
            else
                "$@"
            fi
        }
        echo "[logcat -b crash]"
        _run_lc chroot "/proc/$_cp/root" /system/bin/logcat -b crash -d -v threadtime 2>&1 | tail -n 80 || true
        echo
        echo "[logcat -d tail]"
        _run_lc chroot "/proc/$_cp/root" /system/bin/logcat -d -v threadtime 2>&1 | grep -E 'weread|ActivityManager|AndroidRuntime|FATAL|ANR|lmkd|lowmemorykiller|SIGSEGV|SIGILL|SIGABRT' | tail -n 80 || true
        if [ "$_did_thaw" = 1 ]; then
            android_freeze >/dev/null 2>&1 || true
            _did_thaw=0
        fi
    else
        echo "  (container not running; logcat skipped, see dropbox/tombstones above)"
    fi
    echo

    echo "--- 22. dmesg tail ---"
    dmesg 2>/dev/null | tail -n 50 || true
} > "$OUT" 2>&1

diag_cleanup
sync 2>/dev/null || true
echo "[diag] exported full report to: $OUT ($(wc -c < "$OUT" 2>/dev/null | tr -d ' ') bytes)"
