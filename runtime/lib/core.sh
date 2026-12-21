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

# 在 zd_load_conf 之前捕获外部环境变量覆写（用于 CLI 临时开关 LOOP_KMOD=0|1）
if [ -z "${_ZD_LOOP_ENV_CAPTURED:-}" ]; then
    LOOP_KMOD_ENV=${LOOP_KMOD:-}
    LOOP_KMOD_DIRECT_ENV=${LOOP_KMOD_DIRECT:-}
    _ZD_LOOP_ENV_CAPTURED=1
fi

# KPW4 固定硬件常量（10 代 moonshine / rex）
KPW4_W=1072
KPW4_H=1448
KPW4_DPI=300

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

# 保证 /mnt/base-us 允许执行宿主二进制（部分固件 vfat 挂载带 noexec；关机阶段不触碰 /mnt/base-us）
if [ "${ZDROID_SHUTDOWN:-0}" != 1 ]; then
    case "$(stat -f -c %T /mnt/base-us 2>/dev/null || true)" in
        vfat|msdos|exfat) mount -o remount,exec /mnt/base-us 2>/dev/null || true ;;
    esac
fi

# 加载配置：默认 zdroid.conf -> 用户覆盖 user.conf
zd_load_conf() {
    [ -f "$ZD/config/zdroid.conf" ] && . "$ZD/config/zdroid.conf"
    [ -f "$USER_CONF" ] && . "$USER_CONF"
    # 兼容 MiniPanelActivity 写入的 KFB_SMOOTH=2/3/4
    case "${KFB_SMOOTH:-0}" in
        1) KFB_MODE=2; KFB_HOLD=0;  KFB_SETTLE=18; KFB_SCROLLWFM=0 ;;
        2) KFB_MODE=0; KFB_HOLD=0;  KFB_SETTLE=20; KFB_SCROLLWFM=0 ;;
        3) KFB_MODE=1; KFB_HOLD=0;  KFB_SETTLE=24; KFB_SCROLLWFM=0 ;;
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
    _cs_tmp="$_f.tmp.$$"
    grep -v "^${_k}=" "$_f" > "$_cs_tmp" 2>/dev/null || true
    [ $# -ge 3 ] && printf '%s=%s\n' "$_k" "$3" >> "$_cs_tmp" 2>/dev/null
    mv -f "$_cs_tmp" "$_f" 2>/dev/null || { rm -f "$_cs_tmp"; return 1; }
}

# 探测可用 FBInk 与中文字体（关机阶段不触碰 /mnt/us）
FBINK=
KFONT=
if [ "${ZDROID_SHUTDOWN:-0}" != 1 ]; then
    for _fb in "$ZD/bin/fbink" /mnt/us/koreader/fbink /mnt/us/libkh/bin/fbink; do
        if [ -x "$_fb" ] && "$_fb" -e >/dev/null 2>&1; then
            FBINK=$_fb
            break
        fi
    done
    for _kf in /usr/java/lib/fonts/STHeitiMedium.ttf /usr/java/lib/fonts/STSongMedium.ttf "$ZD/fonts/DroidSansFallback.ttf"; do
        [ -f "$_kf" ] && { KFONT=$_kf; break; }
    done
fi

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

