#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# ZDroid KPW4 — 主启动入口（支持冷启动 / 冻结秒恢复 / --in-chroot / --exit）
# 整个脚本包在 { } 里，确保被覆盖更新时不会读到半截。
{
# 仅在宿主侧关闭从启动器/SSH 继承的多余 FD，防止漏进 zygote 导致开机失败。
# 注意：eval 内绝不加 2>/dev/null（busybox ash 1.34 在 FD 11 会死循环）。
case "$1" in
    --in-chroot) ;;
    *)
        for _fd in $(ls /proc/$$/fd 2>/dev/null); do
            case "$_fd" in 0|1|2|*[!0-9]*) ;; *) eval "exec $_fd>&-" ;; esac
        done ;;
esac

umask 022
ZD=${ZD:-$(cd "$(dirname "$0")/.." && pwd)}
. "$ZD/runtime/lib/core.sh"

mkdir -p "$W" "$ZD/logs" 2>/dev/null || true

load_runtime_libs() {
    . "$ZD/runtime/lib/kpw4_tune.sh"
    . "$ZD/runtime/lib/kindle_ui.sh"
    . "$ZD/runtime/lib/container.sh"
    . "$ZD/runtime/lib/weread.sh"
    . "$ZD/runtime/lib/sleep.sh"
    . "$ZD/runtime/lib/daemon.sh"
}

# 阶段二：unshare -m 内部入口
if [ "$1" = "--in-chroot" ]; then
    load_runtime_libs
    zd_load_conf
    container_run_in_ns "$2" "$3"
    exit 1
fi

# 兜底返回 Kindle 入口（由 zdroid-action.sh 8 秒超时触发）
if [ "$1" = "--exit" ]; then
    load_runtime_libs
    zd_load_conf
    ( : >>"$LOG" ) 2>/dev/null && exec >>"$LOG" 2>&1
    t "start(--exit): direct return to kindle (pid $$)"
    do_exit
    exit 0
fi

# 检查 Kindle 是否正在关机或重启
kindle_shutting_down() {
    [ -e /tmp/shutdown_in_progress ] || return 1
    initctl status shutdown 2>/dev/null | grep -q 'start/' && return 0
    case "$(runlevel 2>/dev/null | awk '{print $2}')" in 0|6) return 0 ;; esac
    return 1
}

if kindle_shutting_down; then
    zd_notice "Kindle 正在关机或重启，已取消启动微信读书" "Kindle shutting down: launch skipped" 4
    exit 0
fi

# 脱离书架启动器进程组与会话，避免被 Kindle 框架回收；脱离前先出首屏图案与文字，消除挂载/停框架前的空白等待
if [ -z "${ZDROID_DETACHED:-}" ]; then
    echo 0 > /proc/$$/oom_score_adj 2>/dev/null || true
    zd_slog "launch requested pid=$$"
    _sp0=$(cat /tmp/zdroid-kpw4-stop.pid 2>/dev/null)
    _p0=$(cat "$W/pid" 2>/dev/null)
    if ! { [ -n "$_sp0" ] && kill -0 "$_sp0" 2>/dev/null; } \
       && [ ! -d "$W/starting" ] && [ ! -d "$W/thawing" ] \
       && ! { [ -n "$_p0" ] && kill -0 "$_p0" 2>/dev/null && [ ! -f "$W/frozen" ]; }; then
        _es_now=$(cut -d. -f1 /proc/uptime 2>/dev/null || echo 0)
        _es_prev=$(cat "$W/fw/early_screen" 2>/dev/null || true)
        _es_recent=0
        case "$_es_now" in ''|*[!0-9]*) _es_now=0 ;; esac
        case "$_es_prev" in ''|*[!0-9]*) _es_prev= ;; esac
        if [ -n "$_es_prev" ] && [ "$_es_now" -ge "$_es_prev" ] && [ $((_es_now - _es_prev)) -lt 15 ]; then
            _es_recent=1
        fi
        if [ "$_es_recent" = 0 ]; then
            if [ ! -f "$W/fw/paused" ]; then
                mkdir -p "$W/fw" 2>/dev/null || true
                _es_s=$(cat /sys/class/graphics/fb0/stride 2>/dev/null)
                _es_y=$(cut -d, -f2 /sys/class/graphics/fb0/pan 2>/dev/null)
                _es_r=$(sed -n 's/.*x\([0-9]*\)p.*/\1/p' /sys/class/graphics/fb0/modes 2>/dev/null | head -n 1)
                if [ -n "$_es_s" ] && [ -n "$_es_r" ]; then
                    echo "$_es_s ${_es_y:-0} $_es_r" > "$W/fw/geom"
                    dd if=/dev/fb0 of="$W/fw/kindle-screen.raw" bs="$_es_s" skip="${_es_y:-0}" count="$_es_r" 2>/dev/null \
                        && echo "$_es_now" > "$W/fw/early_screen" || true
                fi
            fi
            if [ -f "$W/frozen" ]; then
                zd_splash "正在恢复微信读书…" 38 1
            else
                zd_splash "正在启动微信读书 (ZDroid KPW4)…" 36 1
            fi
        fi
    fi
    if command -v setsid >/dev/null 2>&1 && command -v env >/dev/null 2>&1; then
        exec env -i ZDROID_DETACHED=1 ZD="$ZD" PATH="$PATH" \
            ${_ZD_TMO:+_ZD_TMO="$_ZD_TMO"} \
            ${LOOP_KMOD_ENV:+LOOP_KMOD="$LOOP_KMOD_ENV"} \
            ${LOOP_KMOD_DIRECT_ENV:+LOOP_KMOD_DIRECT="$LOOP_KMOD_DIRECT_ENV"} \
            setsid sh "$0" "$@" </dev/null
    fi
    ZDROID_DETACHED=1
