# SPDX-License-Identifier: GPL-3.0-or-later
# ZDroid KPW4 — Kindle 原生 UI 接管与安全恢复（支持 freeze 秒切 / stop 腾内存双模式）

FWD=$W/fw
FW_BASE="mtp stored webreader kfxreader kfxview todo tmd rcm archive scanner stackdumpd"
PM_PENDING=/var/local/platform-metrics/pending-notifications

# 防止 5.18+ Kindle 遥测队列超过 64 KB 导致开机卡大树
pm_pending_guard() {
    [ -f "$PM_PENDING" ] && [ ! -L "$PM_PENDING" ] || return 0
    _sz=$(wc -c < "$PM_PENDING" 2>/dev/null | tr -d ' ')
    [ "${_sz:-0}" -gt 32768 ] 2>/dev/null || return 0
    tail -c 16384 "$PM_PENDING" 2>/dev/null | sed 1d > "$PM_PENDING.zd" 2>/dev/null \
        && cat "$PM_PENDING.zd" > "$PM_PENDING" 2>/dev/null || true
    rm -f "$PM_PENDING.zd"
}

# 清理 Kindle upstart 服务重启计数，防止累计 6 次触发整机看门狗重启
fw_clear_restarts() {
    for _s in $FW_BASE statusbar kppmainapp framework $(cat "$FWD/stopped" "$FWD/restored" 2>/dev/null); do
        rm -f "/var/run/upstart/$_s.restarts" "/var/local/upstart/$_s.restarts" 2>/dev/null || true
    done
}

vdkaf_bin() {
    if [ -e /lib/ld-linux-armhf.so.3 ]; then echo "$ZD/bin/vdkaf"; else echo "$ZD/bin/vdkaf-sf"; fi
}

vdkaf_start() {
    _vb=$(vdkaf_bin)
    [ -x "$_vb" ] || return 1
    alive "$W/vdkaf.pid" && return 0
    ( cd / && exec "$_vb" ) </dev/null >>"$W/vdkaf.log" 2>&1 &
    echo $! > "$W/vdkaf.pid"
    t "fw: vdkaf started (pid $!)"
}

vdkaf_stop() {
    alive "$W/vdkaf.pid" && kill "$(cat "$W/vdkaf.pid")" 2>/dev/null || true
    killall vdkaf vdkaf-sf 2>/dev/null || true
    rm -f "$W/vdkaf.pid"
}

fw_running() {
    initctl list 2>/dev/null | awk '$2 ~ /^start\// {print $1}'
}

framework_paused() { [ -f "$FWD/paused" ]; }

# 书库进程收到 SIGTERM 后会自己退出；main() 返回以后的 C++ 析构在部分固件上会段错误，
# stackdumpd 接着写几百 MB 的 core（屏幕上的 Collecting debug info），进程要等写完才退出。
# 看到 main() returns 就 SIGKILL，并删掉崩溃标记，让恢复逻辑当成正常退出。日志里没有这一行则最多等 10 秒。
fw_stop_kpp() {
    _kp=$(pidof KPPMainApp 2>/dev/null | awk '{print $1}')
    _ff=$(sed -n 's/^env KPPMAINAPP_FLAG_FILE=//p' /etc/upstart/kppmainapp.conf 2>/dev/null | head -n 1)
    ( stop kppmainapp >/dev/null 2>&1 ) &
    _sp=$!
    _i=0
    _how=exit
    while kill -0 "$_sp" 2>/dev/null && [ "$_i" -lt 200 ]; do
        if [ "$_how" = exit ] && [ -n "$_kp" ] && kill -0 "$_kp" 2>/dev/null \
           && tail -n 40 /var/log/messages 2>/dev/null | grep -q "\[$_kp\].*main() returns"; then
            [ -n "$_ff" ] && rm -f "$_ff" 2>/dev/null || true
            kill -9 "$_kp" 2>/dev/null && _how="killed after main() returned"
        fi
        usleep 50000 2>/dev/null || true
        _i=$((_i + 1))
    done
    # 10 秒内没看到 main() returns 也不能坐等：stop 会卡在崩溃析构里，直到 core 写完。
    if kill -0 "$_sp" 2>/dev/null; then
        [ -n "$_kp" ] && kill -9 "$_kp" 2>/dev/null || true
        kill "$_sp" 2>/dev/null || true
        _how="killed after 10s"
    fi
    t "fw: library app stopped ($((_i * 50)) ms, $_how)"
}

