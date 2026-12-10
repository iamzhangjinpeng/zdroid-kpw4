# SPDX-License-Identifier: GPL-3.0-or-later
# ZDroid KPW4 — 超轻看门狗（60s 周期、零 dumpsys window）、积极 Wi-Fi 省电与 cmd FIFO 监听

# --- 1. 状态写入（仅在面板请求时按需执行，平时零轮询）---
# 注意：KPW4 的 max77796-battery/uevent 超过 28 行，严禁写入 change（会导致原生 powerd 堆越界 SIGABRT）
status_write() {
    _p=com.lab126.powerd
    _bat=$(lipc-get-prop "$_p" battLevel 2>/dev/null)
    _chg=$(lipc-get-prop "$_p" isCharging 2>/dev/null)
    _fl=$(lipc-get-prop "$_p" flIntensity 2>/dev/null)
    _flmax=$(lipc-get-prop "$_p" flMaxIntensity 2>/dev/null)
    _wifi=$(wifi_state)
    _mem=$(awk '/^MemAvailable:/{a=$2} /^MemFree:/{f=$2} /^Cached:/{c=$2} END{print int((a ? a : f + c) / 1024)}' /proc/meminfo 2>/dev/null)
    _disk=$(df -Pm "$SYS" 2>/dev/null | awk 'NR==2 {print $4}')
    _t="$X/ctl/status.tmp.$(exec sh -c 'echo $PPID')"
    {
        echo "battery=${_bat:-0}"
        echo "charging=${_chg:-0}"
        echo "light=${_fl:-0}"
        echo "lightmax=${_flmax:-24}"
        echo "haslight=1"
        echo "haswarmth=0"
        echo "warmth=0"
        echo "wifi=${_wifi:-0}"
        echo "invert=${KFB_INVERT:-0}"
        echo "directboot=0"
        echo "minibuild=kpw4-1.1.3"
        echo "memfree_mb=${_mem:-0}"
        echo "memavail_mb=${_mem:-0}"
        echo "diskfree_mb=${_disk:-0}"
        echo "turbo=1"
    } > "$_t" && chmod 644 "$_t" && mv -f "$_t" "$X/ctl/status" || rm -f "$_t"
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
exit_note() { # source detail
    _en_line=$(printf '%s source=%s detail=%s' "$(date '+%F %T')" "$1" "$2")
    printf '%s\n' "$_en_line" > "$W/exit.reason" 2>/dev/null || true
    if [ -d "$ZD/logs" ]; then
        printf '%s\n' "$_en_line" >> "$ZD/logs/exit.log" 2>/dev/null || true
    fi
    t "daemon: $_en_line"
}

# 容器 init 已死时尽快抓现场（随后 do_stop 会清掉 tmpfs）
watchdog_dump_death() {
    _wd="$ZD/logs/watchdog-death.log"
    # 先在当前 shell 判定是否 vdloop（重定向子 shell 里赋值会丢）
    _had_vd=0
    for _b in /sys/block/loopd*/loop/backing_file; do
        [ -e "$_b" ] || continue
        case "$(cat "$_b" 2>/dev/null || true)" in *zdroid-kpw4-sys.img) _had_vd=1; break ;; esac
    done
    if [ "$_had_vd" != 1 ] && awk -v s="$SYS" '$2 == s && $1 ~ /\/loopd/ { found=1 } END { exit !found }' /proc/mounts 2>/dev/null; then
        _had_vd=1
    fi
    if [ "$_had_vd" != 1 ] && grep -q 'vdloop: mounted' "$ZD/logs/start.log" 2>/dev/null; then
        _had_vd=1
    fi
    {
        echo "==== $(date '+%F %T') container init gone ===="
        echo "pid_file=$(cat "$W/pid" 2>/dev/null)"
        echo "booted=$([ -f "$W/booted" ] && echo 1 || echo 0) frozen=$([ -f "$W/frozen" ] && echo 1 || echo 0) saver=$([ -f "$W/saver_frozen" ] && echo 1 || echo 0)"
        echo "had_vdloop=$_had_vd"
        echo "--- mounts ---"
        awk -v s="$SYS" '$2 == s || index($2, s "/") == 1 || $2 == "/mnt/base-us" {print}' /proc/mounts 2>/dev/null || true
        echo "--- loop / loopd ---"
        for _b in /sys/block/loop*/loop/backing_file /sys/block/loopd*/loop/backing_file; do
            [ -e "$_b" ] || continue
            _d=${_b%/loop/backing_file}
            echo "${_d##*/}: file=$(cat "$_b" 2>/dev/null) mode=$(cat "$_d/loop/vd_mode" 2>/dev/null) dio=$(cat "$_d/loop/dio" 2>/dev/null)"
        done
        echo "--- mem ---"
        awk '/^(MemTotal|MemFree|MemAvailable|Cached|SwapTotal|SwapFree):/ {print}' /proc/meminfo 2>/dev/null || true
        echo "--- dmesg (vdloop/I/O/ext4) ---"
        dmesg 2>/dev/null | grep -iE 'vdloop|loopd|I/O error|ext4|Buffer I/O|Ext4-fs error|Out of memory|Kill process' | tail -n 80 || true
        echo "--- last start.log ---"
        tail -n 40 "$ZD/logs/start.log" 2>/dev/null || true
    } > "$_wd" 2>/dev/null || true
    # 是否 Mode 2（直通分区）——长读挂掉时只降 Mode，不关整个 vdloop
    _had_m2=0
    for _b in /sys/block/loopd*/loop/vd_mode; do
        [ -e "$_b" ] || continue
        [ "$(cat "$_b" 2>/dev/null)" = 2 ] && _had_m2=1 && break
    done
    if [ "$_had_m2" != 1 ] && grep -q 'vdloop: mounted.*(mode 2' "$ZD/logs/start.log" 2>/dev/null; then
        _had_m2=1
    fi
    t "watchdog: wrote death dump to $_wd (had_vdloop=$_had_vd mode2=$_had_m2)"
    if [ "$_had_m2" = 1 ]; then
        mkdir -p "$ZD/state" 2>/dev/null || true
        echo 0 > "$ZD/state/loop-kmod-direct" 2>/dev/null || true
        printf '%s mid-session death on vdloop mode2 -> state/loop-kmod-direct=0 (keep Mode 1)\n' "$(date '+%F %T')" >> "$ZD/logs/exit.log" 2>/dev/null || true
        t "watchdog: mid-session death on Mode 2, demoted to Mode 1 (state/loop-kmod-direct=0)"
    elif [ "$_had_vd" = 1 ]; then
        printf '%s mid-session death on vdloop mode1 (no auto-disable; see watchdog-death.log)\n' "$(date '+%F %T')" >> "$ZD/logs/exit.log" 2>/dev/null || true
        t "watchdog: mid-session death on vdloop Mode 1 — left enabled, inspect death dump"
    fi
}