fi

load_runtime_libs

# 仅在真正启动容器路径开启 vdloop 连续失败熔断计数（排除 --in-chroot / --exit / diag / install）
ZD_VDLOOP_TRACK=1
export ZD_VDLOOP_TRACK

# 若有正在进行的 stop，最多等 30 秒让它收尾
_sp=$(cat /tmp/zdroid-kpw4-stop.pid 2>/dev/null)
if [ -n "$_sp" ] && kill -0 "$_sp" 2>/dev/null; then
    _wi=0
    while kill -0 "$_sp" 2>/dev/null && [ "$_wi" -lt 60 ]; do
        usleep 500000 2>/dev/null || sleep 1
        _wi=$((_wi + 1))
    done
fi

# 先挂载系统盘并打开日志（超过 512KB 自动截断）
rm -f "$W/storage.msg" 2>/dev/null || true
if [ -f "$SYSTEM_IMG" ]; then
    storage_mount || true
fi
mkdir -p "$SYS" 2>/dev/null || true
if [ -f "$LOG" ] && [ "$(wc -c < "$LOG" 2>/dev/null || echo 0)" -gt 524288 ]; then
    tail -c 262144 "$LOG" > "$LOG.tmp" 2>/dev/null && mv -f "$LOG.tmp" "$LOG" || rm -f "$LOG.tmp"
fi
if ( : >>"$LOG" ) 2>/dev/null; then
    exec >>"$LOG" 2>&1
else
    zd_slog "cannot write $LOG, falling back to /tmp/zdroid-kpw4-start.log"
    exec >>/tmp/zdroid-kpw4-start.log 2>&1
fi

zd_load_conf
echo "== $(date '+%F %T') zdroid-start up=$(cut -d' ' -f1 /proc/uptime 2>/dev/null) ui=$KINDLE_UI =="
if [ -s "$W/storage.msg" ]; then
    while IFS= read -r _smsg; do
        [ -n "$_smsg" ] && t "$_smsg"
    done < "$W/storage.msg"
    rm -f "$W/storage.msg"
fi

# 启动全部宿主后台守护
start_helpers() {
    rm -rf "$W/exiting" "$W/exit.ack" "$W/unusable.since"
    rm -f "$W/input.restarts" "$W/vdkaf.restarts" "$W/input.nodes"
    alive "$W/cmd.pid" && kill "$(cat "$W/cmd.pid")" 2>/dev/null || true
    alive "$W/watchdog.pid" && kill "$(cat "$W/watchdog.pid")" 2>/dev/null || true
    sleep_watch_stop

    cmd_listen &
    echo $! > "$W/cmd.pid"

    sleep_watch &
    echo $! > "$W/sleep.pid"

    watchdog_loop &
    echo $! > "$W/watchdog.pid"

    kpw4_dedup_start

    # 轻量触摸时间线：默认关；落 /dev/shm，仅调试时 user.conf 设 TOUCHTRACE=1
    rm -f "$W/touchtrace.on" "$W/ui.ready" 2>/dev/null || true
    : > "$W/touchtrace.log" 2>/dev/null || true
    : > "$W/touchtrace.last" 2>/dev/null || true
    if [ "${TOUCHTRACE:-0}" != 0 ]; then
        : > "$W/touchtrace.on" 2>/dev/null || true
        t "touchtrace: enabled (tmpfs poke timeline)"
    else
        t "touchtrace: disabled"
    fi

    # vdmemd：保护微信读书前台不换出，低内存时优雅压后台（VDMEMD_COMPACT=0 时传 --touch-ts "" 显式禁用 3 分钟 compact）
    vdmemd_start

    # 关机钩子：二进制与全部脚本复制到 tmpfs 运行，绝不占住 /mnt/base-us
    if [ ! -e /tmp/shutdown_in_progress ] && [ -x "$ZD/bin/vdshutwatch" ] && ! alive "$W/shutw.pid"; then
        mkdir -p "$W/stop-bundle/runtime/lib" "$W/stop-bundle/config" 2>/dev/null || true
        cp -f "$ZD/bin/vdshutwatch" "$W/stop-bundle/vdshutwatch" 2>/dev/null || true
        chmod 755 "$W/stop-bundle/vdshutwatch" 2>/dev/null || true
        cp -f "$ZD/runtime/zdroid-stop.sh" "$W/stop-bundle/runtime/" 2>/dev/null || true
        cp -f "$ZD/runtime/lib/"*.sh "$W/stop-bundle/runtime/lib/" 2>/dev/null || true
        cp -f "$ZD/config/zdroid.conf" "$W/stop-bundle/config/" 2>/dev/null || true
        _sw_bin="$W/stop-bundle/vdshutwatch"
        [ -x "$_sw_bin" ] || _sw_bin="$ZD/bin/vdshutwatch"
        ( cd / && exec "$_sw_bin" env ZDROID_SHUTDOWN=1 ZD="$W/stop-bundle" sh "$W/stop-bundle/runtime/zdroid-stop.sh" --shutdown ) </dev/null >>"$W/shutw.log" 2>&1 &
        echo $! > "$W/shutw.pid"
    fi

    host_oom_protect
}

