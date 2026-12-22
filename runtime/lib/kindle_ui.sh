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
    stat -c %Y /mnt/base-us/documents > "$W/docs.mtime" 2>/dev/null || true
    fw_docs_mark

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
                    if [ "$(zd_timeout 5 lipc-get-prop com.lab126.kaf frameworkStarted 2>/dev/null)" = 1 ] && alive "$W/vdkaf.pid"; then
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

# Kindle 自己的崩溃转储（<进程>_<pid>_<版本>_crash_<月>_<日>_<时.分.秒>_<年>.tgz/txt/mbp1/.sdr）
fw_is_crash_dump() { # basename
    echo "$1" | grep -qE '^[A-Za-z][A-Za-z0-9.-]*_[0-9]+_[^/]*_crash_[A-Z][a-z][a-z]_[0-9]{1,2}_[0-9]{2}\.[0-9]{2}\.[0-9]{2}_[0-9]{4}\.(tgz|txt|mbp1|sdr)$'
}

# 回到 Kindle 时挪走书库目录里的 Kindle 崩溃转储，只留最近 6 份，避免污染书库与触发整库重扫
fw_tidy_crash() {
    _tc_d=/mnt/base-us/documents; _tc_k="$ZD/kindle-crash"; _tc_n=0
    for _tc_f in "$_tc_d"/*_crash_*.tgz "$_tc_d"/*_crash_*.txt "$_tc_d"/*_crash_*.mbp1; do
        [ -f "$_tc_f" ] || continue
        fw_is_crash_dump "${_tc_f##*/}" || continue
        mkdir -p "$_tc_k" 2>/dev/null || return 0
        mv -f "$_tc_f" "$_tc_k/" 2>/dev/null && _tc_n=$((_tc_n + 1))
        _tc_b=${_tc_f%.*}; [ -d "$_tc_b.sdr" ] && rm -rf "$_tc_b.sdr"
    done
    for _tc_s in "$_tc_d"/*_crash_*.sdr; do
        [ -d "$_tc_s" ] || continue; fw_is_crash_dump "${_tc_s##*/}" || continue
        _tc_b=${_tc_s%.sdr}
        [ -e "$_tc_b.tgz" ] || [ -e "$_tc_b.txt" ] || [ -e "$_tc_b.mbp1" ] || rm -rf "$_tc_s"
    done
    [ -d "$_tc_k" ] && ls -t "$_tc_k" 2>/dev/null | tail -n +7 | while read -r _tc_x; do rm -f "$_tc_k/$_tc_x"; done
    [ "$_tc_n" -gt 0 ] && { t "fw: moved $_tc_n Kindle crash file(s) out of documents to $_tc_k"; lipc-set-prop com.lab126.scanner doFullScan 1 2>/dev/null; }
    return 0
}

# 暂停 Kindle 时在内存里记时间标记和书库文件清单，回来时只重扫 Android 运行期间新增/改过的文件
fw_docs_mark() {
    rm -f "$W/docs.list" "$W/docs.list.t" "$W/docs.new"
    : > "$W/docs.mark" 2>/dev/null || return 0
    ( cd /mnt/base-us 2>/dev/null && find documents -type f 2>/dev/null | grep -v -e '\.sdr/' -e '/\.' > "$W/docs.list.t" && mv -f "$W/docs.list.t" "$W/docs.list" ) </dev/null >/dev/null 2>&1 &
    return 0
}

