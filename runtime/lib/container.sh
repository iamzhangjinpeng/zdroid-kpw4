# SPDX-License-Identifier: GPL-3.0-or-later
# ZDroid KPW4 — 容器构建、显示桥 (veradroid-epd)、触摸前端 (veradroid-input) 与 hostnet

# --- 1. 显示桥准备与启动 ---
display_prepare() {
    rm -rf "$X"
    mkdir -p "$X/ctl" "$X/home"

    # KPW4 逻辑尺寸（90/270 时交换宽高）
    case "${KFB_ROTATE:-0}" in
        90|270) echo "$KPW4_H $KPW4_W Kindle Paperwhite 4" > "$X/info" ;;
        *)      echo "$KPW4_W $KPW4_H Kindle Paperwhite 4" > "$X/info" ;;
    esac
    echo "pw4" > "$X/model"

    # 更新容器内 libvdshim.so 与 hwcomposer.kindle.so
    if [ -f "$ZD/bin/libvdshim.so" ] && [ -f "$R/system/lib/libvdshim.so" ] && ! cmp -s "$ZD/bin/libvdshim.so" "$R/system/lib/libvdshim.so"; then
        cp "$ZD/bin/libvdshim.so" "$R/system/lib/libvdshim.so.new" && chmod 644 "$R/system/lib/libvdshim.so.new" \
            && mv -f "$R/system/lib/libvdshim.so.new" "$R/system/lib/libvdshim.so" || rm -f "$R/system/lib/libvdshim.so.new"
    fi
    case "${KFB_FASTIO:-1}" in
        0) rm -f "$X/fastio" ;;
        2) echo 2 > "$X/fastio" ;;
        *) echo 1 > "$X/fastio" ;;
    esac

    if [ -f "$ZD/bin/hwcomposer.kindle.so" ] && [ -d "$R/system/lib/hw" ] && ! cmp -s "$ZD/bin/hwcomposer.kindle.so" "$R/system/lib/hw/hwcomposer.kindle.so"; then
        cp "$ZD/bin/hwcomposer.kindle.so" "$R/system/lib/hw/hwcomposer.kindle.so.new" && chmod 644 "$R/system/lib/hw/hwcomposer.kindle.so.new" \
            && mv -f "$R/system/lib/hw/hwcomposer.kindle.so.new" "$R/system/lib/hw/hwcomposer.kindle.so" || rm -f "$R/system/lib/hw/hwcomposer.kindle.so.new"
    fi
    if [ "${KFB_HWC:-1}" = 1 ] && [ -f "$R/system/lib/hw/hwcomposer.kindle.so" ]; then
        rm -f "$X/hwc.off"
    else
        touch "$X/hwc.off"
    fi
    case "${KFB_HZ:-30}" in
        60|30|20|15|12) echo "${KFB_HZ:-30}" > "$X/hz" ;;
        *) echo 30 > "$X/hz" ;;
    esac
    _dim=${KFB_DIM:-20}
    echo $((_dim * 255 / 100)) > "$X/hwc.dim"
    # 单页模式仅在 hwcomposer.kindle 启用时开启，避免无 HWC 时软件 GLES 半帧斜线花屏
    if [ "${KFB_HWC:-1}" = 1 ] && [ "${KFB_ONEPAGE:-1}" = 1 ] && [ ! -e "$X/hwc.off" ]; then touch "$X/onepage"; else rm -f "$X/onepage"; fi
    [ "${KFB_RGB565:-1}" = 1 ] && touch "$X/rgb565" || rm -f "$X/rgb565"
    if [ "${KFB_HWC:-1}" = 1 ] && [ "${KFB_Y8:-1}" = 1 ] && [ ! -e "$X/hwc.off" ]; then
        touch "$X/y8"
        : > "$X/fb.y8"
        chown 1000:1000 "$X/fb.y8" 2>/dev/null || true
        chmod 0660 "$X/fb.y8" 2>/dev/null || true
    else
        rm -f "$X/y8"
    fi

    chown 0:0 "$X" "$X/ctl" 2>/dev/null || true
    chmod 0755 "$X" "$X/ctl"
    : > "$X/page"; chown 1000:1000 "$X/page" 2>/dev/null || true; chmod 0644 "$X/page"
    : > "$X/fb2";  chown 1000:1000 "$X/fb2"  2>/dev/null || true; chmod 0660 "$X/fb2"
    chmod 0644 "$X/info" "$X/model" "$X/hz" "$X/hwc.dim" "$X/onepage" "$X/rgb565" "$X/y8" "$X/fastio" 2>/dev/null || true
    kfb_home_chown
}