# 框架冷启动期间 upstart 可能自己把 stackdumpd 拉起来。拉起来就再停掉，并清重启计数，
# 避免它写 core，也避免连续 stop 超过 5 次触发 Kindle 整机重启。只记第一次。
fw_hold_stackdumpd() {
    [ "$_mode" = stop ] || [ "$_mode" = stopfail ] || return 0
    _sd_up=0
    initctl status stackdumpd 2>/dev/null | grep -q 'start/' && _sd_up=1
    pidof stackdumpd >/dev/null 2>&1 && _sd_up=1
    [ "$_sd_up" = 1 ] || return 0
    if [ ! -f "$FWD/stackdumpd.held" ]; then
        t "fw: stackdumpd came up on its own during framework restart; holding it until the shelf is back"
        : > "$FWD/stackdumpd.held" 2>/dev/null || true
    fi
    zd_timeout 5 stop stackdumpd >/dev/null 2>&1 || true
    killall stackdumpd 2>/dev/null || true
    rm -f /var/run/upstart/stackdumpd.restarts /var/local/upstart/stackdumpd.restarts 2>/dev/null || true
}

framework_stop() {
    mkdir -p "$FWD" "$SYS" || return 1
    pm_pending_guard
    framework_paused && return 0

    # 保存 Kindle 帧缓冲，退出时立即写回避免黑屏（若早期首屏前已保存原书架画面则直接复用）
    if [ -f "$FWD/early_screen" ] && [ -s "$FWD/kindle-screen.raw" ] && [ -s "$FWD/geom" ]; then
        rm -f "$FWD/early_screen"
    else
        rm -f "$FWD/early_screen"
        _stride=$(cat /sys/class/graphics/fb0/stride 2>/dev/null)
        _pany=$(cut -d, -f2 /sys/class/graphics/fb0/pan 2>/dev/null)
        _rows=$(sed -n 's/.*x\([0-9]*\)p.*/\1/p' /sys/class/graphics/fb0/modes 2>/dev/null | head -n 1)
        [ -n "$_stride" ] && [ -n "$_rows" ] || { t "fw: cannot read fb0 geometry"; return 1; }
        echo "$_stride ${_pany:-0} $_rows" > "$FWD/geom"
        dd if=/dev/fb0 of="$FWD/kindle-screen.raw" bs="$_stride" skip="${_pany:-0}" count="$_rows" 2>/dev/null || true
    fi

    cat /proc/sys/kernel/core_pattern > "$FWD/core_pattern" 2>/dev/null || true
    echo "|/bin/true" > /proc/sys/kernel/core_pattern 2>/dev/null || true

    : > "$FWD/stopped"
    rm -f "$FWD/stopdone" "$FWD/abort"
    touch "$FWD/paused"

    _mode=${KINDLE_UI:-freeze}
    if [ "$_mode" = stop ]; then
        if [ ! -f /etc/upstart/framework.conf ] || [ ! -x "$(vdkaf_bin)" ]; then
            t "fw: KINDLE_UI=stop requested but vdkaf unavailable; falling back to freeze"
            _mode=freeze
        fi
    fi
    echo "$_mode" > "$FWD/mode"

    fw_running > "$FWD/running0"
    _svcs="$FW_BASE"
    [ -f /etc/upstart/statusbar.conf ] && _svcs="$_svcs statusbar"
    [ "$_mode" = stop ] && [ -f /etc/upstart/kppmainapp.conf ] && _svcs="$_svcs kppmainapp"
    [ "$_mode" = stop ] && _svcs="$_svcs framework"

    # 先停崩溃收集，再停书库。顺序反了的话，书库退出段错误时 stackdumpd 会写 cvm_*.core / KPP 转储。
    if grep -qx stackdumpd "$FWD/running0" 2>/dev/null || pidof stackdumpd >/dev/null 2>&1; then
        grep -qx stackdumpd "$FWD/stopped" 2>/dev/null || echo stackdumpd >> "$FWD/stopped"
        zd_timeout 5 stop stackdumpd >/dev/null 2>&1 || true
        killall stackdumpd 2>/dev/null || true
    fi

    # stop 模式下先停 KPPMainApp 再关 pillow/awesome。pillow 已关或 awesome 已冻时，书库退出会卡住并被当成崩溃。
    if [ "$_mode" = stop ] && grep -qx kppmainapp "$FWD/running0" 2>/dev/null; then
        echo kppmainapp >> "$FWD/stopped"
        fw_stop_kpp
    fi

    lipc-set-prop com.lab126.pillow disableEnablePillow disable 2>/dev/null || true
    killall -STOP awesome volumd 2>/dev/null || true
    DISPLAY=:0 xinput disable kindle-input-pt 2>/dev/null || true

    # 后台并行停服务，不阻塞 Android 启动
    (
        _run=" $(tr '\n' ' ' < "$FWD/running0") "
        for _s in $_svcs; do
            case "$_run" in *" $_s "*)
                grep -qx "$_s" "$FWD/stopped" 2>/dev/null || echo "$_s" >> "$FWD/stopped"
                ( stop "$_s" >/dev/null 2>&1 ) & ;;
            esac
        done
        wait
        fw_clear_restarts

        if [ "$_mode" = freeze ]; then
            # 冻结 KPPMainApp 释放 CPU（不动 cvm，避免阻塞 powerd lipc）
            : > "$FWD/frozen_procs"
            for _kp in $(pidof KPPMainApp 2>/dev/null); do
                kill -STOP "$_kp" 2>/dev/null && echo "$_kp" >> "$FWD/frozen_procs"
            done
        elif [ "$_mode" = stop ] && [ ! -f "$FWD/abort" ]; then
            _i=0
            while pidof cvm >/dev/null 2>&1 && [ "$_i" -lt 20 ] && [ ! -f "$FWD/abort" ]; do
                usleep 250000 2>/dev/null || sleep 1
                _i=$((_i + 1))
            done
            if [ ! -f "$FWD/abort" ]; then
                vdkaf_start || true
                _ok=0; _j=0
                while [ "$_j" -lt 12 ] && [ ! -f "$FWD/abort" ]; do
                    if [ "$(lipc-get-prop com.lab126.kaf frameworkStarted 2>/dev/null)" = 1 ] && alive "$W/vdkaf.pid"; then
                        _ok=1; break
                    fi
                    sleep 1; _j=$((_j + 1))
                done
                if [ "$_ok" != 1 ] && [ ! -f "$FWD/abort" ]; then
                    t "fw: vdkaf self-test failed; restarting framework to keep power button working"
                    vdkaf_stop
                    echo stopfail > "$FWD/mode"
                    fw_clear_restarts
                    start framework >/dev/null 2>&1 || true
                fi
            fi
        fi
        touch "$FWD/stopdone"
    ) &
    echo $! > "$FWD/stopper"
    t "fw: kindle ui taken over (mode=$_mode)"
}

