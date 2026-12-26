#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# ZDroid KPW4 — 彻底停止容器、清理全部挂载与循环设备并安全恢复 Kindle 书架
# 参数：
#   (无)        完整停止 + 恢复 Kindle 界面 + USB 就绪检查
#   --shutdown  由 vdshutwatch 关机钩子调用：停容器卸镜像，不拉回 Kindle UI
#   --stale     冷启动前快速清理残留（若上次已彻底退出则瞬间返回）
{
STALE=
SHUT=
case "${1:-}" in
    --stale)    STALE=1 ;;
    --shutdown) SHUT=1; ZDROID_SHUTDOWN=1; export ZDROID_SHUTDOWN ;;
esac

ZD=${ZD:-$(cd "$(dirname "$0")/.." && pwd)}
. "$ZD/runtime/lib/core.sh"
. "$ZD/runtime/lib/kpw4_tune.sh"
. "$ZD/runtime/lib/kindle_ui.sh"
. "$ZD/runtime/lib/container.sh"
. "$ZD/runtime/lib/weread.sh"
. "$ZD/runtime/lib/sleep.sh"

kmsg() { [ -n "$SHUT" ] && echo "zdroid-stop: $*" > /dev/kmsg 2>/dev/null || true; }

# --stale 快速跳过判定
if [ -n "$STALE" ]; then
    _sp=$(cat /tmp/zdroid-kpw4-stop.pid 2>/dev/null)
    if ! { [ -n "$_sp" ] && kill -0 "$_sp" 2>/dev/null; } \
       && [ ! -f "$W/pid" ] && [ ! -f "$W/epd.pid" ] && [ ! -f "$W/input.pid" ] \
       && [ ! -d "$X" ] && [ ! -d "$FZ" ] \
       && [ -z "$(container_pids)" ]; then
        exit 0
    fi
fi

# 防止并发 stop 叠加（原子锁目录；已有 stop 运行时等待其收尾）
STOP_LOCK=/tmp/zdroid-kpw4-stop.lock
if [ -z "$STALE" ]; then
    if ! mkdir "$STOP_LOCK" 2>/dev/null; then
        _li=0
        while [ "$_li" -lt 5 ]; do
            _op=$(cat "$STOP_LOCK/pid" 2>/dev/null)
            [ -n "$_op" ] && break
            usleep 100000 2>/dev/null || sleep 1
            _li=$((_li + 1))
        done
        if [ -n "$_op" ] && kill -0 "$_op" 2>/dev/null; then
            _wi=0
            while kill -0 "$_op" 2>/dev/null && [ "$_wi" -lt 60 ]; do
                usleep 500000 2>/dev/null || sleep 1
                _wi=$((_wi + 1))
            done
            [ -z "$SHUT" ] && exit 0
        fi
        rm -rf "$STOP_LOCK" 2>/dev/null || true
        mkdir "$STOP_LOCK" 2>/dev/null || { [ -z "$SHUT" ] && exit 0; }
    fi
    echo $$ > "$STOP_LOCK/pid"
    echo $$ > /tmp/zdroid-kpw4-stop.pid
    trap 'rm -f /tmp/zdroid-kpw4-stop.pid "$STOP_LOCK/pid"; rmdir "$STOP_LOCK" 2>/dev/null' EXIT
fi

kmsg "begin"
RS=
[ -f "$W/restarting" ] && RS=1
zd_load_conf

# 收集祖先进程链，避免由 sleep_watch/saver_exit_check 触发时误杀自己
_anc=" $$ "
_ap=$$; _ai=0
while [ "$_ai" -lt 16 ]; do
    _ap=$(awk '$1 == "PPid:" {print $2; exit}' "/proc/$_ap/status" 2>/dev/null)
    case "$_ap" in ''|0|1|*[!0-9]*) break ;; esac
    _anc="$_anc$_ap "
    _ai=$((_ai + 1))
done
in_anc() { case "$_anc" in *" $1 "*) return 0 ;; esac; return 1; }