kfb_home_chown() {
    _u=$(awk '$1 == "com.zdroid.home" {print $2; exit}' "$SYS/data/system/packages.list" 2>/dev/null)
    case "$_u" in ''|*[!0-9]*) return 0 ;; esac
    mkdir -p "$X/home" 2>/dev/null || true
    chown "$_u:0" "$X/home" 2>/dev/null || true
    chmod 0700 "$X/home" 2>/dev/null || true
    [ -f "$X/fg" ] || : > "$X/fg"
    chown "$_u:0" "$X/fg" 2>/dev/null || true
    chmod 0644 "$X/fg" 2>/dev/null || true
    # 收紧命令 FIFO 仅允许 ZDroidHome（及宿主 root）写入，防止其他侧载 App 越权调用宿主命令
    if [ -p "$X/ctl/cmd" ]; then
        chown "$_u:0" "$X/ctl/cmd" 2>/dev/null || true
        chmod 0600 "$X/ctl/cmd" 2>/dev/null || true
    fi
}

settings_publish() {
    _pub_tmp="$X/settings.tmp.$$"
    {
        echo "SINGLE_APP=${WEREAD_PKG:-com.tencent.weread.eink}"
        echo "KFB_SMOOTH=${KFB_SMOOTH:-0}"
        echo "KFB_MODE=${KFB_MODE:-0}"
        echo "KFB_HOLD=${KFB_HOLD:-0}"
        echo "KFB_SETTLE=${KFB_SETTLE:-18}"
        echo "KFB_CONTRAST=${KFB_CONTRAST:-1.35}"
        echo "KFB_DITHER=0"
        echo "KFB_FLASH=${KFB_FLASH:-10}"
        echo "KFB_INVERT=${KFB_INVERT:-0}"
        echo "KFB_LIGHTF=${KFB_LIGHTF:-0}"
        echo "KFB_DARKEN=${KFB_DARKEN:-0}"
        echo "KFB_ROTATE=${KFB_ROTATE:-0}"
        echo "KFB_AUTO_ROTATE=0"
        echo "KFB_ANIM_MODE=${KFB_ANIM_MODE:-0}"
        echo "KFB_SCROLLDELAY=${KFB_SCROLLDELAY:-450}"
        echo "KFB_SCROLLSTYLE=${KFB_SCROLLSTYLE:-1}"
        echo "KFB_SCROLLWFM=${KFB_SCROLLWFM:-0}"
        echo "ACCEL_HW=0"
        echo "PAGE_KEYS_HW=0"
        echo "KINDLE_UI=${KINDLE_UI:-freeze}"
        echo "RETURN_MODE=${RETURN_MODE:-freeze}"
    } > "$_pub_tmp" && mv -f "$_pub_tmp" "$X/settings" || rm -f "$_pub_tmp"

    # 发布微信读书框架级 OEC 优化表（/dev/kfb/appoec），AOSP 框架层直接生效
    if [ -n "${WEREAD_OEC:-}" ]; then
        _ot="$X/appoec.tmp.$$"
        printf '%s %s\n' "${WEREAD_PKG:-com.tencent.weread.eink}" "$WEREAD_OEC" > "$_ot" \
            && chmod 644 "$_ot" && mv -f "$_ot" "$X/appoec" || rm -f "$_ot"
    else
        rm -f "$X/appoec"
    fi
}