do_exit() {
    touch "$W/exit.ack" 2>/dev/null || true
    mkdir "$W/exiting" 2>/dev/null || return 0
    exec 3>&- 2>/dev/null || true
    zd_load_conf
    [ -f "$W/exit.reason" ] || exit_note cmd "exit RETURN_MODE=$RETURN_MODE"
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
    [ -f "$W/exit.reason" ] || exit_note cmd stop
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
    for _n in cmd watchdog sleep input epd vdkaf shutw vdmemd dedup; do
        _p=$(cat "$W/$_n.pid" 2>/dev/null)
        [ -n "$_p" ] && [ -w "/proc/$_p/oom_score_adj" ] && echo -800 > "/proc/$_p/oom_score_adj" 2>/dev/null || true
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
            apply)  settings_apply_live; status_write ;;
            light)
                case "$_a" in
                    ''|*[!0-9]*) ;;
                    *)
                        zd_timeout 5 lipc-set-prop -i com.lab126.powerd flAuto 0 2>/dev/null || true
                        zd_timeout 5 lipc-set-prop -i com.lab126.powerd flIntensity "$_a" 2>/dev/null || true ;;
                esac ;;
            wifi)
                case "$_a" in 0|1) wifi_set "$_a"; status_write ;; esac ;;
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
                zd_timeout 5 lipc-set-prop -i "$_fl_p" flIntensity "$_fl_n" 2>/dev/null || true ;;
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
watchdog_loop() {
    _p=$(cat "$W/pid" 2>/dev/null)
    _lmk_t=0
    _tick=0
    while :; do
        if [ -f "$W/frozen" ] || [ -f "$W/saver_frozen" ]; then
            sleep 90
        else
            sleep "${WD_INTERVAL:-60}"
        fi
        [ -n "$_p" ] && kill -0 "$_p" 2>/dev/null || {
            t "watchdog: container init exited, running stop"
            exit_note watchdog container-init-exited
            watchdog_dump_death
            do_stop
            break
        }
        _tick=$((_tick + 1))
        { [ -f "$W/frozen" ] || [ -f "$W/saver_frozen" ]; } && continue

        # 日志截断（防止 /dev/shm tmpfs 膨胀）
        for _lf in "$W/epd.log" "$W/input.log"; do
            [ -f "$_lf" ] && [ "$(wc -c < "$_lf" 2>/dev/null || echo 0)" -gt 131072 ] \
                && tail -c 65536 "$_lf" > "$_lf.t" 2>/dev/null && cat "$_lf.t" > "$_lf" && rm -f "$_lf.t"
        done

        # 保活关键宿主守护
        alive "$W/cmd.pid" || { cmd_listen & echo $! > "$W/cmd.pid"; }
        alive "$W/epd.pid" || { t "watchdog: epd died, restarting"; display_start; epd_send REDRAW || true; }
        alive "$W/sleep.pid" || { sleep_watch & echo $! > "$W/sleep.pid"; }
        # Mode 2 跳过 dedup 时只留 dio_skip 标记、不写 dedup.pid；勿每 60s 空转再调一次
        if ! alive "$W/dedup.pid" && [ ! -f "$W/dedup.dio_skip" ]; then
            kpw4_dedup_start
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

        # 微信读书进程保护（不调用 dumpsys，零锁 WMS）
        if pidof "${WEREAD_PKG:-com.tencent.weread.eink}" >/dev/null 2>&1; then
            weread_protect
        fi

        # 每 5 分钟静默补发一次 lmkd 阈值（防 system_server 写回原厂表）
        read -r _now _ < /proc/uptime 2>/dev/null; _now=${_now%%.*}
        if [ $((_now - _lmk_t)) -ge 300 ]; then
            _lmk_t=$_now
            kpw4_lmkd_tune quiet
        fi

        # 积极 Wi-Fi 省电
        wifi_powersave_tick

        # 充电且空闲时自动触发微信读书热点 AOT（满 7 天 + --check-prof true 去重，推迟时下轮自动重试）
        if [ "${AOT_ON_CHARGE:-1}" = 1 ] && [ ! -f "$W/aot.done" ] && ! alive "$W/aot.pid"; then
            if [ "$(lipc-get-prop com.lab126.powerd isCharging 2>/dev/null | tr -cd '0-9')" = 1 ]; then
                ( ZD="$ZD" sh "$ZD/runtime/zdroid-aot.sh" auto ) </dev/null >>"$LOG" 2>&1 &
            fi
        fi
    done
}
