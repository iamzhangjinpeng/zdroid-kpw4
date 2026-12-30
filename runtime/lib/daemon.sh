# SPDX-License-Identifier: GPL-3.0-or-later
# ZDroid KPW4 — 超轻看门狗（60s 周期、零 dumpsys window）、积极 Wi-Fi 省电与 cmd FIFO 监听

# --- 1. 状态写入（仅在面板请求时按需执行，平时零轮询）---
# 注意：KPW4 的 max77796-battery/uevent 超过 28 行，严禁写入 change（会导致原生 powerd 堆越界 SIGABRT）
status_write() {
    _svc=com.lab126.powerd
    _bat=$(lipc-get-prop "$_svc" battLevel 2>/dev/null)
    _chg=$(lipc-get-prop "$_svc" isCharging 2>/dev/null)
    _fl=$(lipc-get-prop "$_svc" flIntensity 2>/dev/null)
    _flmax=$(lipc-get-prop "$_svc" flMaxIntensity 2>/dev/null)
    _wifi=$(wifi_state)
    _wname=
    [ "$_wifi" = 1 ] && _wname=$(wifi_ssid)
    _mem=$(awk '/^MemAvailable:/{a=$2} /^MemFree:/{f=$2} /^Cached:/{c=$2} END{print int((a ? a : f + c) / 1024)}' /proc/meminfo 2>/dev/null)
    _disk=$(df -Pm "$SYS" 2>/dev/null | awk 'NR==2 {print $4}')
    read -r _seq _ < /proc/uptime 2>/dev/null
    _st_tmp="$X/ctl/status.tmp.$(exec sh -c 'echo $PPID')"
    {
        echo "status_seq=${_seq:-0}"
        echo "battery=${_bat:-0}"
        echo "charging=${_chg:-0}"
        echo "light=${_fl:-0}"
        echo "lightmax=${_flmax:-24}"
        echo "haslight=1"
        echo "haswarmth=0"
        echo "warmth=0"
        echo "wifi=${_wifi:-0}"
        echo "wifissid=${_wname}"
        echo "invert=${KFB_INVERT:-0}"
        echo "directboot=0"
        echo "minibuild=kpw4-1.1.3"
        echo "memfree_mb=${_mem:-0}"
        echo "memavail_mb=${_mem:-0}"
        echo "diskfree_mb=${_disk:-0}"
        echo "turbo=1"
    } > "$_st_tmp" && chmod 644 "$_st_tmp" && mv -f "$_st_tmp" "$X/ctl/status" || rm -f "$_st_tmp"
}

# --- 2. 面板/配置热应用 ---
settings_apply_live() {
    _sf="$W/settings.apply.$$"
    mv -f "$X/home/settings.new" "$_sf" 2>/dev/null || mv -f "$X/ctl/settings.new" "$_sf" 2>/dev/null || return 0
    if [ -s "$_sf" ]; then
        while IFS='=' read -r _k _v; do
            case "$_k" in
                KFB_ROTATE)
                    case "$_v" in 0|90|180|270) zd_conf_set "$USER_CONF" "$_k" "$_v" || true ;; esac ;;
                KFB_SMOOTH|KFB_CONTRAST|KFB_FLASH|KFB_INVERT|KFB_LIGHTF|KFB_DARKEN|KFB_MODE|KFB_SETTLE|KFB_HOLD|KFB_ANIM_MODE|KINDLE_UI|BOOST_MS)
                    case "$_v" in ''|*[!0-9A-Za-z._]*) continue ;; esac
                    zd_conf_set "$USER_CONF" "$_k" "$_v" || true ;;
            esac
        done < "$_sf"
    fi
    rm -f "$_sf"
    _old_rot=$(cat "$W/rotate" 2>/dev/null || echo 0)
    case "$_old_rot" in 0|90|180|270) ;; *) _old_rot=0 ;; esac
    zd_load_conf
    case "${KFB_ROTATE:-0}" in 0|90|180|270) ;; *) KFB_ROTATE=0 ;; esac
    settings_publish
    gestures_write
    epd_send SET "$KFB_CONTRAST" 0 "$KFB_FLASH" "$KFB_INVERT" "$KFB_MODE" "$KFB_SETTLE" "${KFB_LIGHTF:-0}" "${KFB_DARKEN:-0}" || true
    epd_send HOLD "${KFB_HOLD:-0}" || true
    if [ "${KFB_ROTATE:-0}" != "$_old_rot" ]; then
        if [ $(( (KFB_ROTATE - _old_rot) % 180 )) -eq 0 ]; then
            epd_send ROT "${KFB_ROTATE:-0}" || true
            echo "${KFB_ROTATE:-0}" > "$W/rotate"
        else
            t "rotate: $_old_rot -> $KFB_ROTATE requires container restart"
            do_restart
        fi
    fi
}

