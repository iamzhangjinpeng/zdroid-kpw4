#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# ZDroid KPW4 — 微信读书专用热点 AOT 编译器（speed-profile）
# 用法：
#   sh zdroid-aot.sh status    查看当前 OAT 编译级别与 profile 大小
#   sh zdroid-aot.sh compile   强制执行 speed-profile 热点编译（带 -f，适合首次升级或手动重编）
#   sh zdroid-aot.sh smart     智能增量编译（不带 -f，交由 profman 精确方法去重，无真新增 0.2s 跳过）
#   sh zdroid-aot.sh speed     执行完整 speed 编译（耗时数分钟但覆盖全路径，推荐插电执行）
#   sh zdroid-aot.sh auto      看门狗充电空闲自动触发（同样走 profman 去重，零无效编译）
ZD=${ZD:-$(cd "$(dirname "$0")/.." && pwd)}
. "$ZD/runtime/lib/core.sh"
zd_load_conf

PKG=${WEREAD_PKG:-com.tencent.weread.eink}
MODE=${1:-status}

odex_path() {
    for _o in "$SYS"/data/app/"$PKG"-*/oat/arm/base.odex; do
        [ -f "$_o" ] && { echo "$_o"; return 0; }
    done
    return 1
}

oat_filter() {
    _o=$(odex_path) || { echo "none"; return 0; }
    # 只读 OAT 文件头前 32 KB（毫秒级，避免从 eMMC 全扫 68MB base.odex）
    _f=$(dd if="$_o" bs=4096 count=8 2>/dev/null | tr '\0' '\n' 2>/dev/null | awk '$0 == "compiler-filter" { getline; print; exit }')
    echo "${_f:-unknown}"
}

profile_bytes() {
    _pf="$SYS/data/misc/profiles/cur/0/$PKG/primary.prof"
    [ -f "$_pf" ] && wc -c < "$_pf" 2>/dev/null | tr -d ' ' || echo 0
}

# 原子锁：防看门狗 60s 周期或手动双击并发拉起多个 dex2oat
_aot_allowed=0
_odex_orig=
_odex_keep=
aot_acquire_lock() {
    _al="$W/aot.lock"
    if ! mkdir "$_al" 2>/dev/null; then
        _li=0
        while [ "$_li" -lt 5 ]; do
            _lp=$(cat "$_al/pid" 2>/dev/null)
            [ -n "$_lp" ] && break
            usleep 100000 2>/dev/null || sleep 1
            _li=$((_li + 1))
        done
        if [ -n "$_lp" ] && kill -0 "$_lp" 2>/dev/null; then
            return 1
        fi
        rm -rf "$_al" 2>/dev/null || true
        mkdir "$_al" 2>/dev/null || return 1
    fi
    echo $$ > "$_al/pid"
    echo $$ > "$W/aot.pid"
    trap 'rm -f "$W/aot.pid" "$W/aot.lock/pid"; [ "${_aot_allowed:-0}" = 1 ] && rm -f "$X/aot.allow"; [ -n "${_odex_keep:-}" ] && [ -f "$_odex_keep" ] && [ -n "${_odex_orig:-}" ] && mv -f "$_odex_keep" "$_odex_orig" 2>/dev/null || true; rmdir "$W/aot.lock" 2>/dev/null' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM HUP
    return 0
}

