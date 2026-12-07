# SPDX-License-Identifier: GPL-3.0-or-later
# ZDroid KPW4 — 核心公共库（专为 KPW4 i.MX6SLL / 4.1.15 / 512MB 编写）
# 全部路径与官方 VeraDroid / VeraDroid Mini 100% 隔离。

PATH=/usr/bin:/bin:/usr/sbin:/sbin:$PATH
export PATH

# 固定路径常量
ZD=${ZD:-/mnt/base-us/zdroid-kpw4}
SYS=/mnt/base-us/system/zdroid-kpw4
SYSTEM_IMG=/mnt/base-us/zdroid-kpw4-sys.img
W=/dev/shm/zdroid-kpw4
R=$SYS/rootfs
X=$W/kfb
FZ=$W/freezer/vd
LOG=$SYS/zdroid.log
START_LOG=$ZD/logs/start.log
USER_CONF=$SYS/user.conf

# KPW4 固定硬件常量（10 代 moonshine / rex）
KPW4_W=1072
KPW4_H=1448
KPW4_DPI=300
KPW4_FL_COLD=bl
KPW4_KLIB_MP=/kindle_library

# KPW4 4.1.15 内核为 2G/2G 虚拟地址分割：
# 带 ro.vd.artbase 的镜像使用 8MB 栈（自顶向下 mmap）；老镜像用 unlimited 栈避免 libart 与 boot image 重叠。
zd_art_stack() {
    _bp=${1:-$R/system/build.prop}
    if grep -q '^ro\.vd\.artbase=' "$_bp" 2>/dev/null; then
        ulimit -s 8192 2>/dev/null || true
    else
        ulimit -s unlimited 2>/dev/null || true
    fi
}
zd_art_stack

# 保证 /mnt/base-us 允许执行宿主二进制（部分固件 vfat 挂载带 noexec）
case "$(stat -f -c %T /mnt/base-us 2>/dev/null || true)" in
    vfat|msdos|exfat) mount -o remount,exec /mnt/base-us 2>/dev/null || true ;;
esac

# 加载配置：默认 zdroid.conf -> 用户覆盖 user.conf
zd_load_conf() {
    [ -f "$ZD/config/zdroid.conf" ] && . "$ZD/config/zdroid.conf"
    [ -f "$USER_CONF" ] && . "$USER_CONF"
    # 兼容 MiniPanelActivity 写入的 KFB_SMOOTH=2/3/4
    case "${KFB_SMOOTH:-0}" in
        1) KFB_MODE=2; KFB_HOLD=0;  KFB_SETTLE=18; KFB_SCROLLWFM=0 ;;
        2) KFB_MODE=0; KFB_HOLD=0;  KFB_SETTLE=20; KFB_SCROLLWFM=0 ;;
        3) KFB_MODE=1; KFB_HOLD=0;  KFB_SETTLE=30; KFB_SCROLLWFM=0 ;;
        4) KFB_MODE=2; KFB_HOLD=0;  KFB_SETTLE=15; KFB_SCROLLWFM=1 ;;
        *) KFB_SMOOTH=0 ;;
    esac
    # KINDLE_UI=stop 时强制完全退出（冻结 Android + 重启框架会双占内存）
    if [ "${KINDLE_UI:-freeze}" = stop ]; then
        RETURN_MODE=off
    else
        RETURN_MODE=freeze
    fi
}