# --- 3. 返回 Kindle / 彻底关闭 / 重启 ---
do_exit() {
    touch "$W/exit.ack" 2>/dev/null || true
    if ! mkdir "$W/exiting" 2>/dev/null; then
        _ex_pid=$(cat "$W/exiting/pid" 2>/dev/null)
        if [ -n "$_ex_pid" ] && kill -0 "$_ex_pid" 2>/dev/null; then return 0; fi
        rm -rf "$W/exiting" 2>/dev/null || true
        mkdir "$W/exiting" 2>/dev/null || return 0
    fi
    echo $$ > "$W/exiting/pid" 2>/dev/null || true
    exec 3>&- 2>/dev/null || true
    zd_load_conf
    t "daemon: return to kindle requested (RETURN_MODE=$RETURN_MODE)"

    # 尚未开机完成时直接彻底停止，不冻结半截系统
    if [ ! -f "$W/booted" ]; then
        exec >>/tmp/zdroid-kpw4-stop.log 2>&1
        ZD="$ZD" sh "$ZD/runtime/zdroid-stop.sh" >/dev/null 2>&1
        exit 0
    fi

    if [ "$RETURN_MODE" = freeze ]; then
        touch "$X/ctl/sleep"
        if android_freeze; then
            touch "$W/frozen"
            alive "$W/watchdog.pid" && kill "$(cat "$W/watchdog.pid")" 2>/dev/null || true
            rm -f "$W/watchdog.pid"
            _me_pid=$(exec sh -c 'echo $PPID')
            if alive "$W/cmd.pid"; then
                _cpid=$(cat "$W/cmd.pid" 2>/dev/null)
                [ -n "$_cpid" ] && [ "$_cpid" != "$_me_pid" ] && [ "$_cpid" != "$$" ] && kill "$_cpid" 2>/dev/null || true
            fi
            rm -f "$W/cmd.pid"
            kpw4_cpu_tune_restore
            kpw4_cpu_restore
            input_release
            wifi_restore_iface
            sleep_watch_stop
            kpw4_dedup_stop
            alive "$W/minipanel.pid" && kill "$(cat "$W/minipanel.pid")" 2>/dev/null || true
            rm -f "$W/minipanel.pid"
            framework_start
            userstore_check freeze
            t "daemon: frozen & returned to kindle bookshelf"
            exit 0
        fi
        t "daemon: freeze failed, falling back to full stop"
    fi

    exec >>/tmp/zdroid-kpw4-stop.log 2>&1
    ZD="$ZD" sh "$ZD/runtime/zdroid-stop.sh" >/dev/null 2>&1
    exit 0
}

do_stop() {
    t "daemon: full stop requested"
    exec 3>&- 2>/dev/null || true
    exec >>/tmp/zdroid-kpw4-stop.log 2>&1
    ZD="$ZD" sh "$ZD/runtime/zdroid-stop.sh" >/dev/null 2>&1
    exit 0
}

do_restart() {
    t "daemon: restart requested"
    touch "$W/restarting"
    exec 3>&- 2>/dev/null || true
    exec >>/tmp/zdroid-kpw4-stop.log 2>&1
    ZD="$ZD" sh "$ZD/runtime/zdroid-stop.sh" >/dev/null 2>&1
    ZD="$ZD" sh "$ZD/runtime/zdroid-start.sh" </dev/null >/dev/null 2>&1 &
    exit 0
}

# --- 4. 积极 Wi-Fi 省电（阅读无大流量时强制开启 wlan0 power_save）---
wifi_powersave_tick() {
    [ "${AUTOWIFI_PS:-1}" = 1 ] || return 0
    [ -d /sys/class/net/wlan0 ] || return 0
    read -r _now _ < /proc/uptime 2>/dev/null; _now=${_now%%.*}
    read -r _rx < /sys/class/net/wlan0/statistics/rx_bytes 2>/dev/null || _rx=0
    read -r _tx < /sys/class/net/wlan0/statistics/tx_bytes 2>/dev/null || _tx=0
    _tot=$((_rx + _tx))
    _pt=0; _pb=$_tot
    [ -r "$W/wifi.stat" ] && read -r _pt _pb _ < "$W/wifi.stat"
    echo "$_now $_tot" > "$W/wifi.stat"
    _dt=$((_now - _pt))
    [ "$_dt" -gt 0 ] || return 0
    _bps=$(( (_tot - _pb) / _dt ))

    if [ "$_bps" -lt 4096 ]; then
        if command -v iw >/dev/null 2>&1; then
            iw dev wlan0 set power_save on 2>/dev/null || true
        else
            iwconfig wlan0 power on 2>/dev/null || true
        fi
        # 可选：离线看已缓存书籍时空闲 N 分钟自动关闭 Wi-Fi 射频
        if [ "${WIFI_IDLE_OFF_MIN:-0}" -gt 0 ] 2>/dev/null && [ "$(wifi_state)" = 1 ]; then
            [ -f "$W/wifi.idle0" ] || echo "$_now" > "$W/wifi.idle0"
            _i0=$(cat "$W/wifi.idle0" 2>/dev/null || echo "$_now")
            if [ $((_now - _i0)) -ge $((WIFI_IDLE_OFF_MIN * 60)) ]; then
                wifi_set 0
                rm -f "$W/wifi.idle0"
                t "wifi: idle ${WIFI_IDLE_OFF_MIN}m -> turned off for battery"
            fi
        fi
    else
        rm -f "$W/wifi.idle0"
    fi
}

# --- 4b. Wi-Fi 唤醒重连与 hostnet 假连接自愈（针对 KPW4 hostnet 唤醒重建 wlan0 导致 Android 断网）---
net_host_up() {
    if [ -r /sys/class/net/wlan0/operstate ]; then
        read -r _nh_op < /sys/class/net/wlan0/operstate 2>/dev/null || _nh_op=
        case "$_nh_op" in down|dormant|notpresent) return 1 ;; esac
    fi
    if command -v ip >/dev/null 2>&1; then
        ip -4 addr show dev wlan0 2>/dev/null \
            | awk '$1 == "inet" && $2 !~ /^(0\.|127\.|169\.254\.)/ { f=1; exit } END { exit !f }'
    else
        ifconfig wlan0 2>/dev/null \
            | awk '/inet addr:/ { sub(/.*inet addr:/, ""); sub(/[[:space:]].*/, ""); if ($0 !~ /^(0\.|127\.|169\.254\.)/) { f=1; exit } } END { exit !f }'
    fi
}

hostnet_eth_kick() {
    [ -f "$W/booted" ] && [ ! -f "$W/frozen" ] && [ ! -f "$W/saver_frozen" ] || return 1
    _hk_s=$(adb_sh_t 10 'dumpsys ethernet' 2>/dev/null | tr -d '\r')
    printf '%s\n' "$_hk_s" | grep -q 'Link state: down' || printf '%s\n' "$_hk_s" | grep -q 'NetworkAgent: null' || return 1
    printf '%s\n' "$_hk_s" | grep -q 'IP assignment: DHCP' && printf '%s\n' "$_hk_s" | grep -q 'Proxy settings: NONE' || return 1
    adb_sh_t 10 'service call ethernet 2 i32 1 s16 UNASSIGNED s16 NONE' >/dev/null 2>&1 || true
    sleep 2
    adb_sh_t 10 'service call ethernet 2 i32 1 s16 DHCP s16 NONE' >/dev/null 2>&1 || true
    t "net: android ethernet stuck ($(printf '%s\n' "$_hk_s" | grep -m1 -E 'Link state|NetworkAgent' | sed 's/^ *//')), restarted"
    return 0
}