# 清理 Kindle chroot.conf 每次框架重启叠加的 /var/tmp/chroot 冗余挂载
fw_chroot_dedupe() {
    for _m in $(awk '$2 ~ "^/var/tmp/chroot/" {print $2}' /proc/mounts | sort | uniq -d); do
        awk -v d="$_m/" 'index($2, d) == 1 { f = 1 } END { exit !f }' /proc/mounts && continue
        _c=$(awk -v m="$_m" '$2 == m' /proc/mounts | wc -l)
        while [ "$_c" -gt 1 ]; do umount -l "$_m" 2>/dev/null || break; _c=$((_c - 1)); done
    done
}

framework_start() {
    pm_pending_guard
    framework_paused || return 0

    if [ ! -f "$FWD/stopdone" ] && [ -f "$FWD/stopper" ]; then
        touch "$FWD/abort"
        _i=0
        while [ ! -f "$FWD/stopdone" ] && [ "$_i" -lt 50 ]; do
            usleep 200000 2>/dev/null || sleep 1
            _i=$((_i + 1))
        done
        _sp=$(cat "$FWD/stopper" 2>/dev/null)
        [ -f "$FWD/stopdone" ] || { [ -n "$_sp" ] && kill "$_sp" 2>/dev/null || true; }
    fi

    _mode=$(cat "$FWD/mode" 2>/dev/null)

    # freeze 模式立刻写回保存的 Kindle 书架画面（stop 模式紧接着会画恢复提示图，跳过写回避免中途闪出旧书架并留残影）
    if [ "$_mode" != stop ] && [ "$_mode" != stopfail ]; then
        if [ -f "$FWD/kindle-screen.raw" ] && [ -f "$FWD/geom" ]; then
            set -- $(cat "$FWD/geom")
            [ -n "$1" ] && dd if="$FWD/kindle-screen.raw" of=/dev/fb0 bs="$1" seek="$2" count="$3" 2>/dev/null || true
        fi
        [ -x "$FBINK" ] && "$FBINK" -q -s 2>/dev/null || true
    fi

    DISPLAY=:0 xinput enable kindle-input-pt 2>/dev/null || true
    killall -CONT awesome 2>/dev/null || true

    # 先拉回 mtp 再恢复 volumd（确保插 USB 线识别正常）
    if grep -qx mtp "$FWD/stopped" 2>/dev/null; then
        rm -f /var/run/upstart/mtp.restarts /var/local/upstart/mtp.restarts 2>/dev/null || true
        start mtp >/dev/null 2>&1 || true
    fi
    killall -CONT volumd 2>/dev/null || true
    lipc-set-prop com.lab126.pillow disableEnablePillow enable 2>/dev/null || true

    fw_clear_restarts

    # 解冻被 SIGSTOP 的 KPPMainApp
    if [ -f "$FWD/frozen_procs" ]; then
        while read -r _kp; do [ -n "$_kp" ] && kill -CONT "$_kp" 2>/dev/null || true; done < "$FWD/frozen_procs"
        killall -CONT KPPMainApp 2>/dev/null || true
    fi

    _sp_pid=
    _fw_stop_splash() {
        touch "$FWD/splash.stop" 2>/dev/null || true
        if [ -n "${_sp_pid:-}" ]; then
            for _sc in $(pgrep -P "$_sp_pid" 2>/dev/null); do kill "$_sc" 2>/dev/null || true; done
            kill "$_sp_pid" 2>/dev/null || true
            usleep 100000 2>/dev/null || true
            for _sc in $(pgrep -P "$_sp_pid" 2>/dev/null); do kill -9 "$_sc" 2>/dev/null || true; done
            wait "$_sp_pid" 2>/dev/null || true
            _sp_pid=
        fi
    }
    if [ "$_mode" = stop ] || [ "$_mode" = stopfail ]; then
        vdkaf_stop
        zd_splash "正在恢复 Kindle 书架，约需 1–2 分钟…" 34
        # X/framework 重启期间会多次把屏幕刷白，持续每 10 秒补画进度提示直到 KPPMainApp 就绪，避免看起来像白屏卡死
        (
            _se=3
            sleep 3
            while [ -d "$FWD" ] && [ ! -f "$FWD/splash.stop" ] && [ "$_se" -lt 240 ]; do
                if [ "$_se" -lt 15 ]; then
                    zd_splash "正在恢复 Kindle 书架，约需 1–2 分钟…" 34
                else
                    zd_splash "正在恢复 Kindle 书架，请耐心稍候（约 ${_se}s）…" 34
                fi
                sleep 10
                _se=$((_se + 10))
            done
        ) </dev/null >/dev/null 2>&1 &
        _sp_pid=$!
        # 框架先起，再起其余依赖服务（整体放后台避免 pre-start 卡住等待循环）
        (
            grep -qx framework "$FWD/stopped" 2>/dev/null && start framework >/dev/null 2>&1 || true
            for _s in $(cat "$FWD/stopped" 2>/dev/null); do
                # stackdumpd 等书库起来再开，避免框架冷启动中途崩溃时立刻写几百 MB 的 core
                case "$_s" in framework|kppmainapp|stackdumpd) continue ;; esac
                zd_timeout 15 start "$_s" >/dev/null 2>&1 || true
            done
        ) </dev/null >/dev/null 2>&1 &
        _i=0
        while [ "$_i" -lt 180 ]; do
            fw_hold_stackdumpd
            if lipc-get-prop com.lab126.amazonRegistrationService isRegistered >/dev/null 2>&1 \
               && ! initctl status framework_setup 2>/dev/null | grep -q 'start/'; then
                break
            fi
            sleep 1; _i=$((_i + 1))
        done
        if grep -qx kppmainapp "$FWD/stopped" 2>/dev/null && ! initctl status kppmainapp 2>/dev/null | grep -q 'start/'; then
            start kppmainapp >/dev/null 2>&1 || true
        fi
        # 恢复随 framework 一起停掉的依赖任务
        _now=" $(fw_running | tr '\n' ' ') "
        for _s in $(cat "$FWD/running0" 2>/dev/null); do
            case "$_s" in stackdumpd) continue ;; esac
            case "$_now" in *" $_s "*) continue ;; esac
            rm -f "/var/run/upstart/$_s.restarts" "/var/local/upstart/$_s.restarts" 2>/dev/null || true
            echo "$_s" >> "$FWD/restored"
            zd_timeout 10 start "$_s" >/dev/null 2>&1 || true
        done
        fw_chroot_dedupe
        sleep 1
    else
        # freeze 模式：秒级恢复服务并直回书架
        for _s in $(cat "$FWD/stopped" 2>/dev/null); do
            zd_timeout 10 start "$_s" >/dev/null 2>&1 || true
        done
    fi

    _kmax=30
    [ "$_mode" = stop ] || [ "$_mode" = stopfail ] && _kmax=90
    _ki=0
    if [ -f /etc/upstart/kppmainapp.conf ]; then
        while [ "$_ki" -lt "$_kmax" ]; do
            fw_hold_stackdumpd
            lipc-probe com.lab126.KPPMainApp 2>/dev/null | grep -qw go && break
            sleep 2; _ki=$((_ki + 1))
        done
        t "fw: KPPMainApp ready after $((_ki * 2))s"
        # KPPMainApp 就绪后立刻终止补画子进程并等待退出，避免延迟 fbink 覆盖刚画出的书架
        _fw_stop_splash
        # 框架重启后重新放开 pillow，避免顶栏外主区域停在空白页
        lipc-set-prop com.lab126.pillow disableEnablePillow enable 2>/dev/null || true
        sleep 1
        # 切回 KPP 书架并核验 activeApp，最多重试 3 次（防止刚 probe 通时首条指令被丢弃）
        _kt=0
        while [ "$_kt" -lt 3 ]; do
            fw_hold_stackdumpd
            lipc-set-prop com.lab126.appmgrd start "app://com.lab126.KPPMainApp?view=KPP_HOME" 2>/dev/null || true
            sleep 2
            _act=$(lipc-get-prop -s com.lab126.appmgrd activeApp 2>/dev/null || true)
            case "$_act" in *KPPMainApp*) t "fw: activeApp=$_act"; break ;; esac
            _kt=$((_kt + 1))
            t "fw: KPP_HOME retry $_kt (activeApp=${_act:-empty})"
            if [ "$_kt" -eq 2 ] && ! initctl status kppmainapp 2>/dev/null | grep -q 'start/'; then
                start kppmainapp >/dev/null 2>&1 || true
                sleep 2
            fi
        done
        DISPLAY=:0 xrefresh 2>/dev/null || true
    else
        while [ "$_ki" -lt "$_kmax" ]; do
            fw_hold_stackdumpd
            [ "$(lipc-get-prop com.lab126.kaf frameworkStarted 2>/dev/null)" = 1 ] && break
            sleep 2; _ki=$((_ki + 1))
        done
        _fw_stop_splash
        lipc-set-prop com.lab126.pillow disableEnablePillow enable 2>/dev/null || true
        lipc-set-prop com.lab126.appmgrd start "app://com.lab126.booklet.home" 2>/dev/null || true
        DISPLAY=:0 xrefresh 2>/dev/null || true
    fi

    if grep -qx stackdumpd "$FWD/stopped" 2>/dev/null; then
        zd_timeout 10 start stackdumpd >/dev/null 2>&1 || true
    fi
    [ -f "$FWD/core_pattern" ] && cat "$FWD/core_pattern" > /proc/sys/kernel/core_pattern 2>/dev/null || true
    rm -rf "$FWD"
    t "fw: kindle ui resumed (mode=$_mode)"
}

# 退出后的 USB / 用户存储健康自检
userstore_check() { # stop | freeze
    for _n in volumd awesome; do
        for _p in $(pidof "$_n" 2>/dev/null); do
            [ "$(awk '/^State:/ {print $2}' "/proc/$_p/status" 2>/dev/null)" = T ] && kill -CONT "$_p" 2>/dev/null || true
        done
    done
    if [ "${1:-stop}" = stop ]; then
        _m=$(awk -v d="$SYS" '$2 == d || index($2, d "/") == 1 { n++ } END { print n + 0 }' /proc/mounts)
        _l=$(img_loops | tr '\n' ' ')
        if [ "$_m" -gt 0 ] || [ -n "$_l" ]; then
            t "userstore_check: WARNING mounts=$_m loops=$_l"
            zd_slog "USB-WARN: mounts=$_m loops=$_l"
        else
            t "userstore_check: clean (ready for USB)"
        fi
    fi
}