# 原子更新 KEY=VALUE 配置文件
zd_conf_set() { # file key [value]
    _f=$1; _k=$2
    mkdir -p "$(dirname "$_f")" 2>/dev/null || true
    [ -f "$_f" ] || : > "$_f" 2>/dev/null || return 1
    _t="$_f.tmp.$$"
    grep -v "^${_k}=" "$_f" > "$_t" 2>/dev/null || true
    [ $# -ge 3 ] && printf '%s=%s\n' "$_k" "$3" >> "$_t" 2>/dev/null
    mv -f "$_t" "$_f" 2>/dev/null || { rm -f "$_t"; return 1; }
}

# 探测可用 FBInk 与中文字体
FBINK=
for _fb in "$ZD/bin/fbink" /mnt/us/koreader/fbink /mnt/us/libkh/bin/fbink; do
    if [ -x "$_fb" ] && "$_fb" -e >/dev/null 2>&1; then
        FBINK=$_fb
        break
    fi
done
KFONT=
for _kf in /usr/java/lib/fonts/STHeitiMedium.ttf /usr/java/lib/fonts/STSongMedium.ttf "$ZD/fonts/DroidSansFallback.ttf"; do
    [ -f "$_kf" ] && { KFONT=$_kf; break; }
done

# 日志（附单调 uptime）
t() {
    read -r _up _ < /proc/uptime 2>/dev/null || _up=?
    echo "[$(date +%H:%M:%S) up=$_up] $*"
}

zd_slog() {
    mkdir -p "$ZD/logs" 2>/dev/null || true
    if [ -f "$START_LOG" ] && [ "$(wc -c < "$START_LOG" 2>/dev/null || echo 0)" -gt 65536 ]; then
        tail -c 32768 "$START_LOG" > "$START_LOG.tmp" 2>/dev/null && mv -f "$START_LOG.tmp" "$START_LOG" || rm -f "$START_LOG.tmp"
    fi
    read -r _up _ < /proc/uptime 2>/dev/null || _up=?
    echo "[$(date '+%F %T') up=$_up] $*" >> "$START_LOG" 2>/dev/null || true
}

zd_splash() { # text [px]
    if [ -x "$FBINK" ] && [ -n "$KFONT" ]; then
        "$FBINK" -q -c -m -M -t "regular=$KFONT,px=${2:-40}" "$1" 2>/dev/null && return 0
    fi
    command -v eips >/dev/null 2>&1 && { eips -c >/dev/null 2>&1; eips 1 3 "$1" >/dev/null 2>&1; }
    return 0
}

zd_notice() { # zh en [sec]
    t "notice: $2"
    zd_slog "NOTICE: $2 | $1"
    _s=${3:-10}; _i=0
    while :; do
        if [ -x "$FBINK" ] && [ -n "$KFONT" ]; then
            "$FBINK" -q -c -m -M -t "regular=$KFONT,px=34" "$1

$2

log: zdroid-kpw4/logs/start.log" 2>/dev/null || true
        else
            eips -c >/dev/null 2>&1 || true
            eips 1 3 "ZDroid: $2" >/dev/null 2>&1 || true
        fi
        [ "$_i" -ge "$_s" ] && break
        sleep 5; _i=$((_i + 5))
    done
}

# 兼容不同 BusyBox timeout 语法
zd_timeout() { # sec cmd...
    _ts=$1; shift
    if [ -z "${_ZD_TMO:-}" ]; then
        if timeout 5 true 2>/dev/null; then _ZD_TMO=new
        elif timeout -t 5 true 2>/dev/null; then _ZD_TMO=old
        else _ZD_TMO=none; fi
    fi
    case "$_ZD_TMO" in
        new) timeout "$_ts" "$@" ;;
        old) timeout -t "$_ts" "$@" ;;
        *)   "$@" ;;
    esac
}

alive() {
    [ -f "$1" ] || return 1
    _ap=$(cat "$1" 2>/dev/null)
    [ -n "$_ap" ] && kill -0 "$_ap" 2>/dev/null
}

# 读写容器内命令：KPW4 4.1.15 使用 unshare -m (hostns/chroot 模式)
zd_in() {
    _p=$(cat "$W/pid" 2>/dev/null)
    [ -n "$_p" ] && kill -0 "$_p" 2>/dev/null || return 1
    echo "chroot /proc/$_p/root"
}

adb_sh() {
    _pref=$(zd_in) || return 1
    ( zd_art_stack
      $_pref /system/bin/sh -c "export PATH=/system/bin:/system/xbin ANDROID_DATA=/data ANDROID_ROOT=/system; $*" )
}

adb_sh_t() { # sec cmd
    _t=$1; shift
    _pref=$(zd_in) || return 1
    ( zd_art_stack
      zd_timeout "$_t" $_pref /system/bin/sh -c "export PATH=/system/bin:/system/xbin ANDROID_DATA=/data ANDROID_ROOT=/system; $*" )
}

epd_send() {
    [ -p "$X/epd.fifo" ] && alive "$W/epd.pid" || return 1
    zd_timeout 3 sh -c 'printf "%s\n" "$1" > "$2"' _ "$*" "$X/epd.fifo"
}