# 检查已存在的容器是否健康
container_unusable() {
    _cp=$1
    _comm=$(cat "/proc/$_cp/comm" 2>/dev/null)
    [ "$_comm" = init ] || { rm -f "$W/unusable.since" 2>/dev/null || true; echo "pid $_cp comm=$_comm"; return 0; }
    [ -f "$W/booted" ] || return 0
    _ss=; _sf=; _zg=
    for _p in $(container_pids); do
        case "$(cat "/proc/$_p/comm" 2>/dev/null)" in
            system_server) _ss=1 ;;
            surfaceflinger) _sf=1 ;;
            zygote|zygote64|main) _zg=1 ;;
        esac
    done
    if [ -n "$_ss" ] && [ -n "$_sf" ]; then
        rm -f "$W/unusable.since" 2>/dev/null || true
        return 0
    fi
    # Android 自己重启 framework（zygote 还在、进程短暂缺失）时给 45 秒宽限，避免误判坏掉而多冷启一次
    if [ -n "$_zg" ] && [ ! -f "$W/frozen" ] && [ ! -f "$W/saver_frozen" ] && [ ! -f "$W/restarting" ] && [ ! -d "$W/exiting" ]; then
        # 用 /proc/uptime（深度休眠停走）而不是墙钟；旧记录超过 5 分钟或时钟倒退时从现在重新计时
        _un=$(cut -d. -f1 /proc/uptime 2>/dev/null)
        _us=$(cat "$W/unusable.since" 2>/dev/null)
        case "$_us" in ''|*[!0-9]*) _us=$_un ;; esac
        [ -n "$_un" ] && [ "$_un" -ge "$_us" ] 2>/dev/null && [ $((_un - _us)) -le 300 ] || _us=$_un
        echo "$_us" > "$W/unusable.since" 2>/dev/null || true
        if [ -n "$_un" ] && [ $((_un - _us)) -lt "${UNUSABLE_GRACE_S:-45}" ]; then
            return 0
        fi
    fi
    rm -f "$W/unusable.since" 2>/dev/null || true
    [ -n "$_ss" ] || echo "system_server gone"
    [ -n "$_sf" ] || echo "surfaceflinger gone"
}

# 原子目录锁（防墨水屏双击 TOCTOU，空 pid 短暂等待后再判陈旧锁）
zd_lock_dir() { # lock_dir
    _ld=$1
    if mkdir "$_ld" 2>/dev/null; then
        echo $$ > "$_ld/pid"
        return 0
    fi
    _li=0
    while [ "$_li" -lt 5 ]; do
        _lp=$(cat "$_ld/pid" 2>/dev/null)
        [ -n "$_lp" ] && break
        usleep 100000 2>/dev/null || sleep 1
        _li=$((_li + 1))
    done
    if [ -n "$_lp" ] && kill -0 "$_lp" 2>/dev/null; then
        return 1
    fi
    rm -rf "$_ld" 2>/dev/null || true
    mkdir "$_ld" 2>/dev/null || return 1
    echo $$ > "$_ld/pid"
    return 0
}