wifi_wake_heal_bg() { # resume | user
    [ -f "$W/booted" ] || return 0
    alive "$W/netheal.pid" && return 0
    # 唤醒恢复与面板 Wi-Fi 开关可能同时触发：用独占创建串行化，避免启动两个 healer
    if ! ( set -C; : > "$W/netheal.start" ) 2>/dev/null; then
        _nh_ls=$(stat -c %Y "$W/netheal.start" 2>/dev/null)
        _nh_ln=$(date +%s 2>/dev/null)
        case "$_nh_ls" in ''|*[!0-9]*) return 0 ;; esac
        case "$_nh_ln" in ''|*[!0-9]*) return 0 ;; esac
        [ "$_nh_ln" -gt "$_nh_ls" ] 2>/dev/null && [ $((_nh_ln - _nh_ls)) -gt 10 ] || return 0
        rm -f "$W/netheal.start" 2>/dev/null || return 0
        ( set -C; : > "$W/netheal.start" ) 2>/dev/null || return 0
    fi
    _nh_why=${1:-resume}
    (
        _nh_me=$(exec sh -c 'echo $PPID')
        echo "$_nh_me" > "$W/netheal.pid"
        rm -f "$W/netheal.start" 2>/dev/null || true
        trap '[ "$(cat "$W/netheal.pid" 2>/dev/null)" = "'"$_nh_me"'" ] && rm -f "$W/netheal.pid"' EXIT
        if [ "$_nh_why" = resume ] && ! net_host_up; then
            if [ -f "$W/wifi.useroff" ]; then
                # 陈旧的 useroff（Android 里关过、之后在 Kindle 原生设置里重新打开）不能压住自愈
                [ "$(wifi_state 2>/dev/null)" = 1 ] && rm -f "$W/wifi.useroff" || exit 0
            fi
            [ "$(wifi_state 2>/dev/null)" != 1 ] && [ ! -f "$W/wifi.wason" ] && exit 0
        fi
        _nh_nudged=0; _nh_busy=0; _nh_lastn=-10; _nh_i=0
        while ! net_host_up && [ "$_nh_i" -lt 15 ]; do
            [ ! -f "$W/frozen" ] && [ ! -f "$W/saver_frozen" ] && [ "$(cat "$W/sleep.cur" 2>/dev/null)" != saver ] || exit 0
            if [ "$_nh_why" = resume ] && [ "$_nh_nudged" -lt 3 ]; then
                _nh_wpa=
                command -v wpa_cli >/dev/null 2>&1 && _nh_wpa=$(zd_timeout 2 wpa_cli -i wlan0 status 2>/dev/null | sed -n 's/^wpa_state=//p' | head -n 1)
                _nh_cm=
                [ -z "$_nh_wpa" ] && _nh_cm=$(zd_timeout 2 lipc-get-prop -s com.lab126.wifid cmState 2>/dev/null)
                _nh_assoc=0
                case "$_nh_wpa" in SCANNING|AUTHENTICATING|ASSOCIATING|ASSOCIATED|4WAY_HANDSHAKE|GROUP_HANDSHAKE|COMPLETED) _nh_assoc=1 ;; esac
                case "$_nh_cm" in CONNECTING|PENDING|ASSOCIATING) _nh_assoc=1 ;; esac
                if [ "$_nh_assoc" = 1 ]; then
                    _nh_busy=$((_nh_busy + 1))
                else
                    _nh_busy=0
                fi
                if { [ "$_nh_assoc" = 0 ] && [ $((_nh_i - _nh_lastn)) -ge 5 ]; } \
                   || { [ "$_nh_nudged" = 0 ] && [ "$_nh_busy" -gt 5 ]; }; then
                    _nh_nudged=$((_nh_nudged + 1)); _nh_lastn=$_nh_i
                    if [ "$(wifi_state 2>/dev/null)" = 1 ]; then
                        t "net(resume): wifi down (${_nh_wpa:-${_nh_cm:-idle}}), nudging wifid/cmd (#$_nh_nudged)"
                        zd_timeout 5 lipc-set-prop com.lab126.cmd ensureConnection "wifi" >/dev/null 2>&1 || true
                        zd_timeout 5 lipc-set-prop -i com.lab126.wifid enable 1 >/dev/null 2>&1 || true
                    elif [ -f "$W/wifi.wason" ] && [ ! -f "$W/wifi.useroff" ]; then
                        t "net(resume): wifi was on before sleep, re-enabling"
                        wifi_set 1
                        zd_timeout 5 lipc-set-prop -i com.lab126.wifid enable 1 >/dev/null 2>&1 || true
                        zd_timeout 5 lipc-set-prop com.lab126.cmd ensureConnection "wifi" >/dev/null 2>&1 || true
                    fi
                fi
            fi
            sleep 2
            _nh_i=$((_nh_i + 1))
        done
        [ ! -f "$W/frozen" ] && [ ! -f "$W/saver_frozen" ] && [ "$(cat "$W/sleep.cur" 2>/dev/null)" != saver ] || exit 0
        rm -f "$W/wifi.wason"
        if net_host_up; then
            # 唤醒分步解冻期间 system_server 前 3 秒尚在冻结，稍等再查 dumpsys ethernet 避免抢占解冻
            [ "$_nh_why" = resume ] && [ "$_nh_i" -eq 0 ] && sleep 4
            [ ! -f "$W/frozen" ] && [ ! -f "$W/saver_frozen" ] && [ "$(cat "$W/sleep.cur" 2>/dev/null)" != saver ] || exit 0
            type hostnet_write >/dev/null 2>&1 && hostnet_write >/dev/null 2>&1 || true
            hostnet_eth_kick || true
            status_write >/dev/null 2>&1 || true
        fi
    ) </dev/null >>"$LOG" 2>&1 3>&- &
    # 等子 shell 写好 netheal.pid 再返回，避免并发调用或紧接着的 stop 看不到实例
    _nh_w=0
    while [ "$_nh_w" -lt 10 ] && [ -f "$W/netheal.start" ] && ! alive "$W/netheal.pid"; do
        usleep 20000 2>/dev/null || break
        _nh_w=$((_nh_w + 1))
    done
    rm -f "$W/netheal.start" 2>/dev/null || true
}

