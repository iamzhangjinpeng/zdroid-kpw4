# SPDX-License-Identifier: GPL-3.0-or-later
# ZDroid KPW4 — 信号冻结/分步解冻 + KPW4 掀盖防假死休眠监控

# --- 1. 容器信号冻结 / 解冻（KPW4 4.1.15 无 cgroup freezer；FREEZE_POWERSAVE=0 不强锁 396MHz）---
android_freeze() {
    mkdir -p "$FZ"
    input_reset freeze
    ( sync ) </dev/null >/dev/null 2>&1 &
    _ps=$(container_pids)
    [ -n "$_ps" ] || return 1
    kill -STOP $_ps 2>/dev/null || true
    usleep 100000 2>/dev/null || true
    _ps2=$(container_pids)
    [ -n "$_ps2" ] && kill -STOP $_ps2 2>/dev/null || true
    echo FROZEN > "$FZ/state"
    return 0
}

android_thaw() {
    mkdir -p "$FZ"
    input_reset thaw
    _ps=$(container_pids)
    [ -n "$_ps" ] && kill -CONT $_ps 2>/dev/null || true
    echo THAWED > "$FZ/state"
    return 0
}

# KPW4 freeze 模式屏保醒来专用：先放微信读书等进程、3 秒后再放 system_server，防 TIME_TICK 10s 超时杀微信读书
android_thaw_staged() {
    _dl=${1:-3}
    mkdir -p "$FZ"
    input_reset thaw
    _ps=$(container_pids)
    _ss=$(for _p in $_ps; do [ "$(cat "/proc/$_p/comm" 2>/dev/null)" = system_server ] && { echo "$_p"; break; }; done)
    if [ -z "$_ss" ]; then
        android_thaw
        return 0
    fi
    _rest=$(printf '%s\n' $_ps | grep -vx "$_ss" | tr '\n' ' ')
    [ -n "$_rest" ] && kill -CONT $_rest 2>/dev/null || true
    sleep "$_dl"
    kill -CONT "$_ss" 2>/dev/null || true
    echo THAWED > "$FZ/state"
    t "sleep: staged thaw (weread first, system_server +${_dl}s)"
}

freezer_state() {
    cat "$FZ/state" 2>/dev/null || echo THAWED
}