P=$(cat "$W/pid" 2>/dev/null)
if [ -n "$P" ] && kill -0 "$P" 2>/dev/null && [ ! -d "$W/starting" ]; then
    _why=$(container_unusable "$P" | tr '\n' ';')
    if [ -n "$_why" ]; then
        t "start: existing container unusable ($_why), resetting"
        zd_splash "容器状态异常，正在重置重启…" 34
        touch "$W/restarting"
        exec >>/tmp/zdroid-kpw4-stop.log 2>&1
        ZD="$ZD" sh "$ZD/runtime/zdroid-stop.sh" >/dev/null 2>&1 || true
        storage_mount || true
        ( : >>"$LOG" ) 2>/dev/null && exec >>"$LOG" 2>&1
        P=
    fi
fi

# === 路径 A：容器已冻结 -> ~1 秒极速解冻 ===
if [ -n "$P" ] && kill -0 "$P" 2>/dev/null; then
    if [ -f "$W/frozen" ]; then
        if ! zd_lock_dir "$W/thawing"; then
            t "thaw: already in progress (pid $(cat "$W/thawing/pid" 2>/dev/null || echo '?'))"
            exit 0
        fi
        trap 'rm -f "$W/thawing/pid"; rmdir "$W/thawing" 2>/dev/null' EXIT

        t "thaw: resuming frozen container (pid $P)"
        kpw4_cpu_set performance
        framework_stop
        zd_splash "正在恢复微信读书…" 38 1
        touch "$X/ctl/sleep"
        input_grab
        android_thaw
        rm -f "$W/frozen" "$W/saver_frozen" "$W/saver_nofreeze"
        alive "$W/epd.pid" || display_start
        start_helpers
        usleep 300000 2>/dev/null || sleep 1
        rm -f "$X/ctl/sleep"
        epd_send FULL || true

        [ "${BOOT_TO_HOME:-0}" = 1 ] || weread_launch
        weread_protect
        kpw4_cpu_restore
        kpw4_cpu_tune_on
        t "thaw: ready"
        exit 0
    fi

    # === 路径 B：容器已在运行 -> 直接切到微信读书 ===
    t "start: container already running (pid $P), bringing WeRead to front"
    weread_launch
    epd_send FULL || true
    exit 0
fi

# === 路径 C：冷启动 ===
if ! zd_lock_dir "$W/starting"; then
    t "start: already starting (pid $(cat "$W/starting/pid" 2>/dev/null || echo '?')), ignoring duplicate tap"
    exit 0
fi
trap 'rm -f "$W/starting/pid"; rmdir "$W/starting" 2>/dev/null' EXIT

# 清理上次异常遗留状态（干净时瞬间跳过）
ZD="$ZD" sh "$ZD/runtime/zdroid-stop.sh" --stale >/dev/null 2>&1 || true

# 确认系统镜像与 Micro-AOSP rootfs 就绪
if ! storage_mount || [ ! -x "$R/init" ]; then
    zd_notice "未找到 ZDroid KPW4 系统镜像，请先运行离线安装脚本" "Missing rootfs: run installer/install-kpw4.sh first" 8
    exit 1
fi

# 内核模块加载与接管 Kindle 界面并行（省约 1–2 秒冷启动）；kpw4_mem_on 依赖 zram 模块，必须等 kmod_load 完成
kmod_load &
_kmod_pid=$!
kpw4_cpu_set performance

# 接管 Kindle 原生 UI 并显示开机提示
if ! framework_stop; then
    wait "$_kmod_pid" 2>/dev/null || true
    kpw4_cpu_restore
    kpw4_mem_restore
    zd_notice "接管 Kindle 界面失败" "Failed to pause Kindle UI" 6
    exit 1
fi
if ! wait "$_kmod_pid"; then
    t "start: kmod_load failed after framework pause; restoring Kindle UI"
    framework_start || true
    kpw4_cpu_restore
    kpw4_mem_restore
    zd_notice "当前 KPW4 固件内核 ($(uname -r)) 缺少匹配的 binder 模块" "No matching 4.1.15 binder.ko for this firmware" 10
    exit 1
fi

# 锁定启动期性能，调优内存/swap/build.prop
kpw4_mem_on
kpw4_android_props
zd_splash "正在启动微信读书 (ZDroid KPW4)…" 36
touch "$W/splash.on"

# 显示桥 + 触摸前端 + 容器启动
display_prepare
settings_publish
touch "$X/ctl/sleep"
display_start || {
    exec >>/tmp/zdroid-kpw4-stop.log 2>&1
    ZD="$ZD" sh "$ZD/runtime/zdroid-stop.sh" >/dev/null 2>&1 || true
    exit 1
}
input_start || true
container_start
vdloop_arm_boot
start_helpers

# 后台完成 boot_completed 后初始化与微信读书拉起
( weread_after_boot ) </dev/null >>"$LOG" 2>&1 &
echo $! > "$W/afterboot.pid"
t "start: cold boot handed off (afterboot pid $!)"
exit 0
}