# --- 5. vdmemd 启动与宿主进程 OOM 保护 ---
vdmemd_start() {
    [ -x "$ZD/bin/vdmemd" ] && ! alive "$W/vdmemd.pid" || return 0
    # VDMEMD=0：单应用阅读场景可整体关闭内存守护（上游 Mini 默认关；省下 /proc 轮询的单核开销，lmkd 仍正常工作）
    [ "${VDMEMD:-1}" = 0 ] && { t "vdmemd: disabled by VDMEMD=0"; return 0; }
    _pkg=${WEREAD_PKG:-com.tencent.weread.eink}
    _ex="${_pkg},com.zdroid.home"
    # vdmemd.c L164 默认指向 /dev/shm/veradroid/kfb/touch_ts；L434 对空串直接 return 0，显式传空串避免 2s 轮询与误开 compact
    _tts=""
    [ "${VDMEMD_COMPACT:-0}" = 1 ] && _tts="$X/touch_ts"
    ( cd / && exec env VDMEMD_FREEZE=1 VDMEMD_PARASITE=1 \
        VDMEMD_EXCLUDE="$_ex" IDLE_FREEZE_EXCLUDE="$_ex" \
        "$ZD/bin/vdmemd" -w "$W" -x "$X" -i "${VDMEMD_INTERVAL_MS:-1000}" --touch-ts "$_tts" ) </dev/null >>"$W/vdmemd.log" 2>&1 3>&- &
    echo $! > "$W/vdmemd.pid"
}

host_oom_protect() {
    # 必须用 _hp。以前写进 _p，和看门狗的 init 进程号是同一个变量。
    for _n in cmd watchdog sleep input epd vdkaf shutw vdmemd dedup; do
        _hp=$(cat "$W/$_n.pid" 2>/dev/null)
        [ -n "$_hp" ] && [ -w "/proc/$_hp/oom_score_adj" ] && echo -800 > "/proc/$_hp/oom_score_adj" 2>/dev/null || true
    done
}