# 若冷启动或框架暂停守护尚在进行，先终止它们（排除祖先，防止占用 $SYS/zdroid.log 或在关机时复活服务）
if [ -z "$STALE" ]; then
    _stp=$(cat "$W/starting/pid" 2>/dev/null)
    if [ -n "$_stp" ] && ! in_anc "$_stp" && kill -0 "$_stp" 2>/dev/null; then
        kill "$_stp" 2>/dev/null || true
        usleep 300000 2>/dev/null || true
        kill -9 "$_stp" 2>/dev/null || true
        rm -f "$W/starting/pid"
        rmdir "$W/starting" 2>/dev/null || true
    fi
    if [ -f "$W/fw/stopper" ] && [ ! -f "$W/fw/stopdone" ]; then
        touch "$W/fw/abort" 2>/dev/null || true
        _fsp=$(cat "$W/fw/stopper" 2>/dev/null)
        if [ -n "$_fsp" ] && ! in_anc "$_fsp" && kill -0 "$_fsp" 2>/dev/null; then
            for _fc in $(pgrep -P "$_fsp" 2>/dev/null); do in_anc "$_fc" || kill -9 "$_fc" 2>/dev/null || true; done
            kill "$_fsp" 2>/dev/null || true
            usleep 200000 2>/dev/null || true
            kill -9 "$_fsp" 2>/dev/null || true
        fi
    fi
fi

# 停止 vdmemd 并解冻容器（SIGSTOP 状态收不到 SIGKILL）
if alive "$W/vdmemd.pid"; then
    _vmp=$(cat "$W/vdmemd.pid")
    kill "$_vmp" 2>/dev/null || true
    usleep 200000 2>/dev/null || true
    kill -9 "$_vmp" 2>/dev/null || true
fi
rm -f "$W/vdmemd.pid"
[ -d "$FZ" ] && android_thaw 2>/dev/null || true

# 停止宿主辅助进程及其非祖先子进程
_kill_list=""
for _f in minipanel watchdog sleep cmd afterboot aot dedup shutw netheal; do
    _p=$(cat "$W/$_f.pid" 2>/dev/null)
    [ -n "$_p" ] || continue
    for _c in $(pgrep -P "$_p" 2>/dev/null); do
        for _cc in $(pgrep -P "$_c" 2>/dev/null); do
            in_anc "$_cc" || { kill "$_cc" 2>/dev/null && _kill_list="$_kill_list $_cc"; }
        done
        in_anc "$_c" || { kill "$_c" 2>/dev/null && _kill_list="$_kill_list $_c"; }
    done
    in_anc "$_p" || { kill "$_p" 2>/dev/null && _kill_list="$_kill_list $_p"; }
done
if [ -n "$_kill_list" ]; then
    usleep 400000 2>/dev/null || sleep 1
    for _p in $_kill_list; do kill -9 "$_p" 2>/dev/null || true; done
fi
for _f in minipanel watchdog sleep cmd afterboot aot dedup shutw netheal; do rm -f "$W/$_f.pid"; done

# 在删除 $W/pid 之前记录容器 rootfs 身份
_croot=$(container_root_id)

# 停止触摸前端与显示桥
input_stop
display_stop
# 正常手动退出时立即用统一的纸白黑字提示反馈（freeze 书架态由 ZDroid-Stop.sh 触发时不盖掉书架误报“返回书架”）
_fw_was_paused=0
if [ -z "$STALE" ] && [ -z "$SHUT" ] && [ -z "$RS" ]; then
    if framework_paused; then
        _fw_was_paused=1
        zd_splash "正在安全返回 Kindle 书架…" 34 1
    else
        zd_splash "正在安全停止容器…" 34 1
    fi
fi

# 彻底终止所有容器进程（KPW4 hostns 无 PID 命名空间，按 rootfs/loop 精确识别）
_i=0
while [ "$_i" -lt 20 ]; do
    _cps=$(container_pids "$_croot")
    [ -n "$_cps" ] || break
    kill -CONT $_cps 2>/dev/null || true
    kill -9 $_cps 2>/dev/null || true
    usleep 200000 2>/dev/null || sleep 1
    _i=$((_i + 1))
done
kmsg "container stopped"

# 卸载容器残留挂载
awk -v r="$R/" 'index($2, r) == 1 { print length($2), $2 }' /proc/mounts | sort -rn | while read -r _ _m; do
    umount "$_m" 2>/dev/null || umount -l "$_m" 2>/dev/null || true