# --- 2. 屏保绘制（优先微信读书在读书封 -> 自定义 zdroid-kpw4/screensaver/ -> Kindle 原生屏保）---
screensaver_show() {
    if [ "${KFB_SAVER_WEREAD_COVER:-1}" = 1 ] && [ -x "$ZD/bin/vdminipanel" ]; then
        _wc_root="$SYS"
        _wc_pid=$(cat "$W/pid" 2>/dev/null || true)
        [ -n "$_wc_pid" ] && [ -d "/proc/$_wc_pid/root/data" ] && _wc_root="/proc/$_wc_pid/root"
        if [ -f "$W/wcover.stuck" ]; then
            t "sleep: weread cover skipped (hung earlier this boot), fallback to default screensaver"
        else
            # 后台绘制并独立计时 4s（不依赖 busybox timeout、也不占管道）：即使卡在内核态也能立刻放行 sleep_watch，防锁屏后按电源键无响应
            _wc_of="$W/wcover.out"
            "$ZD/bin/vdminipanel" cover --root "$_wc_root" --fallback-root "$SYS" --fb > "$_wc_of" 2>&1 </dev/null &
            _wc_p=$!
            _wc_k=0
            _wc_rc=
            while kill -0 "$_wc_p" 2>/dev/null; do
                case "$(awk '/^State:/{print $2; exit}' "/proc/$_wc_p/status" 2>/dev/null)" in Z*) break ;; esac
                if [ "$_wc_k" -ge 40 ]; then
                    kill -9 "$_wc_p" 2>/dev/null || true
                    _wc_rc=124
                    : > "$W/wcover.stuck" 2>/dev/null || true
                    t "sleep: weread cover timed out (>4s), killed and disabled cover until next start"
                    break
                fi
                if usleep 100000 2>/dev/null; then _wc_k=$((_wc_k + 1)); else sleep 1; _wc_k=$((_wc_k + 10)); fi
            done
            if [ -z "$_wc_rc" ]; then
                wait "$_wc_p" 2>/dev/null
                _wc_rc=$?
            fi
            _wc_out=$(head -c 200 "$_wc_of" 2>/dev/null | tr '\n' ' ')
            rm -f "$_wc_of" 2>/dev/null || true
            if [ "$_wc_rc" = 0 ]; then
                t "sleep: drew WeRead book cover screensaver ($_wc_out)"
                return 0
            fi
            [ "$_wc_rc" = 124 ] || t "sleep: weread cover skipped (rc=$_wc_rc $_wc_out), fallback to default screensaver"
        fi
    fi
    _img=
    for _f in "$ZD/screensaver"/*.png "$ZD/screensaver"/*.jpg "$ZD/screensaver"/*.jpeg /usr/share/blanket/screensaver/bg_ss*.png; do
        [ -f "$_f" ] || continue
        _img=$_f
        break
    done
    [ -n "$_img" ] || return 0
    if [ -x "$FBINK" ]; then
        "$FBINK" -q -c -g "file=$_img,w=-1,h=-1,halign=center,valign=center" >/dev/null 2>&1 \
            || "$FBINK" -q -c -f -i "$_img" -g w=-2,h=-2,halign=CENTER,valign=CENTER >/dev/null 2>&1 || true
    else
        /usr/sbin/eips -g "$_img" >/dev/null 2>&1 || true
    fi
}

# --- 3. 休眠状态判定与超时自动释放 ---
sleep_raw_state() {
    _out=$(zd_timeout 8 lipc-get-prop -s com.lab126.powerd state 2>/dev/null)
    _rc=$?
    if [ -n "$_out" ]; then echo "$_out"; elif [ "$_rc" -ne 0 ]; then echo __TIMEOUT__; fi
}

sleep_state() {
    case "$(sleep_raw_state)" in
        screenSaver|screenSaverOn|suspended|suspending|sleeping|readyToSuspend) echo saver ;;
        active|charging) echo active ;;
    esac
}

saver_exit_check() {
    [ -f "$W/saver_frozen" ] || return 0
    _h=${SAVER_EXIT_H:-0}
    [ "$_h" -gt 0 ] 2>/dev/null || return 0
    _t0=$(cat "$W/saver.t0" 2>/dev/null)
    _now=$(date +%s 2>/dev/null)
    [ -n "$_t0" ] && [ -n "$_now" ] && [ "$_t0" -ge 1700000000 ] 2>/dev/null || return 0
    if [ $((_now - _t0)) -ge $((_h * 3600)) ] && [ $((_now - _t0)) -lt 2592000 ]; then
        t "sleep: frozen for $((( _now - _t0 ) / 60))m (>= ${_h}h), cleanly stopping container to save battery"
        rm -f "$W/saver.t0"
        exec 3>&- 2>/dev/null || true
        exec >>/tmp/zdroid-kpw4-stop.log 2>&1
        ZD="$ZD" sh "$ZD/runtime/zdroid-stop.sh" >/dev/null 2>&1
        exit 0
    fi
}

sleep_apply() { # saver | active
    _cur=$(cat "$W/sleep.cur" 2>/dev/null)
    case "$1" in
        saver)
            echo saver > "$W/sleep.cur"
            [ "$_cur" = saver ] && return 0
            if [ "$(wifi_state 2>/dev/null)" = 1 ]; then
                : > "$W/wifi.wason"
                rm -f "$W/wifi.useroff"   # Wi-Fi 实际开着：Android 面板留下的 useroff 标记已陈旧
            else
                rm -f "$W/wifi.wason"
            fi
            touch "$X/ctl/sleep"
            usleep 250000 2>/dev/null || true
            # 先画屏保再冻结，按电源键即刻响应
            screensaver_show
            if alive "$W/installing" || [ -f "$X/aot.allow" ] || pgrep -x dex2oat >/dev/null 2>&1; then
                rm -f "$W/saver_frozen"; touch "$W/saver_nofreeze"
                t "sleep: install/aot active, left running during saver"
            else
                # 所有模式（stop/freeze）冻结前统一避开每分钟 00–12 秒整点 TIME_TICK
                _sec=$(date +%S); _sec=${_sec#0}
                while [ "${_sec:-0}" -lt 12 ]; do
                    [ "$(sleep_state)" = active ] && {
                        echo active > "$W/sleep.cur"
                        rm -f "$X/ctl/sleep" "$W/saver_frozen" "$W/saver_nofreeze"
                        epd_send FULL || true
                        return 0
                    }
                    sleep 1
                    _sec=$(date +%S); _sec=${_sec#0}
                done
                if android_freeze; then
                    rm -f "$W/saver_nofreeze"; touch "$W/saver_frozen"
                else
                    rm -f "$W/saver_frozen"; touch "$W/saver_nofreeze"
                fi
            fi
            date +%s > "$W/saver.t0"
            t "sleep: saver active ($([ -f "$W/saver_frozen" ] && echo frozen || echo running))" ;;
        active)
            echo active > "$W/sleep.cur"
            if [ "$_cur" != saver ] && [ ! -f "$W/saver_frozen" ] && [ ! -f "$W/saver_nofreeze" ] && [ ! -f "$X/ctl/sleep" ]; then
                return 0
            fi
            saver_exit_check
            if [ -f "$W/saver_frozen" ] || [ "$(freezer_state)" != THAWED ]; then
                # 统一分步解冻：先放微信读书、3 秒后再放 system_server，防止唤醒时钟跳变 TIME_TICK 10s ANR
                android_thaw_staged 3
            fi
            rm -f "$W/saver_frozen" "$W/saver_nofreeze"
            [ -f "$W/splash.on" ] && return 0
            rm -f "$X/ctl/sleep"
            epd_send FULL || true
            ( usleep 500000 2>/dev/null || true; adb_sh_t 10 'service call trust 5' >/dev/null 2>&1 || true ) </dev/null >/dev/null 2>&1 &
            type wifi_wake_heal_bg >/dev/null 2>&1 && wifi_wake_heal_bg resume
            t "sleep: woke up and restored display" ;;
    esac
}

# KPW4 专用：屏保中每 1–2 秒轮询 state（深度休眠时内核停走零耗电），避免漏掉 outOfScreenSaver
sleep_poll_saver() {
    _i=0; _to=0
    while [ -f "$W/sleep.pid" ]; do
        [ "$(cat "$W/sleep.cur" 2>/dev/null)" = saver ] || [ -f "$W/saver_frozen" ] || return 0
        if [ "$_i" -lt 60 ]; then sleep 1; _i=$((_i + 1)); else sleep 2; fi
        [ -f "$W/sleep.pid" ] || return 1
        case "$(sleep_raw_state)" in
            active|charging)
                sleep_apply active; return 0 ;;
            __TIMEOUT__)
                _to=$((_to + 1))
                [ "$_to" -ge 3 ] && { t "sleep: powerd timeout x3, forcing wake"; sleep_apply active; return 0; } ;;
            *) _to=0 ;;
        esac
    done
    return 1
}

sleep_watch() {
    rm -f "$W/sleep.cur"
    _me=$(sh -c 'echo $PPID')
    _s=$(sleep_state); [ -n "$_s" ] && sleep_apply "$_s"
    _fifo="$W/sleep.ev.$_me"
    if command -v lipc-wait-event >/dev/null 2>&1 && { rm -f "$_fifo"; mkfifo "$_fifo" 2>/dev/null; }; then
        while [ -f "$W/sleep.pid" ]; do
            if [ "$(cat "$W/sleep.cur" 2>/dev/null)" = saver ] || [ -f "$W/saver_frozen" ]; then
                sleep_poll_saver || break
                continue
            fi
            rm -f "$_fifo"; mkfifo "$_fifo" 2>/dev/null || break
            exec 3<>"$_fifo"
            # 直接后台运行 lipc-wait-event（不包外层子 shell，避免 kill $_lw 泄漏孤儿进程与 D-Bus 连接）
            lipc-wait-event com.lab126.powerd goingToScreenSaver,outOfScreenSaver,wakeupFromSuspend,exitingScreenSaver </dev/null >&3 2>/dev/null &
            _lw=$!
            ( sleep 60; echo __TICK__ >&3 ) </dev/null >/dev/null 2>&1 &
            _kp=$!
            while read -r _ev _ <&3; do
                case "$_ev" in
                    goingToScreenSaver) sleep_apply saver; break ;;
                    outOfScreenSaver|exitingScreenSaver) sleep_apply active; break ;;
                    wakeupFromSuspend)
                        for _w in 1 2 3; do
                            [ "$(sleep_state)" = active ] && { sleep_apply active; break; }
                            usleep 300000 2>/dev/null || sleep 1
                        done
                        break ;;
                    __TICK__|__EOF__) break ;;
                esac
            done
            for _kc in $(pgrep -P "$_kp" 2>/dev/null); do kill -9 "$_kc" 2>/dev/null || true; done
            kill -9 "$_kp" "$_lw" 2>/dev/null || true
            wait "$_kp" "$_lw" 2>/dev/null || true
            exec 3>&-
        done
        rm -f "$_fifo"
    else
        while [ -f "$W/sleep.pid" ]; do
            _s=$(sleep_state); [ -n "$_s" ] && sleep_apply "$_s"
            sleep 2
        done
    fi
}

sleep_watch_stop() {
    if alive "$W/sleep.pid"; then
        _sp=$(cat "$W/sleep.pid")
        for _c in $(pgrep -P "$_sp" 2>/dev/null); do
            for _cc in $(pgrep -P "$_c" 2>/dev/null); do kill -9 "$_cc" 2>/dev/null || true; done
            kill -9 "$_c" 2>/dev/null || true
        done
        kill "$_sp" 2>/dev/null || true
    fi
    rm -f "$W/sleep.pid" "$W/sleep.ev."*
}