# --- 6. 命令 FIFO 监听（兼容 MiniPanelActivity 与 zdroid-action.sh）---
cmd_listen() {
    _fifo="$X/ctl/cmd"
    rm -f "$_fifo"
    mkfifo -m 666 "$_fifo" || return 1
    kfb_home_chown
    exec 3<>"$_fifo"
    while read -r _line <&3; do
        _c=${_line%% *}
        case "$_line" in *" "*) _a=${_line#* } ;; *) _a= ;; esac
        case "$_c" in
            exit)   do_exit ;;
            stop)   do_stop ;;
            restart) do_restart ;;
            clear)  epd_send FULL || true ;;
            invert)
                _nv=1; [ "${KFB_INVERT:-0}" = 1 ] && _nv=0
                echo "KFB_INVERT=$_nv" > "$X/ctl/settings.new"
                settings_apply_live
                epd_send FULL || true
                status_write ;;
            status) ( status_write ) </dev/null >/dev/null 2>&1 3>&- & ;;
            home_check)
                _hmt=$_a
                case "$_hmt" in ''|*[!0-9A-Za-z_-]*) _hmt=0 ;; esac
                printf '%s\n' "$_hmt" > "$X/ctl/mem_hint.req" 2>/dev/null || true
                ( weread_mem_hint "$_hmt" ) </dev/null >>"$LOG" 2>&1 3>&- & ;;
            weread_close)
                ( _tok=$_a
                  case "$_tok" in ''|*[!0-9A-Za-z_-]*) _tok=0 ;; esac
                  weread_close_bg "$_tok" ) </dev/null >>"$LOG" 2>&1 3>&- & ;;
            apply)  settings_apply_live; status_write ;;
            light)
                case "$_a" in
                    ''|*[!0-9]*) ;;
                    *)
                        zd_timeout 5 lipc-set-prop -i com.lab126.powerd flAuto 0 2>/dev/null || true
                        zd_timeout 5 lipc-set-prop -i com.lab126.powerd flIntensity "$_a" 2>/dev/null || true
                        ( status_write ) </dev/null >/dev/null 2>&1 3>&- & ;;
                esac ;;
            wifi)
                case "$_a" in
                    0) touch "$W/wifi.useroff" 2>/dev/null || true; wifi_set 0; status_write ;;
                    1) rm -f "$W/wifi.useroff" 2>/dev/null || true; wifi_set 1; status_write; wifi_wake_heal_bg user ;;
                esac ;;
            panel)
                if [ "${NATIVE_PANEL:-0}" = 1 ] && [ -x "$ZD/bin/vdminipanel" ] && ! alive "$W/minipanel.pid"; then
                    ( status_write
                      _np_touch=$(awk '/^N: Name="veradroid-touch"/{m=1;next} /^$/{m=0} m && /^H: Handlers=/{for(i=1;i<=NF;i++) if(match($i, /event[0-9]+$/)){print "/dev/input/" substr($i, RSTART); exit}}' /proc/bus/input/devices 2>/dev/null)
                      if [ -n "$_np_touch" ] && [ -c "$_np_touch" ]; then
                          _had_sl=0; [ -f "$X/ctl/sleep" ] && _had_sl=1
                          touch "$X/ctl/sleep" 2>/dev/null
                          "$ZD/bin/vdminipanel" panel --touch "$_np_touch" --require-grab --cmd-fifo "$X/ctl/cmd" --timeout 15 >>"$W/minipanel.log" 2>&1 || true
                          rm -f "$W/minipanel.pid"
                          if [ ! -d "$W/exiting" ]; then
                              [ "$_had_sl" = 0 ] && rm -f "$X/ctl/sleep" 2>/dev/null
                              [ ! -f "$X/ctl/sleep" ] && [ ! -f "$W/frozen" ] && [ ! -f "$W/saver_frozen" ] && epd_send FULL || true
                          fi
                      else
                          echo "[$(date +%T)] panel: veradroid-touch not found" >>"$W/minipanel.log"
                          rm -f "$W/minipanel.pid"
                      fi ) </dev/null >/dev/null 2>&1 3>&- &
                    echo $! > "$W/minipanel.pid"
                elif [ "${NATIVE_PANEL:-0}" != 1 ]; then
                    # ZDroidHome 中文悬浮面板：$X/home/act.panel 由 FileObserver 瞬时消费，0.4s 未消费则 am start 兜底
                    ( status_write
                      usleep 400000 2>/dev/null || sleep 1
                      if [ -f "$X/home/act.panel" ]; then
                          rm -f "$X/home/act.panel"
                          adb_sh_t 8 'am start -n com.zdroid.home/.PanelActivity' >/dev/null 2>&1 || true
                      fi ) </dev/null >/dev/null 2>&1 3>&- &
                fi ;;
            full)
                epd_send FULL || true ;;
            fl_up|fl_down)
                _fl_p=com.lab126.powerd
                _fl_c=$(zd_timeout 5 lipc-get-prop "$_fl_p" flIntensity 2>/dev/null || echo 0)
                _fl_m=$(zd_timeout 5 lipc-get-prop "$_fl_p" flMaxIntensity 2>/dev/null || echo 24)
                case "$_fl_c" in ''|*[!0-9]*) _fl_c=0 ;; esac
                case "$_fl_m" in ''|*[!0-9]*) _fl_m=24 ;; esac
                [ "$_c" = fl_up ] && _fl_n=$((_fl_c + 1)) || _fl_n=$((_fl_c - 1))
                [ "$_fl_n" -lt 0 ] && _fl_n=0; [ "$_fl_n" -gt "$_fl_m" ] && _fl_n=$_fl_m
                zd_timeout 5 lipc-set-prop -i "$_fl_p" flAuto 0 2>/dev/null || true
                zd_timeout 5 lipc-set-prop -i "$_fl_p" flIntensity "$_fl_n" 2>/dev/null || true
                ( status_write ) </dev/null >/dev/null 2>&1 3>&- & ;;
            mode_hd)
                printf 'KFB_SMOOTH=3\nKFB_MODE=1\nKFB_HOLD=0\nKFB_SETTLE=24\n' > "$X/ctl/settings.new"
                settings_apply_live
                epd_send FULL || true
                status_write ;;
            mode_fast)
                printf 'KFB_SMOOTH=1\nKFB_MODE=2\nKFB_HOLD=0\nKFB_SETTLE=18\n' > "$X/ctl/settings.new"
                settings_apply_live
                status_write ;;
            mode_clear)
                printf 'KFB_SMOOTH=0\nKFB_MODE=0\nKFB_HOLD=0\nKFB_SETTLE=18\n' > "$X/ctl/settings.new"
                settings_apply_live
                epd_send FULL || true
                status_write ;;
            panel_android)
                # 兜底：若点了 vdminipanel 底部 Full Panel，则切换夜间反色并整屏刷新
                _nv=1; [ "${KFB_INVERT:-0}" = 1 ] && _nv=0
                echo "KFB_INVERT=$_nv" > "$X/ctl/settings.new"
                settings_apply_live
                status_write ;;
            mini-clean-cache)
                ( _tok=$_a
                  case "$_tok" in ''|*[!0-9A-Za-z_-]*) _tok=$(date +%s 2>/dev/null || echo 0) ;; esac
                  _ct="$X/ctl/mini-clean.result.tmp.$(exec sh -c 'echo $PPID')"
                  rm -f "$X/ctl/mini-clean.result"
                  _mb=$(weread_clean_cache)
                  printf 'OK|%s|%s\n' "$_mb" "$_tok" > "$_ct" && chmod 644 "$_ct" \
                      && mv -f "$_ct" "$X/ctl/mini-clean.result" || rm -f "$_ct"
                  status_write ) </dev/null >/dev/null 2>&1 3>&- & ;;
            uninstall)
                ( _upkg=${_a%% *}
                  case "$_a" in *" "*) _tok=${_a#* } ;; *) _tok= ;; esac
                  case "$_tok" in ''|*[!0-9A-Za-z_-]*) _tok=$(date +%s 2>/dev/null || echo 0) ;; esac
                  _ut="$X/ctl/uninstall.result.tmp.$(exec sh -c 'echo $PPID')"
                  rm -f "$X/ctl/uninstall.result"
                  if apk_is_user_pkg "$_upkg"; then
                      t "daemon: uninstalling user package $_upkg"
                      if [ "$_upkg" = "${WEREAD_PKG:-com.tencent.weread.eink}" ]; then
                          weread_umount_ns_tmpfs
                      fi
                      _ures=$(adb_sh_t 60 "pm uninstall $_upkg" 2>&1 || true)
                      case "$_ures" in
                          *Success*)
                              t "daemon: uninstalled $_upkg OK"
                              if [ "$_upkg" = "${WEREAD_PKG:-com.tencent.weread.eink}" ]; then
                                  rm -f "$SYS/data/.zd-slim-vc" "$SYS/data/.zd-slim-vc2" "$SYS/data/.zd-aot.ts" "$SYS/data/.zd-aot.pb" "$SYS/data/.zd-aot.warmup" "$SYS/data/.zd-aot-v2" \
                                        "$W/weread.act" "$W/aot.done" 2>/dev/null || true
                              fi
                              printf 'OK|%s|%s\n' "$_upkg" "$_tok" > "$_ut" ;;
                          *)
                              t "daemon: uninstall $_upkg FAILED: $(printf '%s' "$_ures" | tr '\r\n' ' ' | cut -c1-120)"
                              printf 'ERR|%s|%s\n' "$_upkg" "$_tok" > "$_ut" ;;
                      esac
                  else
                      t "daemon: refused uninstall for non-user/invalid package '$_upkg'"
                      printf 'ERR|%s|%s\n' "$_upkg" "$_tok" > "$_ut"
                  fi
                  chmod 644 "$_ut" 2>/dev/null || true
                  mv -f "$_ut" "$X/ctl/uninstall.result" 2>/dev/null || rm -f "$_ut"
                  status_write ) </dev/null >>"$LOG" 2>&1 3>&- & ;;
            aot)
                ( ZD="$ZD" sh "$ZD/runtime/zdroid-aot.sh" compile ) </dev/null >>"$LOG" 2>&1 3>&- & ;;
        esac
    done
}