case "$MODE" in
    status)
        _o=$(odex_path || true)
        _sz=0
        [ -n "$_o" ] && _sz=$(ls -lh "$_o" 2>/dev/null | awk '{print $5}')
        echo "package:         $PKG"
        echo "compiler-filter: $(oat_filter)"
        echo "base.odex size:  ${_sz:-0}"
        echo "profile bytes:   $(profile_bytes)"
        exit 0 ;;
    auto)
        # 仅当容器已开机、当前在充电、用户空闲且未在进行首次预校验时，走 profman 无 -f 去重检查
        [ -f "$W/booted" ] && [ ! -f "$W/frozen" ] && [ ! -f "$W/saver_frozen" ] && [ ! -f "$X/aot.allow" ] || exit 0
        aot_acquire_lock || exit 0
        _cur_f=$(oat_filter)
        case "$_cur_f" in
            speed|everything)
                : > "$W/aot.done" 2>/dev/null || true
                t "aot(auto): already $_cur_f, skipping to avoid downgrade"
                exit 0 ;;
        esac
        _now=$(date +%s 2>/dev/null || echo 0); _now=${_now:-0}
        _last=$(cat "$SYS/data/.zd-aot.ts" 2>/dev/null || echo 0); _last=${_last:-0}
        _cur_pb=$(profile_bytes); _cur_pb=${_cur_pb:-0}
        _last_pb=$(cat "$SYS/data/.zd-aot.pb" 2>/dev/null || echo 0)
        case "$_last_pb" in ''|*[!0-9]*) _last_pb=0 ;; esac
        _int_s=$(( ${AOT_BOOT_INTERVAL_D:-7} * 86400 ))
        [ "$_int_s" -le 0 ] 2>/dev/null && _int_s=604800
        if [ "$_cur_f" = speed-profile ]; then
            # 已是 speed-profile：至少间隔 7 天且时钟有效才进入充电空闲等待（档案变化在 SIGUSR1 刷盘后再比对）
            if [ "$_now" -lt 1700000000 ] 2>/dev/null || [ $((_now - _last)) -lt "$_int_s" ] 2>/dev/null; then
                : > "$W/aot.done" 2>/dev/null || true
                exit 0
            fi
        fi
        # 先等待用户空闲 60 秒（避免阅读翻页中途抢占单核 CPU；已持锁防止看门狗 60s 重复拉起）
        sleep 60
        [ -f "$W/booted" ] && [ ! -f "$W/frozen" ] && [ ! -f "$W/saver_frozen" ] || exit 0
        if [ -f "$W/lastinput" ]; then
            _li=$(stat -c %Y "$W/lastinput" 2>/dev/null || echo 0)
            _n2=$(date +%s 2>/dev/null || echo 0)
            if [ $((_n2 - _li)) -lt 45 ] 2>/dev/null; then
                t "aot(auto): user active recently, will retry next tick"
                exit 0
            fi
        fi
        if [ "$(lipc-get-prop com.lab126.powerd isCharging 2>/dev/null | tr -cd '0-9')" != 1 ]; then
            t "aot(auto): unplugged before start, will retry next charge"
            exit 0
        fi
        # 先通知微信读书把内存中的 JIT 热点刷盘，再复核档案大小
        _wpid=$(pidof "$PKG" 2>/dev/null | awk '{print $1}')
        if [ -n "$_wpid" ]; then
            kill -USR1 "$_wpid" 2>/dev/null || true
            sleep 2
        fi
        _pb=$(profile_bytes); _pb=${_pb:-0}
        if [ "$_pb" -lt 4096 ] 2>/dev/null; then
            exit 0
        fi
        _min_grow=${AOT_PROFILE_MIN_GROW:-512}
        if [ "$_cur_f" = speed-profile ]; then
            if [ "$_pb" -le "$_last_pb" ] 2>/dev/null \
               || [ $((_pb - _last_pb)) -lt "$_min_grow" ] 2>/dev/null; then
                # 无增长或仅 JIT 重建抖动：刷新基线，避免充电空闲反复空跑
                if [ "$_pb" -ne "$_last_pb" ] 2>/dev/null; then
                    echo "$_pb" > "$SYS/data/.zd-aot.pb" 2>/dev/null || true
                fi
                : > "$W/aot.done" 2>/dev/null || true
                t "aot(auto): profile not grown enough (${_last_pb}B -> ${_pb}B), skipping"
                exit 0
            fi
        fi ;;
    compile|smart|speed)
        [ -f "$W/booted" ] || { echo "ZDroid container is not booted."; exit 1; }
        aot_acquire_lock || { echo "AOT compile already running."; exit 2; } ;;
    *)
        echo "Usage: $0 [status|compile|smart|speed|auto]"
        exit 1 ;;
esac

TARGET_FILTER=speed-profile
[ "$MODE" = speed ] && TARGET_FILTER=speed
FORCE_FLAG="-f"
# 已经是 speed-profile 时的 smart/auto 模式使用 --check-prof true（不加 -f），确保 Android 7.1 真正走 profman 去重判定
_before_f=$(oat_filter)
if [ "$MODE" = smart ] || { [ "$MODE" = auto ] && [ "$_before_f" = speed-profile ]; }; then
    FORCE_FLAG="--check-prof true"
fi

# 检查系统盘余量（至少留 120MB，防止 base.odex 写爆 ext4）
_free_mb=$(df -Pm "$SYS" 2>/dev/null | awk 'NR==2 {print $4}')
if [ "${_free_mb:-0}" -lt 120 ] 2>/dev/null; then
    t "aot: low disk (${_free_mb:-0}MB < 120MB), aborting"
    exit 1