fw_docs_rescan() { # W dm0 dm1
    _fdr_w=$1; _fdr_full=
    if [ ! -f "$_fdr_w/docs.mark" ]; then
        [ -n "$2" ] && [ -n "$3" ] && [ "$2" != "$3" ] && _fdr_full="no mark to compare with"
    else
        ( cd /mnt/base-us 2>/dev/null && find documents -type f -newer "$_fdr_w/docs.mark" 2>/dev/null ) \
            | grep -v -e '\.sdr/' -e '/\.' -e '\.part$' -e '\.partial$' -e '\.tmp$' > "$_fdr_w/docs.new" 2>/dev/null
        _fdr_n=0; _fdr_c=0; _fdr_gone=0
        while IFS= read -r _fdr_f; do
            fw_is_crash_dump "${_fdr_f##*/}" && { _fdr_c=$((_fdr_c + 1)); continue; }
            _fdr_n=$((_fdr_n + 1))
        done < "$_fdr_w/docs.new"
        if [ -s "$_fdr_w/docs.list" ]; then
            while IFS= read -r _fdr_f; do
                [ -e "/mnt/base-us/$_fdr_f" ] || { _fdr_gone=1; break; }
            done < "$_fdr_w/docs.list"
        fi
        # vfat 修改时间只精确到 2 秒：目录变了却没找到新文件时宁可整库重扫
        [ -z "$_fdr_full" ] && [ "$_fdr_n" = 0 ] && [ "$_fdr_c" = 0 ] && [ -n "$2" ] && [ -n "$3" ] && [ "$2" != "$3" ] \
            && _fdr_full="library changed, nothing new found"
        [ "$_fdr_gone" = 1 ] && _fdr_full="files were removed"
        [ "$_fdr_n" -gt 30 ] && _fdr_full="$_fdr_n files changed"
        if [ -z "$_fdr_full" ] && [ "$_fdr_n" -gt 0 ]; then
            while IFS= read -r _fdr_f; do
                fw_is_crash_dump "${_fdr_f##*/}" && continue
                lipc-set-prop com.lab126.scanner reScanFile "/mnt/us/$_fdr_f" 2>/dev/null
            done < "$_fdr_w/docs.new"
            t "fw: asked the Kindle indexer to look at $_fdr_n new / changed file(s) in documents"
        fi
    fi
    if [ -n "$_fdr_full" ]; then
        lipc-set-prop com.lab126.scanner doFullScan 1 2>/dev/null
        t "fw: full library rescan ($_fdr_full)"
    fi
    rm -f "$_fdr_w/docs.mark" "$_fdr_w/docs.list" "$_fdr_w/docs.list.t" "$_fdr_w/docs.new"
    return 0
}

# 把随着框架停掉、还没回来的 Kindle 服务逐个起回去
fw_restore_running() {
    [ -s "$FWD/running0" ] || return 0
    _rr_now=" $(fw_running | tr '\n' ' ') "; _rr_n=0
    for _rr_s in $(cat "$FWD/running0" 2>/dev/null); do
        case "$_rr_s" in stackdumpd) continue ;; esac
        case "$_rr_now" in *" $_rr_s "*) continue ;; esac
        rm -f "/var/run/upstart/$_rr_s.restarts" "/var/local/upstart/$_rr_s.restarts" 2>/dev/null || true
        echo "$_rr_s" >> "$FWD/restored"
        zd_timeout 10 start "$_rr_s" >/dev/null 2>&1 && _rr_n=$((_rr_n + 1))
    done
    t "fw: $_rr_n dependent kindle services restarted"
}