# --- 6b. /var（Kindle 64 MB tmpfs）防爆：对齐上游 Mini 0.4.60 var_guard ---
# 长期不回 Kindle（tmd 被停）时 fastmetrics 每 10 分钟往 /var/tmp/fm-out-<毫秒> 写约 150 KB 遥测，只进不出；
# /var 写满后日志/停止脚本/upstart 状态文件全部失败。用到 70% 时从最旧删起降到 60% 以下，保留最新 20 个，只删这一种遥测缓存。
var_used() { df -k /var 2>/dev/null | awk 'NR == 2 { sub("%", "", $5); print $5 + 0 }'; }
var_guard() {
    _vu0=$(var_used); [ "${_vu0:-0}" -ge 70 ] 2>/dev/null || return 0
    _vl=$(ls /var/tmp 2>/dev/null | grep '^fm-out-[0-9]*$' | sort)
    _vc=$(printf '%s\n' "$_vl" | grep -c .); [ "${_vc:-0}" -gt 20 ] 2>/dev/null || return 0
    _vn=0
    for _vf in $(printf '%s\n' "$_vl" | head -n $((_vc - 20))); do
        [ -f "/var/tmp/$_vf" ] && [ ! -L "/var/tmp/$_vf" ] || continue
        rm -f "/var/tmp/$_vf"; _vn=$((_vn + 1))
        [ $((_vn % 10)) = 0 ] && [ "$(var_used)" -lt 60 ] 2>/dev/null && break
    done
    t "var: /var was ${_vu0}% full: removed $_vn old Kindle metrics batches (/var/tmp/fm-out-*), now $(var_used)%"
}

# --- 7. 超轻看门狗（60s 周期，彻底移除 dumpsys window 与高频 fork）---
# 触摸前端意外退出：重启 input_start，并把新 uinput 设备节点建成容器 /dev/input/event20+（Android EventHub 只在目录出现新文件时重开设备）
input_watchdog_restart() {
    _ir_n=$(cat "$W/input.restarts" 2>/dev/null || echo 0)
    if [ "${_ir_n:-0}" -ge 3 ] 2>/dev/null; then return 0; fi
    echo $((_ir_n + 1)) > "$W/input.restarts" 2>/dev/null || true
    t "watchdog: touch front end died, restarting ($((_ir_n + 1))/3); last log: $(tail -n 2 "$W/input.log" 2>/dev/null | tr '\n' ' ')"
    cp -f "$W/input.log" "$W/input.log.crashed" 2>/dev/null || true
    input_start || { t "watchdog: touch front end restart failed"; return 1; }
    _ir_root=$(cat "$W/pid" 2>/dev/null)
    _ir_ci="/proc/$_ir_root/root/dev/input"
    [ -n "$_ir_root" ] && [ -d "$_ir_ci" ] || return 0
    for _ir_e in $(cat "$W/input.nodes" 2>/dev/null); do
        case "$_ir_e" in event2[0-9]|event3[0-9]) rm -f "$_ir_ci/$_ir_e" 2>/dev/null || true ;; esac
    done
    : > "$W/input.nodes" 2>/dev/null || true
    _ir_j=20
    for _ir_d in "$KFB_TOUCH" "$KFB_KEYS_VIRT"; do
        [ -n "$_ir_d" ] || continue
        _ir_dn=$(cat "/sys/class/input/${_ir_d##*/}/dev" 2>/dev/null)
        while [ -e "$_ir_ci/event$_ir_j" ] && [ "$_ir_j" -le 39 ]; do _ir_j=$((_ir_j + 1)); done
        if [ -n "$_ir_dn" ] && [ "$_ir_j" -le 39 ] \
           && mknod -m 666 "$_ir_ci/event$_ir_j" c "${_ir_dn%%:*}" "${_ir_dn##*:}" 2>/dev/null; then
            echo "event$_ir_j" >> "$W/input.nodes" 2>/dev/null || true
        fi
        _ir_j=$((_ir_j + 1))
    done
    t "watchdog: touch front end restarted: $KFB_TOUCH / ${KFB_KEYS_VIRT:--} handed to android as $(tr '\n' ' ' < "$W/input.nodes" 2>/dev/null)"
    return 0
}

# 看门狗翻页让路（对齐上游 0.4.123 touch_quiet）：醒来若距最近触摸不足 TOUCH_QUIET_S 秒则避让，最多等 6 秒
wd_touch_quiet() {
    case "${TOUCH_QUIET_S:-2}" in 0|''|*[!0-9]*) return 0 ;; esac
    _tq_i=0
    while [ "$_tq_i" -lt 3 ]; do
        _tq_now=$(date +%s 2>/dev/null || echo 0)
        case "$_tq_now" in ''|0|*[!0-9]*) return 0 ;; esac
        _tq_lt=0
        for _tq_f in "$W/lastinput" "$X/lasttouch"; do
            [ -e "$_tq_f" ] || continue
            _tq_t=$(stat -c %Y "$_tq_f" 2>/dev/null || echo 0)
            case "$_tq_t" in ''|*[!0-9]*) continue ;; esac
            [ "$_tq_t" -gt "$_tq_lt" ] && _tq_lt=$_tq_t
        done
        _tq_d=$(( _tq_lt + ${TOUCH_QUIET_S:-2} - _tq_now ))
        { [ "$_tq_d" -gt 0 ] && [ "$_tq_d" -le "${TOUCH_QUIET_S:-2}" ]; } || return 0
        sleep "$_tq_d"
        _tq_i=$((_tq_i + 1))
    done
    return 0
}