# Wi-Fi 控制（走 Kindle 原生 lipc，不动飞行模式）
wifi_dis() {
    lipc-hash-prop com.lab126.cmd disableInterfaces </dev/null 2>/dev/null \
        | sed -n "s/^[[:space:]]*$1 = (\([0-9]*\)).*/\1/p" | head -n 1
}
wifi_state() {
    _wa=$(lipc-get-prop com.lab126.cmd wirelessEnable 2>/dev/null)
    _wd=$(wifi_dis wifi)
    if [ -n "$_wd" ]; then [ "$_wd" = 0 ] && _ww=1 || _ww=0; else _ww=${_wa:-1}; fi
    [ "$_wa" = 0 ] && _ww=0
    echo "$_ww"
}
wifi_set() { # 0|1
    _wd=$(wifi_dis wifi)
    if [ -n "$_wd" ]; then
        _wn=$(wifi_dis wan)
        [ "$1" = 1 ] && _wv=0 || _wv=1
        echo "{ wan = (${_wn:-0}), wifi = ($_wv) }" | zd_timeout 5 lipc-hash-prop com.lab126.cmd disableInterfaces >/dev/null 2>&1 || true
        [ "$1" = 1 ] && [ "$(zd_timeout 5 lipc-get-prop com.lab126.cmd wirelessEnable 2>/dev/null)" = 0 ] \
            && zd_timeout 5 lipc-set-prop -i com.lab126.cmd wirelessEnable 1 >/dev/null 2>&1 || true
    else
        zd_timeout 5 lipc-set-prop -i com.lab126.cmd wirelessEnable "$1" >/dev/null 2>&1 || true
    fi
}
wifi_restore_iface() {
    [ "$(wifi_dis wifi)" = 1 ] || return 0
    _wn=$(wifi_dis wan)
    echo "{ wan = (${_wn:-0}), wifi = (0) }" | zd_timeout 5 lipc-hash-prop com.lab126.cmd disableInterfaces >/dev/null 2>&1 || true
}

