#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# ZDroid KPW4 — 手势动作分发（由 veradroid-input 回调）
# 支持动作：panel / clear / invert / light (+|-) / tl / tr / bl / br / poke
ZD=${ZD:-$(cd "$(dirname "$0")/.." && pwd)}
W=/dev/shm/zdroid-kpw4
X=$W/kfb
SYS=/mnt/base-us/system/zdroid-kpw4
AL=/dev/shm/zdroid-kpw4-actions.log

# poke：veradroid-input 在触摸抬手时回调。快速刷新 lastinput；D-Bus 重置屏保节流到 90s 一次并延迟 2s 后台执行，避开单核翻页渲染窗口
if [ "$1" = poke ]; then
    _now=$(date +%s 2>/dev/null || echo 0)
    case "$_now" in ''|*[!0-9]*) _now=0 ;; esac
    if [ "$_now" -gt 0 ] 2>/dev/null; then
        printf '%s\n' "$_now" > "$W/lastinput" 2>/dev/null || true
    else
        # 时钟不可用时仍更新 mtime，供 CACHE_DEDUP_IDLE_S 跳过 drop；不打 lipc，避免节流失效
        : >> "$W/lastinput" 2>/dev/null || touch "$W/lastinput" 2>/dev/null || true
        exit 0
    fi
    # 轻量触摸时间线（仅 tmpfs；由 start 写入 touchtrace.on）。dt_s<=1 标 suspect_double，便于坐实「没反应又点一下」。
    if [ -f "$W/touchtrace.on" ]; then
        _up=0
        read -r _up _ < /proc/uptime 2>/dev/null || _up=0
        _prev=0
        if [ -f "$W/touchtrace.last" ]; then
            read -r _prev < "$W/touchtrace.last" 2>/dev/null || _prev=0
        fi
        case "$_prev" in ''|*[!0-9]*) _prev=0 ;; esac
        _dt=0
        [ "$_prev" -gt 0 ] 2>/dev/null && _dt=$((_now - _prev))
        [ "$_dt" -ge 0 ] 2>/dev/null || _dt=0
        printf '%s\n' "$_now" > "$W/touchtrace.last" 2>/dev/null || true
        _tag=
        if [ "$_prev" -gt 0 ] 2>/dev/null && [ "$_dt" -le 1 ] 2>/dev/null; then
            _tag=" suspect_double"
        elif [ "$_prev" -gt 0 ] 2>/dev/null && [ "$_dt" -eq 2 ] 2>/dev/null; then
            _tag=" suspect_near"
        fi
        printf 'epoch=%s up=%s dt_s=%s poke%s\n' "$_now" "$_up" "$_dt" "$_tag" >> "$W/touchtrace.log" 2>/dev/null || true
    fi
    _lp=0
    [ -r "$W/lastpoke" ] && read -r _lp < "$W/lastpoke" 2>/dev/null || _lp=0
    case "$_lp" in ''|*[!0-9]*) _lp=0 ;; esac
    if [ "$_now" -lt "$_lp" ] || [ $((_now - _lp)) -ge 90 ]; then
        printf '%s\n' "$_now" > "$W/lastpoke" 2>/dev/null || true
        (
            sleep 2
            [ -f "$W/pid" ] && [ ! -f "$W/saver_frozen" ] && [ ! -f "$X/ctl/sleep" ] || exit 0
            _sc=; [ -r "$W/sleep.cur" ] && read -r _sc < "$W/sleep.cur" 2>/dev/null || true
            [ "$_sc" = saver ] && exit 0
            lipc-set-prop -i com.lab126.powerd touchScreenSaverTimeout 1 2>/dev/null || true
        ) </dev/null >/dev/null 2>&1 &
    fi
    exit 0
fi

[ -f "$AL" ] && [ "$(wc -c < "$AL" 2>/dev/null || echo 0)" -gt 65536 ] && { tail -c 32768 "$AL" > "$AL.tmp" 2>/dev/null && mv -f "$AL.tmp" "$AL"; }
echo "[$(date +%T)] action $1 $2" >> "$AL"

[ -f "$ZD/config/zdroid.conf" ] && . "$ZD/config/zdroid.conf"
[ -f "$SYS/user.conf" ] && . "$SYS/user.conf"