# 字提示上方的阅读画。图和字先画进缓冲，再按整块高度在屏幕上上下居中，最后用 -s 刷一次。
# 第 3 参数为 1 时附带 -f 做黑白闪刷，用于首次切屏清掉上一页残影。
# --refresh 后面只能跟矩形，不能写 wfm=。任何一步失败就退回原来的只画字。
zd_splash_fb() { # text px [flash]
    _zdsa_art=$ZD/runtime/splash/reading.png
    _zdsa_gap=56
    _zdsa_ih=200
    _zdsa_fl=
    [ "${3:-0}" = 1 ] && _zdsa_fl=-f
    _zdsa_fit=$("$FBINK" -l -m -t "regular=$KFONT,px=$2,compute" "$1" 2>/dev/null) || _zdsa_fit=
    _zdsa_bh=$(printf '%s' "$_zdsa_fit" | sed -n 's/.*bbox_height=\([0-9]*\).*/\1/p')
    [ -n "$_zdsa_bh" ] || _zdsa_bh=$2
    _zdsa_y=$(( (KPW4_H - _zdsa_ih - _zdsa_gap - _zdsa_bh) / 2 ))
    [ "$_zdsa_y" -lt 0 ] && _zdsa_y=0
    _zdsa_top=$((_zdsa_y + _zdsa_ih + _zdsa_gap))
    if [ -f "$_zdsa_art" ] \
        && "$FBINK" -q -c --norefresh -g "file=$_zdsa_art,w=320,h=$_zdsa_ih,halign=center,y=$_zdsa_y" >/dev/null 2>&1 \
        && "$FBINK" -q --norefresh -m -t "regular=$KFONT,px=$2,top=$_zdsa_top" "$1" >/dev/null 2>&1 \
        && "$FBINK" -q $_zdsa_fl -s >/dev/null 2>&1; then
        return 0
    fi
    "$FBINK" -q -c $_zdsa_fl -m -M -t "regular=$KFONT,px=$2" "$1" >/dev/null 2>&1
}

zd_splash() { # text [px] [flash]
    if [ -x "$FBINK" ] && [ -n "$KFONT" ]; then
        zd_splash_fb "$1" "${2:-40}" "${3:-0}" && return 0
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
            zd_splash_fb "$1

$2

log: zdroid-kpw4/logs/start.log" 34 || true
        else
            eips -c >/dev/null 2>&1 || true
            eips 1 3 "ZDroid: $2" >/dev/null 2>&1 || true
        fi
        [ "$_i" -ge "$_s" ] && break
        sleep 5; _i=$((_i + 5))
    done
}

# 兼容不同 BusyBox timeout 语法（顶层一次探测并 export，避免每次子 shell 额外 fork）
if [ -z "${_ZD_TMO:-}" ]; then
    if timeout 5 true 2>/dev/null; then _ZD_TMO=new
    elif timeout -t 5 true 2>/dev/null; then _ZD_TMO=old
    else _ZD_TMO=none; fi
    export _ZD_TMO
fi