done

# 恢复 fb0 旋转、CPU 调频、VM/Swap/KSM 与 Wi-Fi 接口
if [ -f "$W/fb0.rotate.orig" ] && [ -w /sys/class/graphics/fb0/rotate ]; then
    cat "$W/fb0.rotate.orig" > /sys/class/graphics/fb0/rotate 2>/dev/null || true
fi
kpw4_cpu_tune_restore
kpw4_cpu_restore
kpw4_mem_restore
wifi_restore_iface

# 正常停止时保留最近一次运行时日志尾部到 U 盘，便于重启/插 USB 后排查问题（关机路径不写 /mnt/base-us）
if [ -z "$STALE" ] && [ -z "$SHUT" ] && [ -d "$ZD/logs" ]; then
    {
        echo "== last-run saved at $(date '+%F %T') =="
        echo "--- touchtrace.log (last 80) ---"; tail -n 80 "$W/touchtrace.log" 2>/dev/null || true
        echo "--- epd.log ---"; tail -n 25 "$W/epd.log" 2>/dev/null || true
        echo "--- input.err ---"; tail -n 20 "$W/input.err" 2>/dev/null || true
        echo "--- vdmemd.log ---"; tail -n 20 "$W/vdmemd.log" 2>/dev/null || true
        echo "--- minipanel.log ---"; tail -n 20 "$W/minipanel.log" 2>/dev/null || true
    } > "$ZD/logs/last-run.log" 2>/dev/null || true
fi

# 清理运行时 tmpfs 状态
rm -rf "$X" "$FZ" "$W/alarmfix" "$W/epwfix" "$W/bgnice" "$W/exiting" "$W/thawing" "$W/stop-bundle" "$W/sleep.lock"
rm -f "$W/pid" "$W/booted" "$W/frozen" "$W/saver_frozen" "$W/saver_nofreeze" "$W/saver.t0" \
      "$W/splash.on" "$W/exit.ack" "$W/restarting" "$W/sleep.cur" "$W/sleep.ev."* "$W/sleep.powerd_stuck" "$W/usb.evt" \
      "$W/input.nodes" "$W/input.restarts" "$W/vdkaf.restarts" "$W/unusable.since" \
      "$W/lastinput" "$W/lastpoke" "$W/touchtrace.on" "$W/touchtrace.last" "$W/touchtrace.log" "$W/ui.ready" \
      "$W/dedup.dio_skip" "$W/storage.msg" "$W/wcover.out" "$W/wcover.stuck" "$W/blk_tunables.orig" \
      "$W/wifi.stat" "$W/wifi.idle0" "$W/wifi.wason" "$W/wifi.useroff" "$W/netheal.pid" "$W/netheal.start" "$W/aot.tried" "$W/aot.done" "$W/aot.next" "$W/installing" \
      "$W/hosts" "$W/cmdline" "$W/gestures" "$W/inject" "$W/weread.act" "$W/weread.trim_ts" "$W/fb0.rotate.orig" "$W/epd.log" \
      "$W/input.log" "$W/input.err" "$W/vdmemd.log" "$W/vdmemd.restarts" "$W/minipanel.log" "$W/shutw.log" "$W/fw-after.log"

# 把 stdout/stderr 挪出系统盘再卸载 ext4 镜像（避免 $SYS busy；限制 /tmp 日志体积防占满 tmpfs）
cd / 2>/dev/null || true
if [ -f /tmp/zdroid-kpw4-stop.log ] && [ "$(wc -c < /tmp/zdroid-kpw4-stop.log 2>/dev/null || echo 0)" -gt 65536 ]; then
    tail -c 32768 /tmp/zdroid-kpw4-stop.log > /tmp/zdroid-kpw4-stop.log.t 2>/dev/null \
        && mv -f /tmp/zdroid-kpw4-stop.log.t /tmp/zdroid-kpw4-stop.log || rm -f /tmp/zdroid-kpw4-stop.log.t
fi
exec >>/tmp/zdroid-kpw4-stop.log 2>&1