fi

# 通知微信读书把内存中的 JIT profile 刷盘（auto 模式前面已刷过，不重复）
if [ "$MODE" != auto ]; then
    _wpid=$(pidof "$PKG" 2>/dev/null | awk '{print $1}')
    if [ -n "$_wpid" ]; then
        kill -USR1 "$_wpid" 2>/dev/null || true
        sleep 2
    fi
fi

_pb=$(profile_bytes); _pb=${_pb:-0}
t "aot($MODE): starting $TARGET_FILTER ($FORCE_FLAG) for $PKG (profile=${_pb}B, before=$_before_f)"

# 硬链接零拷贝保护旧 base.odex：installd 会在编译前 unlink 旧路径，若中途超时/被杀立刻回滚防写残
_odex_orig=$(odex_path || true)
_odex_keep=
if [ -n "$_odex_orig" ] && [ -s "$_odex_orig" ]; then
    _odex_keep="${_odex_orig}.zdkeep"
    rm -f "$_odex_keep" 2>/dev/null || true
    ln "$_odex_orig" "$_odex_keep" 2>/dev/null || _odex_keep=
fi

# 授权 dex2oat-wrap 放行本次宿主编译，以低优先级单线程运行（最长 10 分钟；nice 放进容器命令内）
_aot_allowed=1
: > "$X/aot.allow" 2>/dev/null || true
chmod 644 "$X/aot.allow" 2>/dev/null || true
_t0=$(cut -d. -f1 /proc/uptime 2>/dev/null || echo 0)
_aot_rc=0
_aot_out=$(adb_sh_t 600 "nice -n 15 cmd package compile -m $TARGET_FILTER $FORCE_FLAG $PKG" 2>&1) || _aot_rc=$?
_after=$(oat_filter)
_aot_bad=0
case "$_aot_out" in *Failure*|*Error*|*Exception*) _aot_bad=1 ;; esac
if [ "$_aot_rc" -eq 0 ] && [ "$_aot_bad" -eq 0 ] && [ "$_after" = "$TARGET_FILTER" ]; then
    rm -f "$X/aot.allow" "$_odex_keep" 2>/dev/null || true
    _t1=$(cut -d. -f1 /proc/uptime 2>/dev/null || echo 0)
    _dt=$((_t1 - _t0))
    _after_pb=$(profile_bytes); _after_pb=${_after_pb:-0}
    # cmd package compile 常会清空 primary.prof；若把 0 写入 .zd-aot.pb，下次开机会被 warmup
    # 误判为「0 -> N」有新热点，反复跑 --check-prof（日志可见 prof=7154B -> 0B）。
    _save_pb=$_after_pb
    if [ "${_save_pb:-0}" -lt 4096 ] 2>/dev/null && [ "${_pb:-0}" -ge 4096 ] 2>/dev/null; then
        _save_pb=$_pb
    fi
    date +%s > "$SYS/data/.zd-aot.ts" 2>/dev/null || true
    echo "$_save_pb" > "$SYS/data/.zd-aot.pb" 2>/dev/null || true
    : > "$W/aot.done" 2>/dev/null || true
    if [ "$FORCE_FLAG" != "-f" ] && [ "$_dt" -le 15 ]; then
        # profman 已确认无实质新增：结束磨合，避免 primary.prof 重建后的字节抖动反复弹窗
        _wm=${AOT_WARMUP_RUNS:-5}
        case "$_wm" in ''|*[!0-9]*) _wm=5 ;; esac
        echo "$_wm" > "$SYS/data/.zd-aot.warmup" 2>/dev/null || true
        t "aot($MODE): profman skipped in ${_dt}s (no significant new hotspots, prof=${_after_pb}B, saved=${_save_pb}B, warmup=done)"
    else
        t "aot($MODE): finished in ${_dt}s (after=$_after, prof=${_pb}B -> ${_after_pb}B, saved=${_save_pb}B)"
    fi
else
    rm -f "$X/aot.allow"
    _msg=$(printf '%s' "$_aot_out" | tr '\r\n' ' ' | cut -c1-160)
    if [ -n "$_odex_keep" ] && [ -f "$_odex_keep" ]; then
        mv -f "$_odex_keep" "$_odex_orig" 2>/dev/null || true
        t "aot: compile incomplete (got=$_after, out=$_msg), restored previous base.odex (filter=$(oat_filter))"
    else
        t "aot: compile failed or timed out (filter=$_after, out=$_msg)"
    fi
    exit 1
fi