send_cmd() {
    _p=$(cat "$W/cmd.pid" 2>/dev/null)
    [ -n "$_p" ] && kill -0 "$_p" 2>/dev/null || return 0
    ( printf '\n%s\n' "$1" > "$X/ctl/cmd" ) </dev/null >/dev/null 2>&1 &
}

fifo_put() {
    ( printf '%s\n' "$1" > "$X/epd.fifo" ) </dev/null >/dev/null 2>&1 & _fp=$!
    ( sleep 3; kill "$_fp" 2>/dev/null ) </dev/null >/dev/null 2>&1 &
}

POS=t
badge() { # ms pos icon text
    _p=$(cat "$W/epd.pid" 2>/dev/null)
    [ -p "$X/epd.fifo" ] && [ -n "$_p" ] && kill -0 "$_p" 2>/dev/null || return 0
    fifo_put "BADGE $1 $2 $3 $4"
}
hint() {
    [ "${GESTURE_HINT:-off}" = all ] && badge 800 "$POS" "$1" "$2"
    return 0
}

# 回 Kindle / 彻底关闭 / 重启：即使 GESTURE_HINT=off 也强制亮一下提示，避免无反馈误触
hint_force() {
    badge 1200 "$POS" "$1" "$2"
    return 0
}

exit_reason() { # source detail
    _er="$W/exit.reason"
    printf '%s source=%s detail=%s\n' "$(date '+%F %T')" "$1" "$2" > "$_er" 2>/dev/null || true
    echo "[$(date +%T)] exit requested source=$1 detail=$2" >> "$AL"
    # 持久化一份，方便 Diag / USB 事后对照（tmpfs 退出后会丢）
    if [ -d "$ZD/logs" ]; then
        printf '%s source=%s detail=%s\n' "$(date '+%F %T')" "$1" "$2" >> "$ZD/logs/exit.log" 2>/dev/null || true
    fi
}

# 可靠返回 Kindle：命令监听 8 秒未响应时，拉起独立进程走 zdroid-start.sh --exit
exit_send() {
    exit_reason "${EXIT_SOURCE:-gesture}" "${EXIT_DETAIL:-kindle}"
    rm -f "$W/exit.ack"
    send_cmd exit
    (
        _i=0
        while [ "$_i" -lt 16 ]; do
            usleep 500000 2>/dev/null || sleep 1
            [ -e "$W/exit.ack" ] || [ -f "$W/frozen" ] && exit 0
            _i=$((_i + 1))
        done
        _p=$(cat "$W/pid" 2>/dev/null)
        [ -n "$_p" ] && kill -0 "$_p" 2>/dev/null || exit 0
        echo "[$(date +%T)] exit fallback: zdroid-start.sh --exit" >> "$AL"
        exit_reason fallback "zdroid-start.sh --exit"
        cd / && exec setsid sh "$ZD/runtime/zdroid-start.sh" --exit
    ) </dev/null >/dev/null 2>&1 &
}

frontlight_step() { # + | -
    _p=com.lab126.powerd
    _cur=$(lipc-get-prop "$_p" flIntensity 2>/dev/null)
    _max=$(lipc-get-prop "$_p" flMaxIntensity 2>/dev/null)
    case "$_cur:$_max" in ''|*[!0-9:]*) return 0 ;; *:*:*) return 0 ;; esac
    [ -n "$_cur" ] && [ -n "$_max" ] || return 0
    [ "$1" = "+" ] && _n=$((_cur + 1)) || _n=$((_cur - 1))
    [ "$(lipc-get-prop "$_p" flAuto 2>/dev/null)" = 1 ] && lipc-set-prop -i "$_p" flAuto 0 2>/dev/null || true
    [ "$_n" -lt 0 ] && _n=0
    [ "$_n" -gt "$_max" ] && _n=$_max
    lipc-set-prop -i "$_p" flIntensity "$_n" 2>/dev/null || true
    hint light "LIGHT|亮度 $_n"
}