# 后台应用降权（对齐上游 bgnice.sh）：4.1.15 无 CONFIG_CGROUP_SCHED，把 oom_score_adj >= 500 的非前台应用降为 nice 10
bgnice_tick() {
    _bn_n=${BG_NICE:-10}
    case "$_bn_n" in 0|''|*[!0-9]*) return 0 ;; esac
    [ "$_bn_n" -gt 19 ] && _bn_n=19
    _bn_a=${BG_NICE_ADJ:-500}
    mkdir -p "$W/bgnice" 2>/dev/null || return 0
    # 已降权进程：退出删记录，adj 回到前台/可见则恢复原 nice
    for _bn_f in "$W/bgnice"/*; do
        [ -f "$_bn_f" ] || continue
        _bn_p=${_bn_f##*/}
        case "$_bn_p" in ''|*[!0-9]*) rm -f "$_bn_f"; continue ;; esac
        if [ ! -d "/proc/$_bn_p" ]; then rm -f "$_bn_f"; continue; fi
        _bn_adj=; { read -r _bn_adj < "/proc/$_bn_p/oom_score_adj"; } 2>/dev/null || _bn_adj=
        if [ -z "$_bn_adj" ] || [ "$_bn_adj" -lt "$_bn_a" ] 2>/dev/null; then
            while read -r _bn_t _bn_o; do
                [ "$_bn_o" = - ] && continue
                [ -d "/proc/$_bn_p/task/$_bn_t" ] || continue
                renice "$_bn_o" -p "$_bn_t" >/dev/null 2>&1 || true
            done < "$_bn_f" 2>/dev/null
            rm -f "$_bn_f"
        fi
    done
    # 扫描 zygote 子进程（排除微信读书与 ZDroidHome），对后台/缓存进程降权
    _bn_z=
    for _bn_zp in $(pidof zygote 2>/dev/null) $(pidof zygote64 2>/dev/null) $(pidof app_process32 2>/dev/null) $(pidof app_process 2>/dev/null); do
        _bn_zc=$({ tr '\000' ' ' < "/proc/$_bn_zp/cmdline"; } 2>/dev/null) || continue
        case " $_bn_zc " in *" zygote "*|*" zygote64 "*|*" --zygote "*)
            case " $_bn_z " in *" $_bn_zp "*) ;; *) _bn_z="$_bn_z $_bn_zp" ;; esac ;;
        esac
    done
    if [ -z "$_bn_z" ]; then
        for _bn_zd in /proc/[0-9]*; do
            _bn_zc=$({ tr '\000' ' ' < "$_bn_zd/cmdline"; } 2>/dev/null) || continue
            case " $_bn_zc " in *" zygote "*|*" zygote64 "*|*" --zygote "*)
                _bn_z="$_bn_z ${_bn_zd#/proc/}" ;;
            esac
        done
    fi
    [ -n "$_bn_z" ] || return 0
    _bn_wr=${WEREAD_PKG:-com.tencent.weread.eink}
    for _bn_d in /proc/[0-9]*; do
        _bn_p=${_bn_d#/proc/}
        [ -f "$W/bgnice/$_bn_p" ] && continue
        _bn_st=; { read -r _bn_st < "$_bn_d/stat"; } 2>/dev/null || continue
        set -- ${_bn_st##*) }
        _bn_ppid=$2
        case " $_bn_z " in *" $_bn_ppid "*) ;; *) continue ;; esac
        _bn_cmd=; { read -r _bn_cmd < "$_bn_d/cmdline"; } 2>/dev/null || true
        case "$_bn_cmd" in "$_bn_wr"*|com.zdroid.home*) continue ;; esac
        _bn_adj=; { read -r _bn_adj < "$_bn_d/oom_score_adj"; } 2>/dev/null || continue
        [ -n "$_bn_adj" ] && [ "$_bn_adj" -ge "$_bn_a" ] 2>/dev/null || continue
        : > "$W/bgnice/$_bn_p.tmp" 2>/dev/null || continue
        for _bn_td in "$_bn_d"/task/[0-9]*; do
            [ -r "$_bn_td/stat" ] || continue
            _bn_t=${_bn_td##*/}
            _bn_ts=; { read -r _bn_ts < "$_bn_td/stat"; } 2>/dev/null || continue
            set -- ${_bn_ts##*) }
            [ "$#" -ge 17 ] || continue
            shift 16
            _bn_o=$1
            case "$_bn_o" in ''|*[!0-9-]*) continue ;; esac
            if [ "$_bn_o" -ge "$_bn_n" ] 2>/dev/null; then
                echo "$_bn_t -" >> "$W/bgnice/$_bn_p.tmp"
            elif renice "$_bn_n" -p "$_bn_t" >/dev/null 2>&1; then
                echo "$_bn_t $_bn_o" >> "$W/bgnice/$_bn_p.tmp"
            fi
        done
        mv -f "$W/bgnice/$_bn_p.tmp" "$W/bgnice/$_bn_p" 2>/dev/null || rm -f "$W/bgnice/$_bn_p.tmp"
    done
    return 0
}

