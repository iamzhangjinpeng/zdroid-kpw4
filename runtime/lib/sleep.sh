# SPDX-License-Identifier: GPL-3.0-or-later
# ZDroid KPW4 — 信号冻结/分步解冻 + KPW4 掀盖防假死休眠监控
# 休眠状态判定 / 唤醒兜底对齐上游 VeraDroid Mini 0.4.x（KPW4 #64/#83/#55 修复）

# --- 1. 容器信号冻结 / 解冻（KPW4 4.1.15 无 cgroup freezer；FREEZE_POWERSAVE=0 不强锁 396MHz）---
android_freeze() {
    mkdir -p "$FZ"
    input_reset freeze
    ( sync ) </dev/null >/dev/null 2>&1 3>&- &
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

# KPW4 屏保醒来专用：先放微信读书等进程、3 秒后再放 system_server，防 TIME_TICK 10s 超时杀微信读书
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
            "$ZD/bin/vdminipanel" cover --root "$_wc_root" --fallback-root "$SYS" --fb > "$_wc_of" 2>&1 </dev/null 3>&- &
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
        "$FBINK" -q -c -f -g "file=$_img,w=-1,h=-1,halign=center,valign=center" >/dev/null 2>&1 \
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

bat_charging() {
    _bc=$(zd_timeout 3 lipc-get-prop -s com.lab126.powerd isCharging 2>/dev/null | tr -cd '0-9')
    [ "$_bc" = 1 ]
}

# 插电进入屏保时 powerd state 可能报 charging，但 isScreenSaver=1：区分插电屏保 vs 插电亮屏
# 老固件没有 isScreenSaver 时：明确 active 就信它；含糊的 charging 按上一次状态猜（KPW4 #83）
sleep_charging_state() {
    _scs=$(zd_timeout 3 lipc-get-prop com.lab126.powerd isScreenSaver 2>/dev/null | tr -d ' \r\n')
    case "$_scs" in
        1) echo saver ;;
        0) echo active ;;
        *) case "$1" in active|Active) echo active ;;
           *) [ "$(cat "$W/sleep.cur" 2>/dev/null)" = saver ] && echo saver || echo active ;; esac ;;
    esac
}

sleep_state() {
    case "$(sleep_raw_state)" in
        screenSaver|screenSaverOn|readyToSuspend|suspending|suspended|sleeping|t1|t2|preSuspend|readyForSuspend|deferSuspend|deferredSuspend|deepSleep|hibernating|userShutdown|*[Ss]creen*[Ss]aver*|*[Ss]uspend*|*[Ss]leep*|*[Hh]ibernat*) echo saver ;;
        active|Active)
            if bat_charging; then sleep_charging_state active; else echo active; fi ;;
        charging|Charging) sleep_charging_state ;;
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