display_start() {
    [ -x "$ZD/bin/veradroid-epd" ] || { t "display: veradroid-epd missing"; return 1; }
    # KPW4 保持 fb0/rotate=0（与触摸坐标系对齐）
    if [ -r /sys/class/graphics/fb0/rotate ]; then
        _fr=$(cat /sys/class/graphics/fb0/rotate 2>/dev/null | tr -dc '0-9')
        [ ! -f "$W/fb0.rotate.orig" ] && [ -n "$_fr" ] && echo "$_fr" > "$W/fb0.rotate.orig"
        [ "$_fr" = 2 ] && echo 0 > /sys/class/graphics/fb0/rotate 2>/dev/null || true
    fi
    : > "$W/epd.log"
    _rot=
    [ "${KFB_ROTATE:-0}" != 0 ] && _rot="--rotate ${KFB_ROTATE}"
    "$ZD/bin/veradroid-epd" run "$X/fb" "$X/epd.fifo" "$X/ctl" \
        --w "$KPW4_W" --h "$KPW4_H" \
        --contrast "${KFB_CONTRAST:-1.35}" \
        --dither 0 \
        --flash "${KFB_FLASH:-10}" \
        --invert "${KFB_INVERT:-0}" \
        --lightf "${KFB_LIGHTF:-0}" \
        --darken "${KFB_DARKEN:-0}" \
        --y8 "${KFB_Y8:-1}" \
        --mode "${KFB_MODE:-0}" \
        --settle "${KFB_SETTLE:-18}" \
        --hold "${KFB_HOLD:-0}" \
        --flip-input 2000 \
        --anim-mode "${KFB_ANIM_MODE:-0}" \
        --scroll-delay "${KFB_SCROLLDELAY:-450}" \
        --scroll-style "${KFB_SCROLLSTYLE:-1}" \
        --scroll-a2 "${KFB_SCROLLWFM:-0}" \
        $_rot >>"$W/epd.log" 2>&1 &
    _epd_pid=$!
    echo "$_epd_pid" > "$W/epd.pid"
    # 兼容 BusyBox/util-linux renice 语法，提高显示桥优先级避免单核上被微信读书 GC/重绘饿死
    renice -n -10 -p "$_epd_pid" >/dev/null 2>&1 || renice -10 "$_epd_pid" >/dev/null 2>&1 || true
    echo "${KFB_ROTATE:-0}" > "$W/rotate"
    usleep 400000 2>/dev/null || sleep 1
    if ! alive "$W/epd.pid"; then
        t "display: veradroid-epd exited immediately"
        rm -f "$W/epd.pid" "$W/rotate"
        return 1
    fi
    t "display: veradroid-epd pid $(cat "$W/epd.pid")"
}

display_stop() {
    if alive "$W/epd.pid"; then
        _dp=$(cat "$W/epd.pid")
        kill "$_dp" 2>/dev/null || true
        _di=0
        while [ "$_di" -lt 6 ] && kill -0 "$_dp" 2>/dev/null; do
            usleep 100000 2>/dev/null || sleep 1
            _di=$((_di + 1))
        done
        kill -9 "$_dp" 2>/dev/null || true
    fi
    rm -f "$W/epd.pid" "$W/rotate"
}