# Kindle 界面冷启动（stop 模式）等待：按真实步骤监控并自愈（90s 未启动重 start；超时 restart framework 一次；总超时放弃）
fw_cold_wait() {
    _fc_t0=$(date +%s); _fc_ph=0; _fc_pt=$_fc_t0; _fc_rs=; _fc_st=; _fc_kst=; _fc_k4=; _fc_kpp=
    [ -f /etc/upstart/kppmainapp.conf ] && _fc_kpp=1
    if [ "$(awk '/^MemTotal:/{print $2}' /proc/meminfo 2>/dev/null)" -lt 350000 ] 2>/dev/null; then
        _fc_max=${FW_COLD_MAX:-720}; _fc_rsat=${FW_COLD_RESTART:-420}
    else
        _fc_max=${FW_COLD_MAX:-600}; _fc_rsat=${FW_COLD_RESTART:-300}
    fi
    while :; do
        _fc_now=$(date +%s); _fc_e=$((_fc_now - _fc_t0)); _fc_p=1
        pidof cvm >/dev/null 2>&1 && _fc_p=2
        [ "$(zd_timeout 5 lipc-get-prop com.lab126.kaf frameworkStarted 2>/dev/null)" = 1 ] && _fc_p=3
        if [ -n "$_fc_kpp" ]; then
            initctl status kppmainapp 2>/dev/null | grep -q 'start/' && _fc_p=4
            [ "$_fc_p" -ge 4 ] && zd_timeout 5 lipc-probe com.lab126.KPPMainApp 2>/dev/null | grep -qw go && _fc_p=5
        elif [ "$_fc_p" -ge 3 ]; then
            _fc_p=5
        fi
        if [ "$_fc_p" -gt "$_fc_ph" ]; then
            _fc_ph=$_fc_p; _fc_pt=$_fc_now
            t "fw: cold start reached step $_fc_p after ${_fc_e}s"
        fi
        # 书库程序 LIPC 就绪（step 5）后再停掉补画进程，避免 step 4->5 初始化期间露出几秒白屏
        if [ "$_fc_ph" -ge 5 ]; then
            _fw_stop_splash
            _fc_tsec=$_fc_e
            t "fw: kindle library up after ${_fc_e}s"
            return 0
        fi
        fw_hold_stackdumpd
        # 框架加载完 20 秒、framework_setup 也完成还没起 kppmainapp：自己补起（不能比登录服务早，否则显示“欢迎使用 Kindle”）
        if [ -n "$_fc_kpp" ] && [ "$_fc_ph" -eq 3 ] && [ -z "$_fc_kst" ] && [ $((_fc_now - _fc_pt)) -ge 20 ] \
           && grep -qx kppmainapp "$FWD/stopped" 2>/dev/null && ! initctl status framework_setup 2>/dev/null | grep -q 'start/'; then
            _fc_kst=1
            t "fw: library app not started by upstart 20 s after framework came up: starting it"
            ( start kppmainapp >/dev/null 2>&1 & )
        fi
        # kppmainapp 已启动（step 4）但 60 秒仍未 LIPC 就绪：重拉一次书库程序，避免一直停在进度提示直到总超时
        if [ -n "$_fc_kpp" ] && [ "$_fc_ph" -eq 4 ] && [ -z "$_fc_k4" ] && [ $((_fc_now - _fc_pt)) -ge 60 ]; then
            _fc_k4=1
            t "fw: KPPMainApp not ready 60 s after kppmainapp started: restarting kppmainapp once"
            ( zd_timeout 10 restart kppmainapp >/dev/null 2>&1 \
              || { zd_timeout 5 stop kppmainapp >/dev/null 2>&1; zd_timeout 10 start kppmainapp >/dev/null 2>&1; } ) </dev/null >/dev/null 2>&1 3>&- &
        fi
        if [ "$_fc_ph" -le 1 ] && [ -z "$_fc_st" ] && [ "$_fc_e" -ge 90 ] && ! initctl status framework 2>/dev/null | grep -q 'start/'; then
            _fc_st=1
            t "fw: framework job not running 90 s after start: starting it again"
            rm -f /var/run/upstart/framework.restarts /var/local/upstart/framework.restarts 2>/dev/null || true
            ( start framework >/dev/null 2>&1 & )
        fi
        if [ "$_fc_ph" -le 2 ] && [ -z "$_fc_rs" ] && [ "$_fc_e" -ge "$_fc_rsat" ]; then
            _fc_rs=1
            t "fw: framework still not up after ${_fc_e}s: restarting it once"
            printf '%s\n' "正在重新启动 Kindle 界面，请稍候…" > "$FWD/progress" 2>/dev/null || true
            rm -f /var/run/upstart/framework.restarts /var/local/upstart/framework.restarts 2>/dev/null || true
            ( restart framework >/dev/null 2>&1 || { stop framework >/dev/null 2>&1; start framework >/dev/null 2>&1; } ) </dev/null >/dev/null 2>&1 &
        fi
        if [ "$_fc_e" -ge "$_fc_max" ]; then
            t "fw: kindle ui still not up after ${_fc_e}s (step $_fc_ph): giving up the wait"
            printf '%s\n' "Kindle 界面还没有回来，请长按电源键重启" > "$FWD/progress" 2>/dev/null || true
            _fw_stop_splash
            zd_splash "Kindle 界面恢复超时，请长按电源键约 15 秒重启（书和设置不会丢）" 32
            return 1
        fi
        sleep 2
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
    NOFW=
    case "$_mode" in stop|stopfail) NOFW=1 ;; esac

    # 保存当前书库目录时间，回来时配合 docs.mark 只重扫 Android 运行期间变化过的文件
    _dm0=$(cat "$W/docs.mtime" 2>/dev/null)
    _dm1=$(stat -c %Y /mnt/base-us/documents 2>/dev/null)

    # freeze 模式立刻写回保存的 Kindle 书架画面（stop 模式紧接着会画恢复提示图，跳过写回避免中途闪出旧书架并留残影）
    if [ -z "$NOFW" ]; then
        if [ -f "$FWD/kindle-screen.raw" ] && [ -f "$FWD/geom" ]; then
            set -- $(cat "$FWD/geom")
            [ -n "$1" ] && dd if="$FWD/kindle-screen.raw" of=/dev/fb0 bs="$1" seek="$2" count="$3" 2>/dev/null || true
        fi
        [ -x "$FBINK" ] && "$FBINK" -q -s 2>/dev/null || true
    fi

    DISPLAY=:0 xinput enable kindle-input-pt 2>/dev/null || true
    killall -CONT awesome 2>/dev/null || true

    # 先拉回 mtp 并确认登记，再唤醒 volumd（否则 5.16+ 退出后插 USB 可能识别异常）
    if grep -qx mtp "$FWD/stopped" 2>/dev/null; then
        rm -f /var/run/upstart/mtp.restarts /var/local/upstart/mtp.restarts 2>/dev/null || true
        start mtp >/dev/null 2>&1 || true
        _mi=0
        while [ "$_mi" -lt 15 ]; do
            lipc-get-prop com.lab126.mtp isMtpStarted >/dev/null 2>&1
            [ $? = 3 ] || break
            usleep 200000 2>/dev/null || sleep 1
            _mi=$((_mi + 1))
        done
        t "fw: mtp back before volumd (waited $((_mi * 200)) ms)"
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
    _fc_fail=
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
    _fw_svp=
    FW_HOME_MAX=
    if [ -n "$NOFW" ]; then
        vdkaf_stop
        zd_splash "正在恢复 Kindle 书架，约需 1–2 分钟…" 34
        # 框架冷启动期间 Kindle 会多次刷白屏幕：按真实步骤持续补画提示，书库程序起来后由 fw_cold_wait 立即停掉
        (
            _se=3
            sleep 3
            while [ -d "$FWD" ] && [ ! -f "$FWD/splash.stop" ] && [ "$_se" -lt 660 ]; do
                _pgmsg=$(cat "$FWD/progress" 2>/dev/null)
                [ -n "$_pgmsg" ] || _pgmsg="正在恢复 Kindle 书架，约需 1–2 分钟…"
                if [ "$_se" -lt 15 ]; then
                    zd_splash "$_pgmsg" 34
                else
                    zd_splash "$_pgmsg（约 ${_se}s）…" 34
                fi
                sleep 10
                _se=$((_se + 10))
            done
        ) </dev/null >/dev/null 2>&1 &
        _sp_pid=$!
        # 框架先起，其余依赖服务跟着起（整体放后台，避免 post-start 卡住等待循环）
        (
            grep -qx framework "$FWD/stopped" 2>/dev/null && start framework >/dev/null 2>&1 || true
            for _s in $(cat "$FWD/stopped" 2>/dev/null); do
                case "$_s" in framework|kppmainapp|stackdumpd) continue ;; esac
                zd_timeout 15 start "$_s" >/dev/null 2>&1 || true
            done
        ) </dev/null >/dev/null 2>&1 &
        _fw_svp=$!
        fw_cold_wait || _fc_fail=1
        FW_HOME_MAX=5
    else
        # freeze 模式：秒级恢复服务并直回书架
        for _s in $(cat "$FWD/stopped" 2>/dev/null); do
            zd_timeout 10 start "$_s" >/dev/null 2>&1 || true
        done
        # 和上游一致：freeze 模式让服务启动/显示状态落稳 1 秒再去叫主页
        sleep 1
    fi

    # 叫书库回主页（stop 模式冷启动完成后 FW_HOME_MAX=5 次，不再干等；freeze 等 60s）
    if [ -z "${_fc_fail:-}" ]; then
        _kmax=${FW_HOME_MAX:-30}
        _ki=0
        if [ -f /etc/upstart/kppmainapp.conf ]; then
            while [ "$_ki" -lt "$_kmax" ]; do
                fw_hold_stackdumpd
                zd_timeout 5 lipc-probe com.lab126.KPPMainApp 2>/dev/null | grep -qw go && break
                sleep 2; _ki=$((_ki + 1))
            done
            t "fw: KPPMainApp ready after $((_ki * 2))s"
            # 就绪后立刻终止补画子进程并等待退出，避免延迟 fbink 覆盖刚画出的书架
            _fw_stop_splash
            zd_timeout 5 lipc-set-prop com.lab126.pillow disableEnablePillow enable 2>/dev/null || true
            [ -n "$NOFW" ] && sleep 2
            zd_timeout 5 lipc-set-prop com.lab126.appmgrd start "app://com.lab126.KPPMainApp?view=KPP_HOME" 2>/dev/null || true
            if [ -n "$NOFW" ]; then
                # KPW4 5.18.1 cold-start guard: KPP 可能比主页绘制先登记 lipc，3 秒后再推一次并整屏刷新，防白屏
                ( sleep 3; zd_timeout 5 lipc-set-prop com.lab126.appmgrd start "app://com.lab126.KPPMainApp?view=KPP_HOME" >/dev/null 2>&1 || true; sleep 1; [ -x "$FBINK" ] && "$FBINK" -q -s >/dev/null 2>&1 || true ) </dev/null >/dev/null 2>&1 &
            else
                # freeze 返回时旧 main 有 activeApp 校验；这里保留一次轻量重试，防止首条 KPP_HOME 被丢掉停在旧画面
                sleep 1
                _act=$(zd_timeout 5 lipc-get-prop -s com.lab126.appmgrd activeApp 2>/dev/null || true)
                case "$_act" in
                    *KPPMainApp*) t "fw: activeApp=$_act" ;;
                    *)
                        t "fw: KPP_HOME not active after freeze return (activeApp=${_act:-empty}), retrying once"
                        zd_timeout 5 lipc-set-prop com.lab126.appmgrd start "app://com.lab126.KPPMainApp?view=KPP_HOME" 2>/dev/null || true
                        sleep 1 ;;
                esac
            fi
            DISPLAY=:0 xrefresh 2>/dev/null || true
        else
            while [ "$_ki" -lt "$_kmax" ]; do
                fw_hold_stackdumpd
                [ "$(zd_timeout 5 lipc-get-prop com.lab126.kaf frameworkStarted 2>/dev/null)" = 1 ] && break
                sleep 2; _ki=$((_ki + 1))
            done
            _fw_stop_splash
            zd_timeout 5 lipc-set-prop com.lab126.pillow disableEnablePillow enable 2>/dev/null || true
            zd_timeout 5 lipc-set-prop com.lab126.appmgrd start "app://com.lab126.booklet.home" 2>/dev/null || true
            DISPLAY=:0 xrefresh 2>/dev/null || true
        fi
    fi

    # 主页已经出来了：恢复其余服务 / 去重 chroot 挂载移到后台，不拖慢返回书架
    if [ -n "$NOFW" ]; then
        _wi=0
        while [ -n "$_fw_svp" ] && kill -0 "$_fw_svp" 2>/dev/null && [ "$_wi" -lt 50 ]; do
            usleep 200000 2>/dev/null || sleep 1
            _wi=$((_wi + 1))
        done
        kill -0 "$_fw_svp" 2>/dev/null && t "fw: framework / services still starting after 10s wait: not waiting any longer"
        if grep -qx kppmainapp "$FWD/stopped" 2>/dev/null && ! initctl status kppmainapp 2>/dev/null | grep -q 'start/'; then
            t "fw: library app still not started: starting it"
            zd_timeout 15 start kppmainapp >/dev/null 2>&1 || true
        fi
        fw_restore_running
        # 框架冷启动后 chroot.conf 的挂载可能稍晚才出现：先同步清一次，120 秒后再兜底清一次（脱离当前进程，避免占住 USB）
        fw_chroot_dedupe
        setsid sh -c 'ZD="$1"; cd /; . "$ZD/runtime/lib/core.sh"; . "$ZD/runtime/lib/kindle_ui.sh"; sleep 120; fw_chroot_dedupe' _ "$ZD" </dev/null >>"$W/fw-after.log" 2>&1 3>&- 4>&- 5>&- 6>&- 7>&- 8>&- 9>&- &
    fi

    if grep -qx stackdumpd "$FWD/stopped" 2>/dev/null; then
        zd_timeout 10 start stackdumpd >/dev/null 2>&1 || true
    fi
    [ -f "$FWD/core_pattern" ] && cat "$FWD/core_pattern" > /proc/sys/kernel/core_pattern 2>/dev/null || true
    rm -rf "$FWD"

    # Android 运行期间书库目录有变化：10 秒后后台清理 Kindle 崩溃转储并只重扫新增/修改的文件
    _dm0=$(cat "$W/docs.mtime" 2>/dev/null || printf '%s' "$_dm0"); dm1_now=$(stat -c %Y /mnt/base-us/documents 2>/dev/null)
    [ -n "$dm1_now" ] && _dm1=$dm1_now
    rm -f "$W/docs.mtime"
    setsid sh -c 'ZD="$1"; dm0="$2"; dm1="$3"; cd /; . "$ZD/runtime/lib/core.sh"; . "$ZD/runtime/lib/kindle_ui.sh"; sleep 10; [ -d /mnt/base-us/documents ] || exit 0; fw_tidy_crash; fw_docs_rescan "$W" "$dm0" "$dm1"' _ "$ZD" "$_dm0" "$_dm1" </dev/null >>"$W/fw-after.log" 2>&1 3>&- 4>&- 5>&- 6>&- 7>&- 8>&- 9>&- &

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