zd_timeout() { # sec cmd...
    _ts=$1; shift
    case "${_ZD_TMO:-none}" in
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
# 只用 _zd_pid。ash 没有 local，不能写看门狗的 _wd_pid，也不能用短名 _p。
zd_in() {
    _zd_pid=$(cat "$W/pid" 2>/dev/null)
    [ -n "$_zd_pid" ] && kill -0 "$_zd_pid" 2>/dev/null || return 1
    echo "chroot /proc/$_zd_pid/root"
}

adb_sh_t() { # sec cmd
    _adb_t=$1; shift
    _pref=$(zd_in) || return 1
    ( zd_art_stack
      zd_timeout "$_adb_t" $_pref /system/bin/sh -c "export PATH=/system/bin:/system/xbin ANDROID_DATA=/data ANDROID_ROOT=/system; $*" )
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
# 射频开着且 currentEssid 标明已连接时返回网络名。没连上或关着则为空。名字里的换行去掉，最长 32 字符。
wifi_ssid() {
    command -v lipc-hash-prop >/dev/null 2>&1 || return 0
    _we=$(lipc-hash-prop -n com.lab126.wifid currentEssid 2>/dev/null) || return 0
    printf '%s\n' "$_we" | grep -q 'connected = "yes"' || return 0
    printf '%s\n' "$_we" | sed -n 's/^[[:space:]]*essid = "\(.*\)"[[:space:]]*$/\1/p' | head -n 1 \
        | tr -d '\r\n' | cut -c1-32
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

# --- 系统盘 loop / vdloop 挂载与安全卸载（ext4 on vfat）---
_zd_conf_get() { # key default
    _cg_v=
    if [ -f "$ZD/config/zdroid.conf" ]; then
        _cg_v=$(sed -n "s/^$1=//p" "$ZD/config/zdroid.conf" 2>/dev/null | tail -n 1 \
            | sed 's/[[:space:]]*#.*//; s/^[[:space:]]*//; s/[[:space:]]*$//' | tr -d "\"'")
    fi
    echo "${_cg_v:-$2}"
}

_vd_log() {
    # stderr：vdloop_attach 通过 stdout 返回设备节点，绝不能污染 stdout
    t "vdloop: $*" >&2
    [ "${ZDROID_SHUTDOWN:-0}" != 1 ] && zd_slog "vdloop: $*"
    [ -d "$W" ] && printf '%s\n' "vdloop: $*" >> "$W/storage.msg" 2>/dev/null || true
}

# 优先级：环境变量 LOOP_KMOD > $ZD/state/loop-kmod（含熔断自动写 0）> config/zdroid.conf（默认 0）
vdloop_want() {
    if [ -n "${LOOP_KMOD_ENV:-}" ]; then
        echo "$LOOP_KMOD_ENV"
        return 0
    fi
    if [ -r "$ZD/state/loop-kmod" ]; then
        _vw_s=$(tr -cd '0-9' < "$ZD/state/loop-kmod" 2>/dev/null)
        case "$_vw_s" in
            0|1) echo "$_vw_s"; return 0 ;;
        esac
    fi
    _zd_conf_get LOOP_KMOD 0
}

vdloop_ko() {
    _vk_r=$(uname -r)
    _vk_v=$(uname -v)
    # 1. 优先匹配 uname-v 整行一致的固件套件 extra/<uname -r>/<set>/vdloop.ko
    for _vk_d in "$ZD/kmod/extra/$_vk_r"/*/; do
        [ -f "${_vk_d}vdloop.ko" ] || continue
        _vk_set=$(basename "$_vk_d")
        _vk_s="$ZD/kmod/$_vk_r/$_vk_set/uname-v"
        [ -f "$_vk_s" ] || _vk_s="${_vk_d}uname-v"
        if [ -f "$_vk_s" ]; then
            while IFS= read -r _vk_line || [ -n "$_vk_line" ]; do
                [ "$_vk_line" = "$_vk_v" ] && { echo "${_vk_d}vdloop.ko"; return 0; }
            done < "$_vk_s"
        fi
    done
    # 2. 兼容单文件手动放置 $ZD/kmod/extra/<uname -r>/vdloop.ko（4.1.15 modversions 由内核校验符号 CRC）
    [ -f "$ZD/kmod/extra/$_vk_r/vdloop.ko" ] && { echo "$ZD/kmod/extra/$_vk_r/vdloop.ko"; return 0; }
    return 1
}

vdloop_on() {
    [ "$(vdloop_want)" = 1 ] || return 1
    case "$(uname -r)" in 3.0.*|3.10.*|4.1.*) ;; *) return 1 ;; esac
    grep -q '^vdloop ' /proc/modules 2>/dev/null && return 0
    _vm_k=$(vdloop_ko) || { _vd_log "no module for $(uname -r) $(uname -v)"; return 1; }
    insmod "$_vm_k" 2>/dev/null || { _vd_log "insmod ${_vm_k#$ZD/} failed"; return 1; }
    _vd_log "loaded ${_vm_k#$ZD/}"
    return 0
}

# 将镜像绑定到空闲 /dev/loopdN；位于 /mnt/base-us 时按 LOOP_KMOD_DIRECT=1 尝试 Mode 2（直通底层分区，校验失败内核自动降级 Mode 1）
vdloop_attach() { # img
    _va_s=
    for _va_x in /sys/block/loopd[0-9]*; do
        [ -d "$_va_x" ] || continue
        [ "$(cat "$_va_x/loop/vd_mode" 2>/dev/null)" = 0 ] && { _va_s=$_va_x; break; }
    done
    [ -n "$_va_s" ] || { _vd_log "no free loopd device for $1"; return 1; }
    _va_d="/dev/${_va_s##*/}"
    if [ ! -b "$_va_d" ]; then
        _va_mm=$(cat "$_va_s/dev" 2>/dev/null)
        [ -n "$_va_mm" ] && mknod "$_va_d" b "${_va_mm%%:*}" "${_va_mm##*:}" 2>/dev/null || true
    fi
    [ -b "$_va_d" ] || { _vd_log "cannot create block node $_va_d"; return 1; }

    _va_lo=
    _va_dir=${LOOP_KMOD_DIRECT_ENV:-$(_zd_conf_get LOOP_KMOD_DIRECT 1)}
    case "$1" in
        "$SYS"/*) ;;
        /mnt/base-us/*)
            if [ "$_va_dir" = 1 ]; then
                _va_b=$(awk '$2 == "/mnt/base-us" {print $1}' /proc/mounts | tail -n 1)
                case "$_va_b" in
                    /dev/loop/[0-9]*) _va_b="loop${_va_b##*/}" ;;
                    /dev/loop[0-9]*)  _va_b="${_va_b##*/}" ;;
                    *) _va_b= ;;
                esac
                if [ -n "$_va_b" ]; then
                    _va_bk=$(cat "/sys/block/$_va_b/loop/backing_file" 2>/dev/null)
                    _va_of=$(cat "/sys/block/$_va_b/loop/offset" 2>/dev/null)
                    [ -b "$_va_bk" ] && [ -n "$_va_of" ] && _va_lo="$_va_bk $_va_of"
                fi
            fi ;;
    esac
    if ! echo "$1${_va_lo:+ $_va_lo}" > "$_va_s/loop/vd_attach" 2>/dev/null; then
        _vd_log "attach $1 failed: $(dmesg 2>/dev/null | grep vdloop | tail -n 1)"
        return 1
    fi
    echo "$_va_d"
}