# powerd 的状态和 $W/sleep.cur 对不上（漏了事件）：隔 2 秒复查，两次一致才补做。
# 刚出屏保时 KPW4 的 state 会短暂停在 screenSaver；漏掉 outOfScreenSaver 会一直停在屏保只能长按重启
sleep_reconcile() {
    _sr_raw=$(sleep_raw_state)
    case "$_sr_raw" in
        active|Active)
            rm -f "$W/sleep.powerd_stuck"
            if bat_charging; then _sr_s=$(sleep_charging_state active); else _sr_s=active; fi ;;
        charging|Charging)
            rm -f "$W/sleep.powerd_stuck"; _sr_s=$(sleep_charging_state) ;;
        screenSaver|screenSaverOn|*[Ss]creen*[Ss]aver*)
            rm -f "$W/sleep.powerd_stuck"; _sr_s=saver ;;
        suspended|suspending|sleeping|readyToSuspend|t1|t2|preSuspend|readyForSuspend|deferSuspend|deferredSuspend|deepSleep|hibernating|userShutdown|*[Ss]uspend*|*[Ss]leep*|*[Hh]ibernat*)
            # 刚从 powerd 卡死在 readyToSuspend 强制唤醒过：忽略滞留状态，避免下一秒又把 Android 冻回去
            [ -f "$W/sleep.powerd_stuck" ] && return 0
            _sr_s=saver ;;
        *) return 0 ;;
    esac
    _sr_c=; read -r _sr_c < "$W/sleep.cur" 2>/dev/null
    [ -n "$_sr_s" ] || return 0
    # 开机画面期间 ctl/sleep 由 splash 持有，不能删
    if [ "$_sr_s" = active ] && [ -f "$W/splash.on" ]; then
        echo active > "$W/sleep.cur"
        return 0
    fi
    # 正在返回 Kindle（do_exit 拿着 exiting 锁、还没冻完）：不是屏保卡住
    if [ -d "$W/exiting" ] && [ ! -f "$W/frozen" ]; then
        _sr_ep=$(cat "$W/exiting/pid" 2>/dev/null)
        [ -n "$_sr_ep" ] && kill -0 "$_sr_ep" 2>/dev/null && return 0
    fi
    _sr_stuck=0
    if [ "$_sr_s" = active ] && [ ! -f "$W/frozen" ]; then
        if [ -f "$W/saver_frozen" ] || [ -f "$W/saver_nofreeze" ] || [ -f "$X/ctl/sleep" ] || { [ ! -f "$W/idlefz" ] && [ "$(freezer_state)" != THAWED ]; }; then
            _sr_stuck=1
        fi
    fi
    [ "$_sr_s" != "$_sr_c" ] || [ "$_sr_stuck" = 1 ] || return 0
    if [ "$_sr_s" = active ]; then usleep 300000 2>/dev/null || sleep 1; else sleep 2; fi
    [ "$(sleep_state)" = "$_sr_s" ] || return 0
    _sr_tag=; [ "$_sr_stuck" = 1 ] && _sr_tag=" (stuck saver/frozen state)"
    t "sleep: powerd is ${_sr_s} (${_sr_raw}) but zdroid had ${_sr_c:-nothing}${_sr_tag}: applying ${_sr_s}"
    sleep_apply "$_sr_s"
}

# 锁屏冻结前按需给微信读书瘦身：私有内存（statm private + VmSwap）>= WEREAD_TRIM_MB 且距上次满 30 分钟才触发
_weread_priv_mb() { # pid -> stdout MB
    _wp_p=$1
    _wp_r=0; _wp_s=0; _wp_sw=0
    { read -r _ _wp_r _wp_s _ < "/proc/$_wp_p/statm"; } 2>/dev/null || return 1
    case "$_wp_r:$_wp_s" in ''|*[!0-9:]*) return 1 ;; esac
    _wp_priv=$((_wp_r - _wp_s))
    [ "$_wp_priv" -lt 0 ] && _wp_priv=0
    _wp_sw=$(awk '/^VmSwap:/{print $2; exit}' "/proc/$_wp_p/status" 2>/dev/null)
    case "$_wp_sw" in ''|*[!0-9]*) _wp_sw=0 ;; esac
    echo $(( (_wp_priv * 4 + _wp_sw) / 1024 ))
}

weread_sleep_trim() {
    _wt_lim=${WEREAD_TRIM_MB:-140}
    case "$_wt_lim" in 0|''|*[!0-9]*) return 0 ;; esac
    [ -f "$W/booted" ] && [ -f "$W/ui.ready" ] || return 0
    _wt_pkg=${WEREAD_PKG:-com.tencent.weread.eink}
    _wt_pid=$(pidof "$_wt_pkg" 2>/dev/null | awk '{print $1}')
    [ -n "$_wt_pid" ] || return 0
    _wt_mb=$(_weread_priv_mb "$_wt_pid") || return 0
    [ "${_wt_mb:-0}" -ge "$_wt_lim" ] 2>/dev/null || return 0

    read -r _wt_now _ < /proc/uptime 2>/dev/null || _wt_now=0
    _wt_now=${_wt_now%%.*}
    _wt_last=0
    { read -r _wt_last < "$W/weread.trim_ts"; } 2>/dev/null || _wt_last=0
    case "$_wt_now:$_wt_last" in *[!0-9:]*) _wt_last=0 ;; esac
    if [ "${_wt_now:-0}" -gt 0 ] && [ "${_wt_last:-0}" -gt 0 ] \
       && [ "$_wt_now" -ge "$_wt_last" ] && [ $((_wt_now - _wt_last)) -lt 1800 ] 2>/dev/null; then
        return 0
    fi

    printf '%s\n' "$_wt_now" > "$W/weread.trim_ts" 2>/dev/null || true
    adb_sh_t 5 "am send-trim-memory $_wt_pkg RUNNING_LOW" >/dev/null 2>&1 || true
    sleep 1
    _wt_after=$(_weread_priv_mb "$_wt_pid" 2>/dev/null || echo "?")
    t "sleep: trimmed $_wt_pkg memory (${_wt_mb}MB -> ${_wt_after}MB, limit=${_wt_lim}MB)"
    return 0
}