frontlight_toggle() {
    _p=com.lab126.powerd
    _cur=$(lipc-get-prop "$_p" flIntensity 2>/dev/null)
    case "$_cur" in ''|*[!0-9]*) return 0 ;; esac
    if [ "$_cur" -gt 0 ]; then
        echo "$_cur" > "$W/fl.saved"
        lipc-set-prop -i "$_p" flIntensity 0 2>/dev/null || true
        hint light "LIGHT|前光 关"
    else
        _n=$(cat "$W/fl.saved" 2>/dev/null)
        case "$_n" in ''|*[!0-9]*|0) _max=$(lipc-get-prop "$_p" flMaxIntensity 2>/dev/null); _n=$(( ${_max:-24} / 2 )) ;; esac
        lipc-set-prop -i "$_p" flIntensity "$_n" 2>/dev/null || true
        hint light "LIGHT|前光 开"
    fi
}

run_action() {
    case "$1" in
        ''|none) ;;
        panel)
            if [ "${NATIVE_PANEL:-0}" = 1 ]; then
                send_cmd panel
            else
                hint panel "PANEL|控制面板"
                if [ -d "$X/home" ]; then
                    : > "$X/home/.act.panel.$$" 2>/dev/null && chmod 644 "$X/home/.act.panel.$$" 2>/dev/null \
                        && mv -f "$X/home/.act.panel.$$" "$X/home/act.panel" 2>/dev/null || true
                fi
                send_cmd panel
            fi ;;
        clear|refresh)
            hint clear "REFRESH|清残影"
            _p=$(cat "$W/epd.pid" 2>/dev/null)
            [ -p "$X/epd.fifo" ] && [ -n "$_p" ] && kill -0 "$_p" 2>/dev/null && fifo_put FULL ;;
        invert)
            hint invert "INVERT|夜间反色"
            send_cmd invert ;;
        kindle|return)
            hint_force kindle "KINDLE|回 Kindle"
            EXIT_SOURCE=${EXIT_SOURCE:-gesture} EXIT_DETAIL=${EXIT_DETAIL:-kindle} exit_send ;;
        stop)
            hint_force power "STOP|彻底关闭"
            exit_reason "${EXIT_SOURCE:-gesture}" "${EXIT_DETAIL:-stop}"
            send_cmd stop ;;
        restart)
            hint_force restart "RESTART|重启容器"
            exit_reason "${EXIT_SOURCE:-gesture}" "${EXIT_DETAIL:-restart}"
            send_cmd restart ;;
        frontlight)
            frontlight_toggle ;;
        sleep)
            lipc-set-prop -i com.lab126.powerd powerButton 1 2>/dev/null || powerd_test -p >/dev/null 2>&1 || true ;;
        wifi)
            _w=$(lipc-hash-prop com.lab126.cmd disableInterfaces </dev/null 2>/dev/null | sed -n 's/^[[:space:]]*wifi = (\([0-9]*\)).*/\1/p' | head -n 1)
            case "$_w" in 0) _w=1 ;; 1) _w=0 ;; *) _w=$(lipc-get-prop com.lab126.cmd wirelessEnable 2>/dev/null) ;; esac
            [ "$(lipc-get-prop com.lab126.cmd wirelessEnable 2>/dev/null)" = 0 ] && _w=0
            if [ "$_w" = 1 ]; then hint wifi "WI-FI|Wi-Fi 关"; send_cmd "wifi 0"; else hint wifi "WI-FI|Wi-Fi 开"; send_cmd "wifi 1"; fi ;;
    esac
}

case "$1" in
    panel)  POS=t;  run_action panel ;;
    clear)  POS=t;  run_action clear ;;
    invert) POS=t;  run_action invert ;;
    light)  POS=l;  frontlight_step "$2" ;;
    tl)     POS=tl; EXIT_SOURCE=corner EXIT_DETAIL=tl run_action "${G_TL:-none}" ;;
    tr)     POS=tr; EXIT_SOURCE=corner EXIT_DETAIL=tr run_action "${G_TR:-clear}" ;;
    # 默认 G_BL/G_BR=none；旧配置若仍绑 kindle/stop，会带上 corner 来源写入 exit.log
    bl)     POS=bl; EXIT_SOURCE=corner EXIT_DETAIL=bl run_action "${G_BL:-none}" ;;
    br)     POS=br; EXIT_SOURCE=corner EXIT_DETAIL=br run_action "${G_BR:-none}" ;;
esac