vdloop_mount() { # img dir opts_turbo opts_safe
    [ "$1" = "$SYSTEM_IMG" ] || return 1
    # 诊断在 Kindle 界面还开着时挂系统盘：禁止 Mode 2 直通同一块 eMMC，改走下面的普通 loop
    [ "${ZD_VDLOOP_SKIP:-0}" = 1 ] && return 1
    [ "$(vdloop_want)" = 1 ] || return 1

    # 连续 2 次以 vdloop 启动均未到达 sys.boot_completed=1：自动熔断关闭并退回标准 loop
    _vm_p=0
    if [ -r "$ZD/state/loop-kmod.pending" ]; then
        _vm_p=$(tr -cd '0-9' < "$ZD/state/loop-kmod.pending" 2>/dev/null || true)
        _vm_p=${_vm_p:-0}
    fi
    if [ "$_vm_p" -ge 2 ] 2>/dev/null; then
        mkdir -p "$ZD/state" 2>/dev/null || true
        echo 0 > "$ZD/state/loop-kmod" 2>/dev/null || true
        rm -f "$ZD/state/loop-kmod.pending" 2>/dev/null || true
        _vd_log "$_vm_p starts in a row did not finish booting, auto-disabled (state/loop-kmod=0)"
        return 1
    fi

    vdloop_on || return 1
    _vm_d=$(vdloop_attach "$1") || return 1
    _vm_s="/sys/block/${_vm_d##*/}"

    for _vm_o in "$3" "$4" ""; do
        if { [ -n "$_vm_o" ] && mount -t ext4 -o "$_vm_o" "$_vm_d" "$2" 2>/dev/null; } \
           || { [ -z "$_vm_o" ] && mount -t ext4 "$_vm_d" "$2" 2>/dev/null; }; then
            _vm_mode=$(cat "$_vm_s/loop/vd_mode" 2>/dev/null || echo "?")
            _vm_ext=$(cut -d' ' -f1 "$_vm_s/loop/vd_extents" 2>/dev/null || echo "?")
            _vd_log "mounted $2 via ${_vm_d##*/} (mode ${_vm_mode}, ${_vm_ext} extents, opts=${_vm_o:-default})"
            return 0
        fi
    done

    losetup -d "$_vm_d" 2>/dev/null || true
    _vd_log "mount of $1 via $_vm_d failed, falling back to standard loop"
    return 1
}