watchdog_loop() {
    _lmk_t=0
    _tick=0
    while :; do
        if [ -f "$W/frozen" ] || [ -f "$W/saver_frozen" ]; then
            sleep 90
        else
            sleep "${WD_INTERVAL:-60}"
        fi
        # 每轮从文件重读，只放进 _wd_pid。ash 没有 local，同壳函数写过的变量会留下来。
        # 旧 bug 把进程号放在 _p 里。host_oom_protect 每 3 轮用它扫守护进程，Mode 2 没有 dedup.pid，扫完变成空。
        # 第 1 轮末尾 lmk 调优又从文件读回，所以没有马上停；第 4 轮（约 4 分钟）再次扫空，第 5 轮（约 5 分钟）误判 init 已退出。
        # 其它函数不要给 _wd_pid 赋值。
        _wd_pid=; read -r _wd_pid < "$W/pid" 2>/dev/null || _wd_pid=
        [ -n "$_wd_pid" ] && kill -0 "$_wd_pid" 2>/dev/null || {
            t "watchdog: container init exited, running stop"
            do_stop
            break
        }
        _tick=$((_tick + 1))
        { [ -f "$W/frozen" ] || [ -f "$W/saver_frozen" ]; } && continue
        wd_touch_quiet

        # 日志截断（防止 /dev/shm tmpfs 膨胀）
        for _lf in "$W/epd.log" "$W/input.log"; do
            [ -f "$_lf" ] && [ "$(wc -c < "$_lf" 2>/dev/null || echo 0)" -gt 131072 ] \
                && tail -c 65536 "$_lf" > "$_lf.t" 2>/dev/null && cat "$_lf.t" > "$_lf" && rm -f "$_lf.t"
        done

        # 保活关键宿主守护
        alive "$W/cmd.pid" || { cmd_listen & echo $! > "$W/cmd.pid"; }
        alive "$W/epd.pid" || { t "watchdog: epd died, restarting"; display_start; epd_send REDRAW || true; }
        alive "$W/sleep.pid" || { sleep_watch & echo $! > "$W/sleep.pid"; }
        if [ -f "$W/input.pid" ] && ! alive "$W/input.pid" && [ ! -f "$W/frozen" ] && [ ! -f "$W/restarting" ] && [ ! -d "$W/exiting" ]; then
            input_watchdog_restart
        fi
        # KINDLE_UI=stop 期间 vdkaf 顶替 com.lab126.kaf：异常退出后电源键会失灵，立即拉起（每次启动最多 5 次）
        if [ "$(cat "$FWD/mode" 2>/dev/null)" = stop ] && [ -f "$W/vdkaf.pid" ] && ! alive "$W/vdkaf.pid" \
           && [ ! -f "$W/frozen" ] && [ ! -f "$W/saver_frozen" ] && [ ! -f "$W/restarting" ] && [ ! -d "$W/exiting" ]; then
            _vk_n=$(cat "$W/vdkaf.restarts" 2>/dev/null || echo 0)
            if [ "${_vk_n:-0}" -lt 5 ] 2>/dev/null; then
                echo $((_vk_n + 1)) > "$W/vdkaf.restarts" 2>/dev/null || true
                t "watchdog: vdkaf died, restarting ($((_vk_n + 1))/5)"
                vdkaf_start
                host_oom_protect
            fi
        fi
        # Mode 2 写 dedup.dio_skip 且不建 dedup.pid：平时跳过，每 5 tick 再确认仍为 direct I/O
        if ! alive "$W/dedup.pid"; then
            if [ ! -f "$W/dedup.dio_skip" ] || [ $((_tick % 5)) -eq 0 ]; then
                kpw4_dedup_start
            fi
        fi
        if [ -x "$ZD/bin/vdmemd" ] && [ -f "$W/vdmemd.pid" ] && ! alive "$W/vdmemd.pid" && [ ! -f "$W/restarting" ]; then
            # 兜底解冻任何被 vdmemd SIGSTOP 的残留 T 态容器进程，再按上限重启 vdmemd
            for _cp in $(container_pids); do
                [ "$(awk '/^State:/ {print $2}' "/proc/$_cp/status" 2>/dev/null)" = T ] && kill -CONT "$_cp" 2>/dev/null || true
            done
            _vr=$(cat "$W/vdmemd.restarts" 2>/dev/null || echo 0)
            if [ "${_vr:-0}" -lt 5 ] 2>/dev/null; then
                echo $((_vr + 1)) > "$W/vdmemd.restarts"
                t "watchdog: vdmemd died, thawed stopped apps and restarting ($((_vr + 1))/5)"
                vdmemd_start
            fi
        fi
        [ $((_tick % 3)) -eq 1 ] && { host_oom_protect; pm_pending_guard; }
        [ $((_tick % 5)) -eq 2 ] && var_guard

        [ -f "$W/booted" ] || continue

        # 微信读书进程保护（不调用 dumpsys，零锁 WMS）与后台进程降权
        if pidof "${WEREAD_PKG:-com.tencent.weread.eink}" >/dev/null 2>&1; then
            weread_protect
        fi
        bgnice_tick

        # 每 5 分钟静默补发一次 lmkd 阈值（防 system_server 写回原厂表）
        read -r _now _ < /proc/uptime 2>/dev/null; _now=${_now%%.*}
        if [ $((_now - _lmk_t)) -ge 300 ]; then
            _lmk_t=$_now
            kpw4_lmkd_tune quiet
        fi

        # 积极 Wi-Fi 省电
        wifi_powersave_tick

        # 定期检查 Android hostnet 假连接（每 3 分钟一次，仅当宿主 wlan0 正常有 IP 且未在重连中）
        if [ $((_now - ${_eth_t:-0})) -ge 180 ]; then
            _eth_t=$_now
            if net_host_up && ! alive "$W/netheal.pid"; then
                ( hostnet_eth_kick ) </dev/null >>"$LOG" 2>&1 3>&- &
            fi
        fi

        # 充电且空闲时自动触发微信读书热点 AOT（满 7 天 + --check-prof true 去重，推迟时下轮自动重试）
        if [ "${AOT_ON_CHARGE:-1}" = 1 ] && [ ! -f "$W/aot.done" ] && ! alive "$W/aot.pid"; then
            _aot_due=1
            if [ -f "$W/aot.next" ]; then
                read -r _aot_next < "$W/aot.next" 2>/dev/null || _aot_next=0
                case "$_aot_next" in ''|*[!0-9]*) _aot_next=0 ;; esac
                [ "$_aot_next" -gt 0 ] && [ "$(date +%s 2>/dev/null || echo 0)" -lt "$_aot_next" ] 2>/dev/null && _aot_due=0
            fi
            if [ "$_aot_due" = 1 ] && [ "$(lipc-get-prop com.lab126.powerd isCharging 2>/dev/null | tr -cd '0-9')" = 1 ]; then
                ( ZD="$ZD" sh "$ZD/runtime/zdroid-aot.sh" auto ) </dev/null >>"$LOG" 2>&1 &
            fi
        fi
    done
}