# --- 2. 触摸前端 (veradroid-input) ---
gestures_write() {
    _cs=""
    for _c in TL:tl TR:tr BL:bl BR:br; do
        _k=${_c%%:*}; _v=${_c#*:}
        eval "_a=\${G_${_k}:-none}"
        [ -n "$_a" ] && [ "$_a" != none ] && _cs="${_cs:+$_cs,}$_v"
    done
    [ -n "$_cs" ] || _cs=none
    _gs_tmp="$W/gestures.tmp.$$"
    {
        echo "G_EDGE_BACK=${G_EDGE_BACK:-0}"
        echo "G_EDGE_PANEL=${G_EDGE_PANEL:-1}"
        echo "G_TWO_TAP=${G_TWO_TAP:-0}"
        echo "G_TWO_LONG=${G_TWO_LONG:-0}"
        echo "G_TWO_BACK=${G_TWO_BACK:-0}"
        echo "G_TWO_SLIDE=${G_TWO_SLIDE:-0}"
        echo "G_EDGE_SENS=1"
        echo "G_EDGE_THIRDS=0"
        echo "G_BACK_EXCLUDE=${WEREAD_PKG:-com.tencent.weread.eink}"
        echo "G_CORNERS=$_cs"
        echo "BOOST_MS=${BOOST_MS:-550}"
        echo "BOOST_KHZ=${BOOST_KHZ:-0}"
        echo "SCROLL_PX=20"
        echo "PASS_PX=12"
        echo "FAST_DRAG=1"
        echo "ROTATE=${KFB_ROTATE:-0}"
    } > "$_gs_tmp" && mv -f "$_gs_tmp" "$W/gestures" || rm -f "$_gs_tmp"
}

_input_sysname() {
    for _d in /sys/class/input/input*; do
        [ "$(cat "$_d/name" 2>/dev/null)" = "$1" ] && { ls "$_d" | grep '^event' | head -n 1; return 0; }
    done
    return 1
}

input_start() {
    _real=$(awk '/^N: Name=/ { m = ($0 ~ /cyttsp|goodix|fts_ts|touch|focal|elan/) }
        m && /^H: Handlers=/ { for (i = 1; i <= NF; i++) if (match($i, /event[0-9]+$/)) { print "/dev/input/" substr($i, RSTART); exit } }' /proc/bus/input/devices)
    [ -n "$_real" ] || { t "input: no KPW4 touchscreen found"; return 1; }

    chmod 666 /dev/uinput /dev/input/uinput 2>/dev/null || true
    gestures_write
    : > "$W/input.log"
    _cpf=
    [ -w /sys/devices/system/cpu/cpu0/cpufreq/scaling_min_freq ] && _cpf="--cpufreq /sys/devices/system/cpu/cpu0/cpufreq"
    _rot=
    [ "${KFB_ROTATE:-0}" != 0 ] && _rot="--rotate ${KFB_ROTATE}"

    "$ZD/bin/veradroid-input" "$_real" "$W/input.log" "$ZD/runtime/zdroid-action.sh" \
        --w "$KPW4_W" --h "$KPW4_H" \
        --edge 120 --window "${G_WINDOW:-0}" --edge-hold 260 --edge-swipe 80 \
        --edge-back "${G_EDGE_BACK:-0}" --corner-ms 2000 \
        --flag "$W/nogestures" --inject "$W/inject" --gconf "$W/gestures" \
        --fg "$X/fg" --epd-fifo "$X/epd.fifo" \
        --touch-stamp "$X/lasttouch" --touch-ts "$X/touch_ts" \
        --rt 5 $_cpf $_rot >"$W/input.err" 2>&1 &
    echo $! > "$W/input.pid"

    _i=0; _vt=; _vk=
    while [ "$_i" -lt 20 ]; do
        _vt=$(_input_sysname veradroid-touch || true)
        _vk=$(_input_sysname veradroid-keys || true)
        [ -n "$_vt" ] && [ -n "$_vk" ] && break
        usleep 200000 2>/dev/null || sleep 1
        _i=$((_i + 1))
    done

    if [ -z "$_vt" ]; then
        t "input: virtual touch unavailable, falling back to raw $_real"
        input_stop
        KFB_TOUCH=$_real; KFB_KEYS_VIRT=
        chmod 666 "$KFB_TOUCH" 2>/dev/null || true
        return 0
    fi

    KFB_TOUCH="/dev/input/$_vt"
    KFB_KEYS_VIRT=
    [ -n "$_vk" ] && KFB_KEYS_VIRT="/dev/input/$_vk"
    for _n in $_vt $_vk; do
        [ -n "$_n" ] || continue
        [ -e "/dev/input/$_n" ] && continue
        _dev=$(cat "/sys/class/input/$_n/dev" 2>/dev/null)
        [ -n "$_dev" ] && mknod "/dev/input/$_n" c "${_dev%%:*}" "${_dev#*:}" 2>/dev/null || true
    done
    chmod 666 "$KFB_TOUCH" ${KFB_KEYS_VIRT:+"$KFB_KEYS_VIRT"} 2>/dev/null || true
    t "input: $_real -> $KFB_TOUCH (0ms window, boost=${BOOST_MS:-550}ms)"
}

input_release() { alive "$W/input.pid" && kill -USR1 "$(cat "$W/input.pid")" 2>/dev/null || true; }
input_grab()    { alive "$W/input.pid" && kill -USR2 "$(cat "$W/input.pid")" 2>/dev/null || true; }
input_reset()   { [ -p "$W/inject" ] && alive "$W/input.pid" && echo "reset ${1:-host}" 1<>"$W/inject" 2>/dev/null || true; }
input_stop() {
    if alive "$W/input.pid"; then
        _ip=$(cat "$W/input.pid")
        kill "$_ip" 2>/dev/null || true
        _ii=0
        while [ "$_ii" -lt 6 ] && kill -0 "$_ip" 2>/dev/null; do
            usleep 100000 2>/dev/null || sleep 1
            _ii=$((_ii + 1))
        done
        kill -9 "$_ip" 2>/dev/null || true
    fi
    rm -f "$W/input.pid"
}

# --- 3. hostnet（KPW4 无 tun，共用 Kindle Wi-Fi）---
hostnet_write() {
    _dev=$(ip route 2>/dev/null | awk '$1 == "default" { for (i = 1; i < NF; i++) if ($i == "dev") { print $(i + 1); exit } }')
    _gw=$(ip route 2>/dev/null | awk '$1 == "default" { for (i = 1; i < NF; i++) if ($i == "via") { print $(i + 1); exit } }')
    [ -n "$_dev" ] || _dev=wlan0
    _addr=$(ip -4 addr show dev "$_dev" 2>/dev/null | awk '$1 == "inet" {print $2; exit}')
    {
        echo "iface=$_dev"
        [ -n "$_addr" ] && echo "addr=$_addr"
        [ -n "$_gw" ] && echo "gw=$_gw"
        for _d in ${ANDROID_DNS:-223.5.5.5 223.6.6.6}; do echo "dns=$_d"; done
        sed -n 's/^nameserver[[:space:]]*\([0-9]\{1,3\}\.[0-9]\{1,3\}\.[0-9]\{1,3\}\.[0-9]\{1,3\}\)[[:space:]]*$/dns=\1/p' "$(readlink -f /etc/resolv.conf)" 2>/dev/null
    } > "$X/hostnet"
    chmod 644 "$X/hostnet"
}

netd_hostnet_fix() {
    [ -f "$ZD/bin/netd-hostnet" ] && [ -f "$R/system/bin/netd" ] || return 0
    cmp -s "$ZD/bin/netd-hostnet" "$R/system/bin/netd" && return 0
    cp "$ZD/bin/netd-hostnet" "$R/system/bin/netd.new" && chmod 755 "$R/system/bin/netd.new" \
        && mv -f "$R/system/bin/netd.new" "$R/system/bin/netd" && t "net: installed fixed netd-hostnet" || rm -f "$R/system/bin/netd.new"
}

# --- 4. AlarmManager 热修（解决 7.1 无 CAP_WAKE_ALARM 导致时钟停走）---
ALARMFIX_LIB=system/lib/libandroid_servers.so
ALARMFIX_TAB=154856; ALARMFIX_TAB_OLD=080000000000000009000000070000000100000000000000; ALARMFIX_TAB_NEW=000000000000000007000000070000000100000000000000
ALARMFIX_EPW=52736;  ALARMFIX_EPW_OLD=c2f20005; ALARMFIX_EPW_NEW=aff30080

_af_hex() { dd if="$1" bs=1 skip="$2" count="$3" 2>/dev/null | od -An -v -tx1 | tr -d ' \n'; }
_af_put() { printf "$(awk -v s="$3" 'BEGIN{h="0123456789abcdef";s=tolower(s);for(i=1;i<=length(s);i+=2){v=(index(h,substr(s,i,1))-1)*16+index(h,substr(s,i+1,1))-1;printf "\\%03o",v}}')" | dd of="$1" bs=1 seek="$2" conv=notrunc 2>/dev/null; }

alarmfix_prepare() {
    rm -rf "$W/alarmfix"
    _src="$R/$ALARMFIX_LIB"; [ -f "$_src" ] || return 0
    [ "$(_af_hex "$_src" $ALARMFIX_TAB 24)" = "$ALARMFIX_TAB_OLD" ] && [ "$(_af_hex "$_src" $ALARMFIX_EPW 4)" = "$ALARMFIX_EPW_OLD" ] || return 0
    mkdir -p "$W/alarmfix" && cp "$_src" "$W/alarmfix/lib.so" || return 0
    _af_put "$W/alarmfix/lib.so" $ALARMFIX_TAB "$ALARMFIX_TAB_NEW"
    _af_put "$W/alarmfix/lib.so" $ALARMFIX_EPW "$ALARMFIX_EPW_NEW"
    chmod 644 "$W/alarmfix/lib.so"
}

# --- 4b. EventHub EPOLLWAKEUP 热修（对齐上游 Mini 0.4.123 epwfix，防冻结后输入设备唤醒源阻断深度休眠）---
EPWFIX_LIB=system/lib/libinputflinger.so
EPWFIX_OFFS="125594 125738"
EPWFIX_OLD=01214246c2f2000143f9cf0a96f86101002808bf
EPWFIX_NEW=01214246aff3008043f9cf0a96f86101002808bf

epwfix_prepare() {
    rm -rf "$W/epwfix"
    [ "${EPW_FIX:-1}" = 0 ] && return 0
    _ew_src="$R/$EPWFIX_LIB"; [ -f "$_ew_src" ] || return 0
    _ew_off=
    for _ew_o in $EPWFIX_OFFS; do
        [ "$(_af_hex "$_ew_src" "$_ew_o" 20)" = "$EPWFIX_OLD" ] && { _ew_off=$_ew_o; break; }
    done
    [ -n "$_ew_off" ] || { t "epwfix: pattern not matched (already patched or different image)"; return 0; }
    mkdir -p "$W/epwfix" && cp "$_ew_src" "$W/epwfix/lib.so" || { rm -rf "$W/epwfix"; return 0; }
    _af_put "$W/epwfix/lib.so" "$_ew_off" "$EPWFIX_NEW"
    if [ "$(_af_hex "$W/epwfix/lib.so" "$_ew_off" 20)" = "$EPWFIX_NEW" ] \
       && [ "$(wc -c < "$W/epwfix/lib.so" 2>/dev/null)" = "$(wc -c < "$_ew_src" 2>/dev/null)" ]; then
        chmod 644 "$W/epwfix/lib.so"
        echo "$_ew_off" > "$W/epwfix/off"
        t "epwfix: patched libinputflinger.so copy (cleared EPOLLWAKEUP, off=$_ew_off)"
    else
        rm -rf "$W/epwfix"
        t "epwfix: patch verify failed, left EventHub unmodified"
    fi
    return 0
}

# --- 5. 启动容器（unshare -m + pivot_init）---
container_start() {
    echo 0 > /proc/self/oom_score_adj 2>/dev/null || true
    # 防 vold fstrim 崩溃触发删除用户数据
    [ -d "$SYS/data/system" ] && { touch "$SYS/data/system/last-fstrim" 2>/dev/null; chown 1000:1000 "$SYS/data/system/last-fstrim" 2>/dev/null || true; }
    # 确保 installd 目录就位
    mkdir -p "$SYS/data/misc/profiles/cur/0" "$SYS/data/misc/profiles/ref" "$SYS/data/data" "$SYS/data/app" "$SYS/data/dalvik-cache" "$SYS/data/local/tmp" 2>/dev/null || true
    chown 1000:1000 "$SYS/data/misc/profiles" "$SYS/data/misc/profiles/cur" "$SYS/data/misc/profiles/cur/0" "$SYS/data/misc/profiles/ref" 2>/dev/null || true
    chmod 0771 "$SYS/data/misc/profiles" "$SYS/data/misc/profiles/cur" "$SYS/data/misc/profiles/cur/0" "$SYS/data/misc/profiles/ref" "$SYS/data/data" "$SYS/data/app" 2>/dev/null || true

    echo "androidboot.hardware=kindle androidboot.zygote=zygote32 androidboot.vdhostnet=1" > "$W/cmdline"
    alarmfix_prepare
    epwfix_prepare
    weread_hosts_prepare
    netd_hostnet_fix
    hostnet_write

    mkdir -p "$FZ"
    echo THAWED > "$FZ/state"

    setsid unshare -m sh "$ZD/runtime/zdroid-start.sh" --in-chroot "$KFB_TOUCH" "$KFB_KEYS_VIRT" </dev/null >>"$LOG" 2>&1 &
    _p=$!
    echo "$_p" > "$W/pid"
    t "container: started (mount-ns + hostnet, init=$_p)"
}

# 容器内部挂载初始化（在 unshare -m 内执行，随后 exec pivot_init）
container_run_in_ns() {
    _touch=$1; _keys=$2
    mount --make-rprivate / 2>/dev/null || true
    mount --bind "$R" "$R" || exit 1
    mount -o remount,ro,bind "$R" 2>/dev/null || true

    [ -d "$R/acct" ] && mount -t tmpfs -o rw,size=64k tmpfs "$R/acct" 2>/dev/null || true
    mount -t tmpfs -o nosuid,mode=755 tmpfs "$R/dev" || exit 1
    for _n in null zero full tty random urandom kmsg fuse; do
        [ -e "/dev/$_n" ] && touch "$R/dev/$_n" && mount --bind "/dev/$_n" "$R/dev/$_n"
    done

    # 绑定 /dev/vndbinder -> 容器 /dev/binder
    [ -c /dev/vndbinder ] || { echo "zdroid: missing /dev/vndbinder" >&2; exit 1; }
    chmod 666 /dev/vndbinder 2>/dev/null || true
    touch "$R/dev/binder" && mount --bind /dev/vndbinder "$R/dev/binder" && chmod 666 "$R/dev/binder"
    touch "$R/dev/vdchroot"

    mkdir -p "$R/dev/socket" "$R/dev/input" "$R/dev/kfb" "$R/dev/pts" "$R/dev/__properties__" "$R/dev/vdshm"
    chmod 1777 "$R/dev/vdshm"

    for _d in "$_touch" "$_keys"; do [ -c "$_d" ] && chmod 666 "$_d" 2>/dev/null || true; done
    [ -n "$_touch" ] && { touch "$R/dev/input/event0"; mount --bind "$_touch" "$R/dev/input/event0"; }
    [ -n "$_keys" ]  && { touch "$R/dev/input/event1"; mount --bind "$_keys"  "$R/dev/input/event1"; }

    mount --bind "$X" "$R/dev/kfb"
    [ -e /dev/fb0 ] && { touch "$R/dev/fb0"; mount --bind /dev/fb0 "$R/dev/fb0"; }
    mount -t devpts -o mode=620,ptmxmode=666,newinstance devpts "$R/dev/pts" && ln -s pts/ptmx "$R/dev/ptmx"

    mount -t proc proc "$R/proc" || exit 1
    [ -f "$W/cmdline" ] && mount --bind "$W/cmdline" "$R/proc/cmdline"
    mount --rbind "$R/proc/sys" "$R/proc/sys" && mount -o remount,ro,bind "$R/proc/sys"
    for _f in sysrq-trigger cpu/alignment; do
        [ -e "$R/proc/$_f" ] && mount --bind "$R/proc/$_f" "$R/proc/$_f" && mount -o remount,ro,bind "$R/proc/$_f"
    done

    mount -t sysfs -o ro sysfs "$R/sys" || exit 1
    for _d in sys/fs/selinux sys/fs/bpf sys/fs/pstore sys/kernel/tracing; do
        [ -d "$R/$_d" ] && mount -t tmpfs -o ro,size=4k tmpfs "$R/$_d"
    done
    if [ -d "$R/sys/kernel/debug" ] && mount -t tmpfs -o rw,size=4k tmpfs "$R/sys/kernel/debug"; then
        if [ ! -e /proc/wakelocks ]; then
            printf 'name\tactive_count\tevent_count\twakeup_count\texpire_count\tactive_since\ttotal_time\tmax_time\tlast_change\tprevent_suspend_time\nzdroid\t1\t0\t0\t0\t0\t1\t0\t0\t0\n' \
                > "$R/sys/kernel/debug/wakeup_sources" 2>/dev/null && chmod 444 "$R/sys/kernel/debug/wakeup_sources" 2>/dev/null || true
        fi
        mount -t tmpfs -o remount,ro,size=4k tmpfs "$R/sys/kernel/debug" 2>/dev/null || mount -o remount,ro "$R/sys/kernel/debug" 2>/dev/null || true
    fi

    # 挂载 /data 与 /storage/emulated/0（跳过 FUSE sdcard 守护进程，直接 bind）
    mkdir -p "$SYS/data"
    mount --bind "$SYS/data" "$R/data" && mount -o remount,bind,nosuid,nodev,noatime "$R/data"
    mkdir -p "$R/data/cache" "$R/data/media/0/Books" "$R/data/media/0/WeRead" "$R/data/media/0/Download" "$R/data/local/tmp"
    chmod 777 "$R/data/media" "$R/data/media/0" "$R/data/media/0/Books" "$R/data/media/0/WeRead" "$R/data/media/0/Download" "$R/data/local/tmp" 2>/dev/null || true
    # Kindle 自带字体只读透传（微信读书可直接选宋体/黑体/楷体/Bookerly）
    mkdir -p "$R/data/media/0/KindleFonts"
    [ -d /usr/java/lib/fonts ] && mount --bind /usr/java/lib/fonts "$R/data/media/0/KindleFonts" && mount -o remount,ro,bind "$R/data/media/0/KindleFonts" 2>/dev/null || true
    umount -l "$R/storage/emulated" 2>/dev/null || true
    mkdir -p "$R/storage/emulated/0"
    mount --bind "$R/data/media/0" "$R/storage/emulated/0"

    # 容器内微信读书 xlog 等日志目录挂 tmpfs
    weread_mount_tmpfs_in_ns "$R/data/data/${WEREAD_PKG:-com.tencent.weread.eink}"

    # 屏蔽 RDelivery 热更 hosts
    [ -s "$W/hosts" ] && [ -f "$R/system/etc/hosts" ] && mount --bind "$W/hosts" "$R/system/etc/hosts" 2>/dev/null || true

    # dex2oat / cmd 包装，拦截微信读书动态插件重编译
    for _sw in dex2oat cmd; do
        if [ -f "$ZD/runtime/$_sw-wrap.sh" ] && [ -x "$R/system/bin/$_sw" ]; then
            mkdir -p "$R/dev/vdbin"
            cp "$R/system/bin/$_sw" "$R/dev/vdbin/$_sw" \
                && cp "$ZD/runtime/$_sw-wrap.sh" "$R/dev/vdbin/$_sw-wrap" \
                && chmod 755 "$R/dev/vdbin/$_sw" "$R/dev/vdbin/$_sw-wrap" \
                && mount --bind "$R/dev/vdbin/$_sw-wrap" "$R/system/bin/$_sw" 2>/dev/null || true
        fi
    done

    # AlarmManager 热修绑定
    if [ -s "$W/alarmfix/lib.so" ]; then
        mkdir -p "$R/dev/vdlib"
        cp "$W/alarmfix/lib.so" "$R/dev/vdlib/libandroid_servers.so" && chmod 644 "$R/dev/vdlib/libandroid_servers.so" \
            && mount --bind "$R/dev/vdlib/libandroid_servers.so" "$R/$ALARMFIX_LIB" \
            && mount -o remount,ro,bind "$R/$ALARMFIX_LIB" 2>/dev/null || true
    fi

    # EventHub EPOLLWAKEUP 热修绑定
    if [ -s "$W/epwfix/lib.so" ] && [ -s "$W/epwfix/off" ]; then
        _ew_off=; read -r _ew_off < "$W/epwfix/off" 2>/dev/null || true
        mkdir -p "$R/dev/vdlib"
        if cp "$W/epwfix/lib.so" "$R/dev/vdlib/libinputflinger.so" && chmod 644 "$R/dev/vdlib/libinputflinger.so" \
           && mount --bind "$R/dev/vdlib/libinputflinger.so" "$R/$EPWFIX_LIB"; then
            mount -o remount,ro,bind "$R/$EPWFIX_LIB" 2>/dev/null || true
            if [ -n "$_ew_off" ] && [ "$(_af_hex "$R/$EPWFIX_LIB" "$_ew_off" 20)" != "$EPWFIX_NEW" ]; then
                umount "$R/$EPWFIX_LIB" 2>/dev/null || true
                rm -f "$R/dev/vdlib/libinputflinger.so"
            fi
        else
            rm -f "$R/dev/vdlib/libinputflinger.so"
        fi
    fi

    # vdnocap 剥离 healthd 唤醒锁权限（保住 KPW4 真深度休眠续航）
    if [ -f "$ZD/bin/vdnocap" ] && [ -f "$R/sbin/healthd" ] && [ ! -L "$R/sbin/healthd" ]; then
        mkdir -p "$R/dev/vdlib"
        cp "$ZD/bin/vdnocap" "$R/dev/vdlib/vdnocap" && chmod 755 "$R/dev/vdlib/vdnocap" \
            && : > "$R/dev/vdlib/healthd.real" && mount --bind "$R/sbin/healthd" "$R/dev/vdlib/healthd.real" \
            && "$R/dev/vdlib/vdnocap" /bin/sh -c 'exit 0' 2>/dev/null \
            && mount --bind "$R/dev/vdlib/vdnocap" "$R/sbin/healthd" 2>/dev/null || true
    fi

    zd_art_stack "$R/system/build.prop"
    exec "$ZD/bin/pivot_init" "$R" mnt /init --second-stage
}
