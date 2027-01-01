#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# ZDroid KPW4 — 微信读书 trim-memory 级别对比测试（仅手动测试，不修改配置/不重启应用）
# 用法：
#   sh tools/test-weread-trim.sh
#       依次测试 RUNNING_LOW -> RUNNING_CRITICAL -> COMPLETE
#   sh tools/test-weread-trim.sh RUNNING_CRITICAL COMPLETE
#       只测试指定级别
#   TRIM_WAIT_S=15 sh tools/test-weread-trim.sh
#       改最长等待秒数（默认 20 秒；第 5/10 秒也会采样一次）
#   TRIM_NO_FILES=1 sh tools/test-weread-trim.sh
#       不写 kindle 日志文件，只输出到终端（可配合 ssh 'sh -s' 流式运行）
# 前提：Kindle 已进入 ZDroid，微信读书正在运行（不要在锁屏/冻结状态运行）。
# 默认结果同时写入 /mnt/base-us/zdroid-kpw4/logs/weread-trim-test-<时间>.txt 和 dumpsys 原始输出。

ZD=${ZD:-/mnt/base-us/zdroid-kpw4}
if [ -f "$ZD/runtime/lib/core.sh" ]; then
    . "$ZD/runtime/lib/core.sh"
    zd_load_conf 2>/dev/null || true
fi
W=${W:-/dev/shm/zdroid-kpw4}
PKG=${WEREAD_PKG:-com.tencent.weread.eink}
TRIM_WAIT_S=${TRIM_WAIT_S:-20}
case "$TRIM_WAIT_S" in ''|*[!0-9]*) TRIM_WAIT_S=20 ;; esac
[ "$TRIM_WAIT_S" -ge 5 ] || TRIM_WAIT_S=5
TRIM_NO_FILES=${TRIM_NO_FILES:-0}

case "${1:-}" in
    -h|--help)
        sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'
        exit 0 ;;
esac
LEVELS=${*:-RUNNING_LOW RUNNING_CRITICAL COMPLETE}

if ! command -v adb_sh_t >/dev/null 2>&1; then
    echo "[trim-test] 找不到 adb_sh_t（请确认在 ZDroid KPW4 上运行）" >&2
    exit 1
fi
if [ -f "$W/saver_frozen" ] || [ -f "$W/frozen" ]; then
    echo "[trim-test] 容器处于冻结/锁屏状态，请先唤醒并进入微信读书再运行" >&2
    exit 1
fi

PID=$(pidof "$PKG" 2>/dev/null | awk '{print $1}')
if [ -z "$PID" ]; then
    echo "[trim-test] $PKG 未运行，请先打开微信读书" >&2
    exit 1
fi

if [ "$TRIM_NO_FILES" = 1 ]; then
    OUT=/dev/null
else
    mkdir -p "$ZD/logs" 2>/dev/null || true
    STAMP=$(date '+%Y%m%d-%H%M%S')
    OUT="$ZD/logs/weread-trim-test-$STAMP.txt"
fi
say() {
    printf '%s\n' "$*"
    printf '%s\n' "$*" >> "$OUT" 2>/dev/null || true
}

_mem_mb() { # pid -> private + VmSwap MB（与 sleep.sh 的 weread_sleep_trim 口径一致）
    _p=$1
    _r=0; _s=0; _sw=0
    { read -r _ _r _s _ < "/proc/$_p/statm"; } 2>/dev/null || { echo "?"; return 1; }
    case "$_r:$_s" in ''|*[!0-9:]*) echo "?"; return 1 ;; esac
    _priv=$((_r - _s))
    [ "$_priv" -lt 0 ] && _priv=0
    _sw=$(awk '/^VmSwap:/{print $2; exit}' "/proc/$_p/status" 2>/dev/null)
    case "$_sw" in ''|*[!0-9]*) _sw=0 ;; esac
    echo $(( (_priv * 4 + _sw) / 1024 ))
}

_memfree_mb() {
    awk '/^MemFree:/{printf "%d", $2/1024; exit}' /proc/meminfo 2>/dev/null || echo "?"
}