if [ -z "$STALE" ]; then
    storage_umount
    kmsg "storage unmounted"
fi

if [ -n "$SHUT" ]; then
    vdkaf_stop
    kmsg "done (shutdown)"
    exit 0
fi

save_exit_ui_snapshot() {
    [ -d "$ZD/logs" ] || return 0
    {
        echo "== exit-ui snapshot at $(date '+%F %T') =="
        echo "uptime=$(cat /proc/uptime 2>/dev/null || echo ?) mode=${KINDLE_UI:-freeze} fw_was_paused=${_fw_was_paused:-?}"
        echo
        echo "--- memory ---"
        free -m 2>/dev/null || grep -E 'MemTotal|MemFree|MemAvailable|Buffers|Cached|SwapTotal|SwapFree' /proc/meminfo 2>/dev/null || true
        echo
        echo "--- upstart services ---"
        for _s in framework kppmainapp stackdumpd pillow awesome volumd mtp; do
            _st=$(zd_timeout 2 initctl status "$_s" 2>/dev/null || true)
            [ -n "$_st" ] && echo "  $_st"
        done
        echo
        echo "--- processes ---"
        for _p in KPPMainApp cvm awesome chromium Xorg lipc-daemon stackdumpd; do
            _pids=$(pidof "$_p" 2>/dev/null || true)
            printf "  %-12s %s\n" "$_p:" "${_pids:--}"
        done
        echo
        echo "--- process details ---"
        ( ps axw 2>/dev/null || ps -ef 2>/dev/null || ps w 2>/dev/null || ps 2>/dev/null ) \
            | grep -iE 'kpp|chromium|pillow|awesome|cvm|xorg|stackdump' \
            | grep -v grep | head -n 40 || true
        echo
        echo "--- lipc ---"
        echo "  KPPMainApp:       $(zd_timeout 2 lipc-probe com.lab126.KPPMainApp 2>/dev/null || echo fail)"
        echo "  pillow:           $(zd_timeout 2 lipc-probe com.lab126.pillow 2>/dev/null || echo fail)"
        echo "  activeApp:        $(zd_timeout 2 lipc-get-prop -s com.lab126.appmgrd activeApp 2>/dev/null || echo fail)"
        echo "  frameworkStarted: $(zd_timeout 2 lipc-get-prop com.lab126.kaf frameworkStarted 2>/dev/null || echo fail)"
        echo "  powerd.state:     $(zd_timeout 2 lipc-get-prop com.lab126.powerd state 2>/dev/null || echo fail)"
        if command -v xwininfo >/dev/null 2>&1; then
            echo
            echo "--- xwininfo -root -tree (top 80) ---"
            ( export DISPLAY=:0; zd_timeout 3 xwininfo -root -tree 2>/dev/null ) | head -n 80 || true
        fi
        if [ -r /var/log/messages ]; then
            echo
            echo "--- /var/log/messages (filtered tail) ---"
            tail -n 2000 /var/log/messages 2>/dev/null \
                | grep -iE 'kpp|pillow|appmgrd|awesome|chromium|cvm|stackdump|oom|killed|segfault|framework|xorg' \
                | tail -n 120 || true
            echo
            echo "--- /var/log/messages (raw last 30) ---"
            tail -n 30 /var/log/messages 2>/dev/null || true
        fi
    } > "$ZD/logs/last-exit-ui.log" 2>/dev/null || true
}

if [ -z "$STALE" ] && [ -z "$RS" ]; then
    framework_start
    userstore_check stop
    if [ "$_fw_was_paused" = 0 ]; then
        zd_splash "容器已安全停止，现在可安全连接 USB" 32
        sleep 2
        lipc-set-prop com.lab126.appmgrd start "app://com.lab126.KPPMainApp?view=KPP_HOME" 2>/dev/null || true
        DISPLAY=:0 xrefresh 2>/dev/null || true
    fi
    [ -d "$ZD/logs" ] && [ -f /tmp/zdroid-kpw4-stop.log ] && tail -n 80 /tmp/zdroid-kpw4-stop.log > "$ZD/logs/stop.log" 2>/dev/null || true
    save_exit_ui_snapshot
    sync 2>/dev/null || true
fi

exit 0
}