# 只在冷启动真正拉起容器后记一次。挂载失败、诊断、安装、容器已在跑都不计数。
# 进到 sys.boot_completed 后由 weread_after_boot 清掉；连续两次没清掉，下次 vdloop_mount 自动关。
vdloop_arm_boot() {
    [ "${ZD_VDLOOP_TRACK:-0}" = 1 ] || return 0
    _ab_dev=$(awk -v m="$SYS" '$2 == m {print $1}' /proc/mounts | tail -n 1)
    case "$_ab_dev" in
        /dev/loopd*) ;;
        *) return 0 ;;
    esac
    _ab_p=0
    if [ -r "$ZD/state/loop-kmod.pending" ]; then
        _ab_p=$(tr -cd '0-9' < "$ZD/state/loop-kmod.pending" 2>/dev/null || true)
        _ab_p=${_ab_p:-0}
    fi
    mkdir -p "$ZD/state" 2>/dev/null || true
    echo $((_ab_p + 1)) > "$ZD/state/loop-kmod.pending" 2>/dev/null || true
}

img_loops() {
    for _b in /sys/block/loop*/loop/backing_file; do
        case "$(cat "$_b" 2>/dev/null || true)" in
            *zdroid-kpw4-sys.img) _d=${_b%/loop/backing_file}; echo "${_d##*/}" ;;
        esac
    done
}
loop_dev() {
    case "$1" in
        loopd*) echo "/dev/$1" ;;
        *)
            _n=${1#loop}
            [ -b "/dev/loop$_n" ] && echo "/dev/loop$_n" || echo "/dev/loop/$_n" ;;
    esac
}

storage_mount() {
    [ -f "$SYSTEM_IMG" ] || return 1
    grep -q " $SYS " /proc/mounts 2>/dev/null && return 0
    mkdir -p "$SYS" "$ZD/logs" 2>/dev/null || true

    # 绝不双挂同一个 ext4 镜像：先尝试解绑残留 loop / loopd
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
    if vdloop_mount "$SYSTEM_IMG" "$SYS" "$_opts_turbo" "$_opts_safe" \
       || mount -t ext4 -o "loop,$_opts_turbo" "$SYSTEM_IMG" "$SYS" 2>/dev/null \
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
    _di=0
    while [ -n "$(img_loops)" ] && [ "$_di" -lt 5 ]; do
        for _l in $(img_loops); do
            losetup -d "$(loop_dev "$_l")" 2>/dev/null || true
        done
        [ -z "$(img_loops)" ] && break
        _di=$((_di + 1))
        usleep 200000 2>/dev/null || sleep 1
    done
    # Mode 2 绕过了 vfat 页缓存。卸掉之后把缓存丢掉，避免 Kindle 框架读到系统盘文件的旧页。
    case "$_dev" in
        /dev/loopd*)
            sync 2>/dev/null || true
            echo 3 > /proc/sys/vm/drop_caches 2>/dev/null || true
            t "storage: dropped page cache after vdloop detach" ;;
    esac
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
        if [ -n "$_d" ]; then
            _ma=${_d%%:*}; _mi=${_d##*:}
            _devs="$_devs$(( (_ma << 8) | (_mi & 255) | ((_mi & ~255) << 12) )) "
        fi
    done
    [ -n "$_r" ] || [ "$_devs" != " " ] || return 0
    stat -L -c '%d %i %n' /proc/[0-9]*/root 2>/dev/null | awk -v devs="$_devs" -v r="$_r" '
        { split($3, a, "/"); if (index(devs, " " $1 " ") > 0 || (r != "" && ($1 ":" $2) == r)) print a[3] }' | sort -un
}