_dump_meminfo() { # tag
    _tag=$1
    if [ "$TRIM_NO_FILES" = 1 ]; then
        _raw=$(adb_sh_t 15 "dumpsys meminfo $PKG" 2>&1 || true)
        _sum=$(printf '%s\n' "$_raw" | grep -E 'Native Heap|Dalvik Heap|TOTAL PSS|TOTAL RSS|Graphics|Unknown' 2>/dev/null | tr -s ' ' | tr '\n' ';')
        say "  meminfo[$_tag]: ${_sum:-（未匹配到摘要）}"
        return 0
    fi
    _f="$ZD/logs/weread-meminfo-${STAMP}-${_tag}.txt"
    adb_sh_t 15 "dumpsys meminfo $PKG" > "$_f" 2>&1 || true
    _sum=$(grep -E 'Native Heap|Dalvik Heap|TOTAL PSS|TOTAL RSS|Graphics|Unknown' "$_f" 2>/dev/null | tr -s ' ' | tr '\n' ';')
    say "  meminfo[$_tag]: ${_sum:-（未匹配到摘要，见 $_f）}"
    say "  meminfo 原始文件: $_f"
}

say "================ ZDroid KPW4 WeRead trim test ================"
say "time: $(date '+%F %T')  uptime: $(cut -d' ' -f1 /proc/uptime 2>/dev/null)s"
say "pkg: $PKG  pid: $PID  levels: $LEVELS"
say "baseline: private+VmSwap=$(_mem_mb "$PID")MB  MemFree=$(_memfree_mb)MB"
_dump_meminfo baseline
say

for lvl in $LEVELS; do
    case "$lvl" in
        RUNNING_MODERATE|RUNNING_LOW|RUNNING_CRITICAL|MODERATE|BACKGROUND|COMPLETE|UI_HIDDEN) ;;
        *) say "跳过未知级别: $lvl"; continue ;;
    esac
    _pid=$(pidof "$PKG" 2>/dev/null | awk '{print $1}')
    if [ -z "$_pid" ]; then
        say "[$lvl] $PKG 已不在运行，停止测试"
        break
    fi
    _before=$(_mem_mb "$_pid")
    _free0=$(_memfree_mb)
    say "=== $lvl ==="
    say "before: pid=$_pid  private+VmSwap=${_before}MB  MemFree=${_free0}MB"
    _t0=$(date +%s)
    _out=$(adb_sh_t 10 "am send-trim-memory $PKG $lvl" 2>&1)
    _rc=$?
    _t1=$(date +%s)
    sleep 5
    _pid5=$(pidof "$PKG" 2>/dev/null | awk '{print $1}')
    if [ -n "$_pid5" ]; then
        _mid=$(_mem_mb "$_pid5")
    else
        _mid="?"
    fi
    _free5=$(_memfree_mb)
    _out=$(printf '%s' "$_out" | tr '\r\n' '  ')
    say "command: am send-trim-memory $PKG $lvl  rc=$_rc  elapsed=$((_t1 - _t0))s"
    say "output: ${_out:-<empty>}"
    say "after(5s): pid=${_pid5:-<gone>}  private+VmSwap=${_mid}MB  MemFree=${_free5}MB"
    if [ "$TRIM_WAIT_S" -gt 10 ]; then
        sleep 5
        _pid10=$(pidof "$PKG" 2>/dev/null | awk '{print $1}')
        if [ -n "$_pid10" ]; then
            _mid10=$(_mem_mb "$_pid10")
        else
            _mid10="?"
        fi
        _free10=$(_memfree_mb)
        say "after(10s): pid=${_pid10:-<gone>}  private+VmSwap=${_mid10}MB  MemFree=${_free10}MB"
        sleep $((TRIM_WAIT_S - 10))
    elif [ "$TRIM_WAIT_S" -gt 5 ]; then
        sleep $((TRIM_WAIT_S - 5))
    fi
    _pid2=$(pidof "$PKG" 2>/dev/null | awk '{print $1}')
    if [ -n "$_pid2" ]; then
        _after=$(_mem_mb "$_pid2")
    else
        _after="?"
    fi
    _free1=$(_memfree_mb)
    say "after(${TRIM_WAIT_S}s): pid=${_pid2:-<gone>}  private+VmSwap=${_after}MB  MemFree=${_free1}MB"
    case "$_before:$_after" in *[!0-9:]*|'') ;; *)
        say "delta(${TRIM_WAIT_S}s): $((_after - _before))MB" ;;
    esac
    [ "$_pid2" = "$_pid" ] || say "注意: pid 发生变化（可能被系统回收/重启）"
    _dump_meminfo "$lvl"
    say
done

if [ "$TRIM_NO_FILES" = 1 ]; then
    say "未写入 Kindle 文件（TRIM_NO_FILES=1），以上结果仅在终端输出。"
else
    say "结果文件: $OUT"
fi
say "提示: 测试完请告知各等级 before/after，再决定是否改用 RUNNING_CRITICAL/COMPLETE 或放弃 trim。"