sleep_apply() { # saver | active（带互斥锁，避免事件与轮询并发双重冻结/解冻）
    if ! mkdir "$W/sleep.lock" 2>/dev/null; then
        _sl_m=$(stat -c %Y "$W/sleep.lock" 2>/dev/null)
        _sl_n=$(date +%s 2>/dev/null)
        case "$_sl_m:$_sl_n" in ''|*[!0-9:]*) return 0 ;; esac
        if [ -n "$_sl_m" ] && [ -n "$_sl_n" ] && [ $((_sl_n - _sl_m)) -gt 15 ]; then
            rmdir "$W/sleep.lock" 2>/dev/null
            mkdir "$W/sleep.lock" 2>/dev/null || return 0
        else
            return 0
        fi
    fi
    sleep_apply_body "$1"
    _sa_rc=$?
    rmdir "$W/sleep.lock" 2>/dev/null
    return $_sa_rc
}

sleep_apply_body() { # saver | active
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
            elif [ -f "$W/splash.on" ]; then
                [ "$(freezer_state)" != THAWED ] && android_thaw 2>/dev/null
                rm -f "$W/saver_frozen"; touch "$W/saver_nofreeze"
                t "sleep: android still booting (splash on), left running"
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
                touch "$W/sleep.lock" 2>/dev/null || true
                weread_sleep_trim
                if [ "$(sleep_state)" = active ]; then
                    echo active > "$W/sleep.cur"
                    rm -f "$X/ctl/sleep" "$W/saver_frozen" "$W/saver_nofreeze"
                    epd_send FULL || true
                    return 0
                fi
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
            # 充电/耗电后 Android 刚解冻，立即触发 trust 解锁事件
            epd_send FULL || true
            ( usleep 500000 2>/dev/null || true; adb_sh_t 10 'service call trust 5' >/dev/null 2>&1 || true ) </dev/null >/dev/null 2>&1 3>&- &
            type wifi_wake_heal_bg >/dev/null 2>&1 && wifi_wake_heal_bg resume
            t "sleep: woke up and restored display" ;;
    esac
}

# /proc/uptime 秒数（深度休眠时内核停着，计时也停，不耗电）
sleep_uptime() {
    zsl_now=; read -r zsl_now _ < /proc/uptime 2>/dev/null
    zsl_now=${zsl_now%%.*}
    case "$zsl_now" in ''|*[!0-9]*) zsl_now=$(date +%s) ;; esac
}

# /proc/stat CPU tick 合计：深度休眠时 CPU 停走无 tick 增长，避免把正常休眠误判成 powerd 卡死强制唤醒（KPW4 #55）
sleep_cpu_tick() {
    read -r zsl_c zsl_u zsl_n zsl_s zsl_i zsl_w zsl_q zsl_si zsl_st _ < /proc/stat 2>/dev/null
    case "$zsl_u$zsl_n$zsl_s$zsl_i$zsl_w$zsl_q$zsl_si" in ''|*[!0-9]*) zsl_tick=0 ;;
    *) zsl_tick=$((zsl_u + zsl_n + zsl_s + zsl_i + zsl_w + zsl_q + zsl_si)) ;; esac
}

sleep_ncpu() {
    zsl_ncpu=0
    while read -r zsl_l _; do case "$zsl_l" in cpu[0-9]*) zsl_ncpu=$((zsl_ncpu + 1)) ;; esac; done < /proc/stat 2>/dev/null
    [ "$zsl_ncpu" -gt 0 ] || zsl_ncpu=1
}