# --- 系统盘 loop 挂载与安全卸载（ext4 on vfat）---
img_loops() {
    for _b in /sys/block/loop*/loop/backing_file; do
        case "$(cat "$_b" 2>/dev/null || true)" in
            *zdroid-kpw4-sys.img) _d=${_b%/loop/backing_file}; echo "${_d##*/}" ;;
        esac
    done
}
loop_dev() {
    _n=${1#loop}
    [ -b "/dev/loop$_n" ] && echo "/dev/loop$_n" || echo "/dev/loop/$_n"
}

storage_mount() {
    [ -f "$SYSTEM_IMG" ] || return 1
    grep -q " $SYS " /proc/mounts 2>/dev/null && return 0
    mkdir -p "$SYS" "$ZD/logs" 2>/dev/null || true

    # 绝不双挂同一个 ext4 镜像：先尝试解绑残留 loop
    _i=0
    while [ -n "$(img_loops)" ]; do
        for _l in $(img_loops); do losetup -d "$(loop_dev "$_l")" 2>/dev/null || true; done
        [ -z "$(img_loops)" ] && break
        _i=$((_i + 1))
        [ "$_i" -ge 15 ] && { t "storage: image still busy on $(img_loops | tr '\n' ' ')"; return 1; }
        usleep 200000 2>/dev/null || sleep 1
    done

    # 挂载前自动修复可能因异常断电产生的 ext4 元数据不一致
    if command -v e2fsck >/dev/null 2>&1; then
        e2fsck -p "$SYSTEM_IMG" >"$ZD/logs/fsck.log" 2>&1; _rc=$?
        if [ "$_rc" -ge 4 ]; then
            e2fsck -y "$SYSTEM_IMG" >>"$ZD/logs/fsck.log" 2>&1 || true
        fi
    fi

    _opts_turbo="rw,noatime,nodiratime,barrier=0,commit=60"
    _opts_safe="rw,noatime,nodiratime"
    if mount -t ext4 -o "loop,$_opts_turbo" "$SYSTEM_IMG" "$SYS" 2>/dev/null \
       || mount -t ext4 -o "loop,$_opts_safe" "$SYSTEM_IMG" "$SYS" 2>/dev/null \
       || mount -o loop "$SYSTEM_IMG" "$SYS" 2>/dev/null; then
        for _l in $(img_loops); do
            [ -w "/sys/block/$_l/queue/read_ahead_kb" ] && echo 64 > "/sys/block/$_l/queue/read_ahead_kb" 2>/dev/null || true
        done
        return 0
    fi
    return 1
}

storage_umount() {
    sync 2>/dev/null || true
    # 由深到浅卸载 $SYS 下的残留挂载
    awk -v d="$SYS" 'index($2, d "/") == 1 {print length($2), $2}' /proc/mounts | sort -rn | while read -r _ _m; do
        umount "$_m" 2>/dev/null || umount -l "$_m" 2>/dev/null || true
    done
    _dev=$(awk -v m="$SYS" '$2 == m {print $1}' /proc/mounts | tail -n 1)
    if [ -n "$_dev" ]; then
        _i=0
        while ! umount "$SYS" 2>/dev/null; do
            _i=$((_i + 1))
            # 第 5 次（1 秒）仍忙时，精准清掉仍占住 $SYS（如残留日志 FD / 孤儿 sleep）的非祖先宿主进程，确保退出可顺利插 USB
            if [ "$_i" -eq 5 ] || [ "$_i" -eq 15 ]; then
                _uanc=" 1 $$ "
                _up=$$; _ua=0
                while [ "$_ua" -lt 16 ]; do
                    _up=$(awk '$1 == "PPid:" {print $2; exit}' "/proc/$_up/status" 2>/dev/null)
                    case "$_up" in ''|0|1|*[!0-9]*) break ;; esac
                    _uanc="$_uanc$_up "
                    _ua=$((_ua + 1))
                done
                for _hp in /proc/[0-9]*; do
                    _hpid=${_hp#/proc/}
                    case "$_uanc" in *" $_hpid "*) continue ;; esac
                    _hit=0
                    case "$(readlink "$_hp/cwd" 2>/dev/null || true)" in "$SYS"|"$SYS"/*) _hit=1 ;; esac
                    if [ "$_hit" = 0 ]; then
                        for _hfd in "$_hp"/fd/*; do
                            case "$(readlink "$_hfd" 2>/dev/null || true)" in "$SYS"|"$SYS"/*) _hit=1; break ;; esac
                        done
                    fi
                    if [ "$_hit" = 1 ]; then
                        t "storage: killing lingering holder pid=$_hpid ($(cat "$_hp/comm" 2>/dev/null))"
                        kill -9 "$_hpid" 2>/dev/null || true
                    fi
                done
            fi
            [ "$_i" -ge 25 ] && { t "storage: $SYS still busy after 5s"; break; }
            usleep 200000 2>/dev/null || sleep 1
        done
        case "$_dev" in /dev/loop*) losetup -d "$_dev" 2>/dev/null || true ;; esac
    fi
    for _l in $(img_loops); do
        losetup -d "$(loop_dev "$_l")" 2>/dev/null || true
    done
}

# 容器进程识别（KPW4 hostns 无 PID 命名空间，按 rootfs 设备号:inode 精确识别）
root_id() { stat -L -c %d:%i "$1/." 2>/dev/null; }
container_root_id() {
    _ip=$(cat "$W/pid" 2>/dev/null)
    [ -n "$_ip" ] && root_id "/proc/$_ip/root"
}
container_pids() { # [saved_root_id]
    _r=${1:-$(container_root_id)}
    [ "$_r" = "$(root_id /)" ] && _r=
    _devs=" "
    for _l in $(img_loops); do
        _d=$(cat "/sys/block/$_l/dev" 2>/dev/null)
        [ -n "$_d" ] && _devs="$_devs$(( ${_d%%:*} * 256 + ${_d##*:} )) "
    done
    [ -n "$_r" ] || [ "$_devs" != " " ] || return 0
    stat -L -c '%d %i %n' /proc/[0-9]*/root 2>/dev/null | awk -v devs="$_devs" -v r="$_r" '
        { split($3, a, "/"); if (index(devs, " " $1 " ") > 0 || (r != "" && ($1 ":" $2) == r)) print a[3] }' | sort -un
}