# 供电口状态（各 power_supply 的 online 拼起来，不经 powerd）；变了记下 uptime
sleep_usb_track() {
    zsl_usbs=
    for zsl_f in /sys/class/power_supply/*/online; do [ -r "$zsl_f" ] && { read -r zsl_v < "$zsl_f"; zsl_usbs="$zsl_usbs$zsl_v"; } 2>/dev/null; done
    if [ "$zsl_usbs" != "${zsp_usb_s-}" ]; then
        [ -n "${zsp_usb_s+x}" ] && { sleep_uptime; echo "$zsl_now" > "$W/usb.evt"; }
        zsp_usb_s=$zsl_usbs
    fi
}

sleep_usb_recent() {
    zsl_ut=; [ -r "$W/usb.evt" ] || return 1; { read -r zsl_ut < "$W/usb.evt"; } 2>/dev/null
    case "$zsl_ut" in ''|*[!0-9]*) return 1 ;; esac
    sleep_uptime; [ $((zsl_now - zsl_ut)) -lt ${SLEEP_USB_GRACE_S:-60} ]
}

# KPW4 专用：屏保中轮询 state（深度休眠时内核停走零耗电），避免漏掉 outOfScreenSaver
sleep_poll_saver() {
    zsp_i=0; zsp_to_n=0; zsp_unk_n=0; zsp_last=; zsp_act_t0=
    unset zsp_usb_s; sleep_usb_track; sleep_ncpu; zsp_ncpu=$zsl_ncpu
    while [ -f "$W/sleep.pid" ]; do
        zsp_c=; read -r zsp_c < "$W/sleep.cur" 2>/dev/null
        [ "$zsp_c" = saver ] || [ -f "$W/saver_frozen" ] || return 0
        sleep_cpu_tick; zsp_tickP=$zsl_tick; sleep_uptime; zsp_upP=$zsl_now
        if [ "$zsp_i" -lt "${SLEEP_POLL_FAST_N:-15}" ]; then sleep 1; zsp_i=$((zsp_i + 1)); else sleep "${SLEEP_POLL_SAVER_S:-5}"; fi
        sleep_usb_track
        [ -f "$W/sleep.pid" ] || return 1
        sleep_cpu_tick; zsp_tick0=$zsl_tick
        zsp_raw=$(sleep_raw_state)
        [ "$zsp_raw" != "$zsp_last" ] && { t "sleep: saver poll powerd=$zsp_raw"; zsp_last=$zsp_raw; }
        case "$zsp_raw" in
            active|Active)
                zsp_stuck_t0=; zsp_to_n=0; zsp_unk_n=0; rm -f "$W/sleep.powerd_stuck"
                # 插着电、isScreenSaver 还是 1：只有刚插拔过 USB（60 秒内）才可能是插线带出来的 active，最多等 10 秒；
                # 插着电按电源键唤醒（线早就插着）就是真醒：马上撤屏保
                if bat_charging && sleep_usb_recent && [ "$(sleep_charging_state active)" = saver ]; then
                    sleep_uptime; [ -n "$zsp_act_t0" ] || zsp_act_t0=$zsl_now
                    if [ $((zsl_now - zsp_act_t0)) -ge "${SLEEP_CHG_ACTIVE_S:-10}" ]; then
                        t "sleep: powerd active while charging (isScreenSaver=1): waking"
                        zsp_act_t0=; sleep_apply active; return 0
                    fi
                else
                    zsp_act_t0=; sleep_apply active; return 0
                fi ;;
            charging|Charging)
                zsp_stuck_t0=; zsp_to_n=0; zsp_unk_n=0; rm -f "$W/sleep.powerd_stuck"
                if [ "$(sleep_charging_state)" = active ]; then
                    sleep_apply active; return 0
                fi ;;
            screenSaver|screenSaverOn|readyToSuspend|suspending|suspended|sleeping|t1|t2|preSuspend|readyForSuspend|deferSuspend|deferredSuspend|deepSleep|hibernating|userShutdown|*[Ss]creen*[Ss]aver*|*[Ss]uspend*|*[Ss]leep*|*[Hh]ibernat*)
                zsp_stuck_t0=; zsp_to_n=0; zsp_unk_n=0; rm -f "$W/sleep.powerd_stuck" ;;
            __TIMEOUT__)
                if [ -f "$W/saver_frozen" ] || [ -f "$X/ctl/sleep" ]; then
                    sleep_cpu_tick; zsp_tick1=$zsl_tick; sleep_uptime; zsp_up1=$zsl_now
                    # 这一轮里 CPU 醒着的时间不到经过时间一半 = 中间真的挂起过，刚醒来 powerd 忙不算超时
                    zsp_dup=$((zsp_up1 - zsp_upP)); zsp_dtk=$((zsp_tick1 - zsp_tickP))
                    zsp_susp=0; [ "$zsp_dup" -ge 3 ] && [ $((zsp_dtk * 2)) -lt $((zsp_dup * 100 * zsp_ncpu)) ] && zsp_susp=1
                    if [ $((zsp_tick1 - zsp_tick0)) -lt "${SLEEP_STUCK_MIN_TICK:-50}" ]; then
                        # CPU 基本没走 tick：深度休眠，绝不误触发强制唤醒（防整晚 12%/h 掉电）
                        zsp_to_n=0; zsp_unk_n=0
                    elif [ "$zsp_susp" = 1 ]; then
                        t "sleep: lipc timeout right after suspend, not counted"
                        zsp_to_n=0; zsp_unk_n=0
                    elif sleep_usb_recent; then
                        t "sleep: lipc timeout near USB event, not counted"
                        zsp_to_n=0; zsp_unk_n=0
                    else
                        zsp_to_n=$((zsp_to_n + 1)); zsp_unk_n=0
                        if [ "$zsp_to_n" -ge 2 ]; then
                            zsp_ss=$(zd_timeout 5 lipc-get-prop com.lab126.powerd isScreenSaver 2>/dev/null | tr -d ' \r\n')
                            if [ "$zsp_ss" = 0 ]; then
                                t "sleep: lipc timeout (${zsp_to_n}x) but isScreenSaver=0; waking"
                                zsp_stuck_t0=; zsp_to_n=0; rm -f "$W/sleep.powerd_stuck"
                                sleep_apply active; return 0
                            fi
                            # powerd 连 isScreenSaver 也答不上来、CPU 醒着、连续超时：powerd 卡死，兜底强制唤醒
                            if [ "$zsp_ss" != 1 ] && [ "$zsp_to_n" -ge "${SLEEP_STUCK_WAKE_N:-4}" ]; then
                                t "sleep: powerd unresponsive (${zsp_to_n}x lipc timeouts, CPU awake, isScreenSaver=${zsp_ss:-err}); forcing wake"
                                zsp_stuck_t0=; zsp_to_n=0; touch "$W/sleep.powerd_stuck"
                                sleep_apply active; return 0
                            fi
                            if [ "$zsp_to_n" -eq 2 ] || [ $((zsp_to_n % 10)) -eq 0 ]; then
                                t "sleep: lipc timeout (${zsp_to_n}x) in saver (isScreenSaver=${zsp_ss:-err}); staying in saver"
                            fi
                        fi
                    fi
                fi ;;
            *)
                zsp_unk_n=$((zsp_unk_n + 1)); zsp_to_n=0
                zsp_ss=$(zd_timeout 5 lipc-get-prop com.lab126.powerd isScreenSaver 2>/dev/null | tr -d ' \r\n')
                if [ -n "$zsp_raw" ] && [ "$zsp_unk_n" -ge 2 ] && [ "$zsp_ss" = 0 ]; then
                    usleep 500000 2>/dev/null || sleep 1
                    zsp_ss2=$(zd_timeout 5 lipc-get-prop com.lab126.powerd isScreenSaver 2>/dev/null | tr -d ' \r\n')
                    if [ "$zsp_ss2" = 0 ] && [ "$(sleep_state)" != saver ]; then
                        t "sleep: unrecognized powerd state '${zsp_raw}' (${zsp_unk_n}x) and isScreenSaver=0; waking"
                        zsp_stuck_t0=; zsp_unk_n=0; rm -f "$W/sleep.powerd_stuck"
                        sleep_apply active; return 0
                    fi
                fi
                if [ "$zsp_unk_n" -eq 1 ] || [ $((zsp_unk_n % 10)) -eq 0 ]; then
                    t "sleep: unrecognized powerd state '${zsp_raw:-empty}' (${zsp_unk_n}x, isScreenSaver=${zsp_ss:-err}); staying in saver"
                fi ;;
        esac
    done
    return 1
}

sleep_watch() {
    rm -f "$W/sleep.cur"
    _me=$(exec sh -c 'echo $PPID')
    _s=$(sleep_state); [ -n "$_s" ] && sleep_apply "$_s"
    _fifo="$W/sleep.ev.$_me"
    if [ "${SLEEP_POLL:-0}" != 1 ] && command -v lipc-wait-event >/dev/null 2>&1 && { rm -f "$_fifo"; mkfifo "$_fifo" 2>/dev/null; }; then
        while [ -f "$W/sleep.pid" ] && kill -0 "$_me" 2>/dev/null; do
            _zcur=; read -r _zcur < "$W/sleep.cur" 2>/dev/null
            if [ "$_zcur" = saver ] || [ -f "$W/saver_frozen" ]; then
                sleep_poll_saver || break
                continue
            fi
            _zto=${SLEEP_RESUB:-60}
            rm -f "$_fifo"; mkfifo "$_fifo" 2>/dev/null || break
            exec 3<>"$_fifo"
            sleep_uptime; _zt0=$zsl_now
            ( lipc-wait-event com.lab126.powerd goingToScreenSaver,outOfScreenSaver,wakeupFromSuspend,exitingScreenSaver </dev/null >&3 2>/dev/null; echo __EOF__ >&3 ) </dev/null >/dev/null 2>&1 &
            _lw=$!
            ( sleep "$_zto"; echo __TICK__ >&3 ) </dev/null >/dev/null 2>&1 &
            _kp=$!
            _zgot_ev=0; _zeof=0; _zwake=0
            while read -r _ev _ <&3; do
                kill -0 "$_me" 2>/dev/null || break
                case "$_ev" in
                    goingToScreenSaver)
                        _zgot_ev=1; rm -f "$W/sleep.powerd_stuck"; sleep_apply saver; break ;;
                    outOfScreenSaver|exitingScreenSaver)
                        _zgot_ev=1; rm -f "$W/sleep.powerd_stuck"; sleep_apply active; break ;;
                    wakeupFromSuspend)
                        _zgot_ev=1; _zwake=1
                        for _zw in 1 2 3; do
                            [ "$(sleep_state)" = active ] && { sleep_apply active; _zwake=0; break; }
                            usleep 300000 2>/dev/null || sleep 1
                        done
                        break ;;
                    __TICK__) break ;;
                    __EOF__) _zeof=1; break ;;
                esac
            done
            for _kc in $(pgrep -P "$_kp" 2>/dev/null) $(pgrep -P "$_lw" 2>/dev/null); do kill -9 "$_kc" 2>/dev/null || true; done
            kill -9 "$_kp" "$_lw" 2>/dev/null || true
            wait "$_kp" "$_lw" 2>/dev/null || true
            exec 3>&-
            [ -f "$W/sleep.pid" ] || break
            # 未收到有效事件且订阅立即异常退出（__EOF__ 且 <2s）时指数退避 2..60s
            sleep_uptime; _zt1=$zsl_now
            if [ "$_zgot_ev" = 1 ] || [ "$_zeof" != 1 ] || [ $((_zt1 - _zt0)) -ge 2 ]; then
                _zback=2
            else
                sleep "${_zback:-2}"; _zback=$(( ${_zback:-2} * 2 )); [ "$_zback" -le 60 ] || _zback=60
            fi
            [ -f "$W/sleep.pid" ] || break
            # 明确事件处理完后跳过即时核对，避免 KPW4 刚唤醒时 state 短暂停在 screenSaver 被误拉回屏保
            if [ "$_zgot_ev" != 1 ] || [ "$_zwake" = 1 ]; then
                sleep_reconcile
            fi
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
    rm -rf "$W/sleep.lock"
}
