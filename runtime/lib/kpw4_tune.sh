# SPDX-License-Identifier: GPL-3.0-or-later
# ZDroid KPW4 — KPW4 (i.MX6SLL / 4.1.15 / 512MB) 内核模块、内存、Swap 与 I/O 调优

# --- 1. 4.1.15 内核模块加载（严格校验 uname -v 全匹配）---
kmod_unamev_match() { # uname-v-file expected
    while IFS= read -r _line || [ -n "$_line" ]; do
        [ "$_line" = "$2" ] && return 0
    done < "$1"
    return 1
}

kmod_find_dir() {
    _krel=$(uname -r)
    _kv=$(uname -v)
    _base="$ZD/kmod/$_krel"
    [ -d "$_base" ] || return 1
    for _d in "$_base"/*/; do
        [ -f "${_d}uname-v" ] && kmod_unamev_match "${_d}uname-v" "$_kv" && { echo "${_d%/}"; return 0; }
    done
    return 1
}

kmod_load() {
    _d=$(kmod_find_dir) || {
        if ! grep -qw vndbinder /proc/misc 2>/dev/null; then
            t "kmod: NO matching 4.1.15 module set for '$(uname -v)'"
            return 1
        fi
        return 0
    }
    for _m in uinput binder; do
        [ -f "$_d/$_m.ko" ] || continue
        grep -q "^$_m " /proc/modules 2>/dev/null && continue
        case "$_m" in
            binder) grep -qw vndbinder /proc/misc 2>/dev/null && continue ;;
            uinput) grep -qw uinput /proc/misc 2>/dev/null && continue ;;
        esac
        if insmod "$_d/$_m.ko" 2>>"$LOG"; then
            t "kmod: loaded $_m (${_d##*/})"
        else
            t "kmod: insmod $_m.ko failed"
            [ "$_m" = binder ] && return 1
        fi
    done

    # 可选 zram.ko（5.14–5.15 固件内核未内置 zram 时加载）
    _xz="$ZD/kmod/extra/$(uname -r)/${_d##*/}/zram.ko"
    if [ "${ZRAM_MB:-256}" -gt 0 ] 2>/dev/null && [ -f "$_xz" ] && [ ! -e /sys/block/zram0 ]; then
        insmod "$_xz" num_devices=1 2>>"$LOG" && t "kmod: loaded extra zram.ko" || true
    fi

    # 补建字符设备节点（misc 主设备号 10）
    for _spec in vndbinder:vndbinder uinput:uinput; do
        _name=${_spec%%:*}; _node="/dev/${_spec#*:}"
        [ -e "$_node" ] && continue
        _minor=$(awk -v m="$_name" '$2 == m {print $1}' /proc/misc 2>/dev/null)
        [ -n "$_minor" ] && mknod "$_node" c 10 "$_minor" && t "kmod: mknod $_node"
    done
    return 0
}

# --- 2. 内存 / VM / zram0 / 二级 Swapfile / KSM ---
_vm_save_set() { # key val
    _f="/proc/sys/vm/$1"
    [ -w "$_f" ] || return 0
    [ -f "$W/vm.$1.orig" ] || cat "$_f" > "$W/vm.$1.orig" 2>/dev/null || true
    echo "$2" > "$_f" 2>/dev/null || true
}

_zram_pick_algo() {
    _af=/sys/block/zram0/comp_algorithm
    [ -w "$_af" ] || return 0
    for _a in lz4 lzo; do
        grep -qw "$_a" "$_af" 2>/dev/null && { echo "$_a" > "$_af" 2>/dev/null && break; }
    done
}

kpw4_mem_on() {
    # 4.1.15 512MB 必须开 overcommit_memory=1，否则 zygote fork / ART mmap 被拒
    _vm_save_set overcommit_memory 1
    _vm_save_set page-cluster 0
    _vm_save_set swappiness "${VM_SWAPPINESS:-100}"
    _vm_save_set vfs_cache_pressure 60
    _vm_save_set dirty_background_ratio 5
    _vm_save_set dirty_ratio 15
    _vm_save_set dirty_expire_centisecs 3000
    _vm_save_set dirty_writeback_centisecs 1500
    _vm_save_set stat_interval 10

    # min_free_kbytes 只往上调
    if [ -w /proc/sys/vm/min_free_kbytes ]; then
        _cur=; read -r _cur < /proc/sys/vm/min_free_kbytes 2>/dev/null || _cur=0
        [ "${_cur:-0}" -lt "${VM_MIN_FREE_KB:-4096}" ] 2>/dev/null && _vm_save_set min_free_kbytes "${VM_MIN_FREE_KB:-4096}"
    fi

    # 按屏设空闲页余量（对齐上游 0.4.123 12-25 翻页卡顿优化）：KPW4 1072x1448 32 位图约 6064 kB，
    # 4.1.15 若有 extra_free_kbytes 则设为 1.5 张屏图（~9096 kB，上限 MemTotal 5%），让 kswapd 提前回收避免翻页 allocstall
    if [ -w /proc/sys/vm/extra_free_kbytes ]; then
        _efk_mt=$(awk '/^MemTotal:/{print $2; exit}' /proc/meminfo 2>/dev/null)
        _efk_v=${VM_EXTRA_FREE_KB:-auto}
        case "$_efk_v" in
            auto)
                _efk_frame=$(( ${KPW4_W:-1072} * ${KPW4_H:-1448} * 4 / 1024 ))
                _efk_v=$(( _efk_frame * 3 / 2 ))
                [ -n "$_efk_mt" ] && [ "$_efk_mt" -gt 0 ] 2>/dev/null && [ "$_efk_v" -gt $((_efk_mt / 20)) ] && _efk_v=$((_efk_mt / 20)) ;;
            0|off|*[!0-9]*) _efk_v= ;;
        esac
        if [ -n "$_efk_v" ] && [ "$_efk_v" -gt 0 ] 2>/dev/null; then
            _efk_cur=; read -r _efk_cur < /proc/sys/vm/extra_free_kbytes 2>/dev/null || _efk_cur=0
            case "$_efk_cur" in ''|*[!0-9]*) _efk_cur=0 ;; esac
            if [ "$_efk_v" -gt "$_efk_cur" ] 2>/dev/null; then
                _vm_save_set extra_free_kbytes "$_efk_v"
                t "mem: extra_free_kbytes $_efk_cur -> $_efk_v kB"
            fi
        fi
    fi

    # KSM：单核 A9 + 单应用默认明确关闭，避免 ksmd 周期性抢占单核与污染缓存
    if [ -w /sys/kernel/mm/ksm/run ]; then
        [ -f "$W/ksm.orig" ] || cat /sys/kernel/mm/ksm/run > "$W/ksm.orig" 2>/dev/null || true
        if [ "${KSM_ENABLE:-0}" = 1 ]; then
            echo 64 > /sys/kernel/mm/ksm/pages_to_scan 2>/dev/null || true
            echo 500 > /sys/kernel/mm/ksm/sleep_millisecs 2>/dev/null || true
            echo 1 > /sys/kernel/mm/ksm/run 2>/dev/null || true
        else
            echo 0 > /sys/kernel/mm/ksm/run 2>/dev/null || true
        fi
    fi

    # Tier 1 Swap: zram0 (256 MB, prio 100)
    _z=/sys/block/zram0
    _zmb=${ZRAM_MB:-256}
    if [ -e "$_z/disksize" ] && [ "$_zmb" -gt 0 ] 2>/dev/null; then
        _want=$((_zmb * 1048576))
        if grep -q '^/dev/zram0 ' /proc/swaps 2>/dev/null; then
            _cur_sz=$(cat "$_z/disksize" 2>/dev/null || echo 0)
            if [ "$_cur_sz" -lt "$_want" ] 2>/dev/null; then
                _used=$(awk '$1 == "/dev/zram0" {print $4}' /proc/swaps)
                _avail=$(awk '/^MemAvailable:/{a=$2} /^MemFree:/{f=$2} /^Cached:/{c=$2} END{print (a ? a : f+c)}' /proc/meminfo)
                if [ "${_avail:-0}" -gt $(( ${_used:-0} + 80000 )) ] 2>/dev/null && swapoff /dev/zram0 2>/dev/null; then
                    echo 1 > "$_z/reset" 2>/dev/null || true
                    _zram_pick_algo
                    if echo "$_want" > "$_z/disksize" && mkswap /dev/zram0 >/dev/null 2>&1 && { swapon -p 100 /dev/zram0 2>/dev/null || swapon /dev/zram0 2>/dev/null; }; then
                        t "mem: zram0 grown to ${_zmb}MB (prio 100)"
                    else
                        echo 1 > "$_z/reset" 2>/dev/null || true
                        echo $((128 * 1048576)) > "$_z/disksize" && mkswap /dev/zram0 >/dev/null 2>&1 && swapon /dev/zram0 2>/dev/null || true
                    fi
                fi
            fi
        else
            [ "$(cat "$_z/disksize" 2>/dev/null)" != 0 ] && echo 1 > "$_z/reset" 2>/dev/null || true
            if [ "$(cat "$_z/disksize" 2>/dev/null)" = 0 ]; then
                _zram_pick_algo
                echo "$_want" > "$_z/disksize" && mkswap /dev/zram0 >/dev/null 2>&1 \
                    && { swapon -p 100 /dev/zram0 2>/dev/null || swapon /dev/zram0 2>/dev/null; } \
                    && t "mem: zram0 ${_zmb}MB on (prio 100)"
            fi
        fi
    fi

    # Tier 2 Swap: 磁盘 vdswap.img (128 MB, prio 10，防 2.1.2/2.1.4 大图章节 OOM 兜底)
    _smb=${SWAPFILE_MB:-128}
    _sf="$SYS/vdswap.img"
    if [ "$_smb" -gt 0 ] 2>/dev/null && ! grep -q "^$_sf " /proc/swaps 2>/dev/null; then
        _have=$(( $(stat -c %s "$_sf" 2>/dev/null || echo 0) / 1048576 ))
        if [ "$_have" != "$_smb" ]; then
            rm -f "$_sf"
            _free_mb=$(df -Pm "$SYS" 2>/dev/null | awk 'NR==2 {print $4}')
            if [ "${_free_mb:-0}" -gt 384 ] 2>/dev/null; then
                t "mem: creating ${_smb}MB swapfile $_sf"
                nice -n 19 dd if=/dev/zero of="$_sf" bs=1048576 count="$_smb" 2>/dev/null \
                    && chmod 600 "$_sf" && mkswap "$_sf" >/dev/null 2>&1 || rm -f "$_sf"
            fi
        fi
        if [ -f "$_sf" ]; then
            { swapon -p 10 "$_sf" 2>/dev/null || swapon "$_sf" 2>/dev/null; } \
                && t "mem: swapfile ${_smb}MB on (prio 10)"
        fi
    fi

    # eMMC 预读 128 KB、loop/loopd 设备预读 64 KB + noop 调度器 + 关 add_random/iostats（降单核 I/O 开销）
    : > "$W/readahead.orig"
    : > "$W/iosched.orig"
    _bt_save=0
    [ -f "$W/blk_tunables.orig" ] || { : > "$W/blk_tunables.orig"; _bt_save=1; }
    for _b in /sys/block/mmcblk[0-9] /sys/block/loop[0-9]* /sys/block/loopd[0-9]*; do
        [ -d "$_b" ] || continue
        _ra_target=128
        case "$_b" in */loop*) [ -s "$_b/loop/backing_file" ] || continue; _ra_target=64 ;; esac
        if [ -w "$_b/queue/read_ahead_kb" ]; then
            _old=; read -r _old < "$_b/queue/read_ahead_kb" 2>/dev/null || true
            if [ -n "$_old" ] && [ "$_old" != "$_ra_target" ] 2>/dev/null; then
                echo "$_b $_old" >> "$W/readahead.orig"
                echo "$_ra_target" > "$_b/queue/read_ahead_kb" 2>/dev/null || true
            fi
        fi
        if [ -w "$_b/queue/scheduler" ]; then
            _sraw=$(cat "$_b/queue/scheduler" 2>/dev/null)
            _scur=$(printf '%s' "$_sraw" | sed -n 's/.*\[\([^]]*\)\].*/\1/p')
            case " $_sraw " in
                *" noop "*)
                    [ "$_scur" != noop ] && echo noop > "$_b/queue/scheduler" 2>/dev/null && echo "$_b $_scur" >> "$W/iosched.orig" ;;
            esac
        fi
        for _bt in add_random iostats; do
            if [ -w "$_b/queue/$_bt" ]; then
                _bto=; read -r _bto < "$_b/queue/$_bt" 2>/dev/null || true
                if [ -n "$_bto" ] && [ "$_bto" != 0 ]; then
                    [ "$_bt_save" = 1 ] && echo "$_b/queue/$_bt $_bto" >> "$W/blk_tunables.orig"
                    echo 0 > "$_b/queue/$_bt" 2>/dev/null || true
                fi
            fi
        done
    done
}

kpw4_mem_restore() {
    _sf="$SYS/vdswap.img"
    grep -q "^$_sf " /proc/swaps 2>/dev/null && swapoff "$_sf" 2>/dev/null || true
    for _k in overcommit_memory page-cluster swappiness vfs_cache_pressure dirty_background_ratio dirty_ratio dirty_expire_centisecs dirty_writeback_centisecs stat_interval min_free_kbytes extra_free_kbytes; do
        [ -f "$W/vm.$_k.orig" ] || continue
        cat "$W/vm.$_k.orig" > "/proc/sys/vm/$_k" 2>/dev/null || true
        rm -f "$W/vm.$_k.orig"
    done
    if [ -f "$W/ksm.orig" ]; then
        cat "$W/ksm.orig" > /sys/kernel/mm/ksm/run 2>/dev/null || true
        rm -f "$W/ksm.orig"
    fi
    if [ -f "$W/readahead.orig" ]; then
        while read -r _b _old; do [ -w "$_b/queue/read_ahead_kb" ] && echo "$_old" > "$_b/queue/read_ahead_kb" 2>/dev/null || true; done < "$W/readahead.orig"
        rm -f "$W/readahead.orig"
    fi
    if [ -f "$W/iosched.orig" ]; then
        while read -r _b _old; do [ -w "$_b/queue/scheduler" ] && echo "$_old" > "$_b/queue/scheduler" 2>/dev/null || true; done < "$W/iosched.orig"
        rm -f "$W/iosched.orig"
    fi
    if [ -f "$W/blk_tunables.orig" ]; then
        while read -r _bf _bv; do [ -w "$_bf" ] && echo "$_bv" > "$_bf" 2>/dev/null || true; done < "$W/blk_tunables.orig"
        rm -f "$W/blk_tunables.orig"
    fi
}

# --- 3. 4.1.15 双层 loop 页缓存去重 ---
# 诊断证据（diag ANR）：翻页 Input dispatching timed out 5.6s，同期 WeRead/system_server 数千次
# major fault + falcon_blkd/kswapd 飙高。阅读中仍 --drop 会打掉 odex/apk 页缓存，下一翻页从 eMMC
# 主缺页读回，单核被 I/O 堵住数秒。
# 策略：after_boot ready（$W/ui.ready）之前绝不 drop（进书期猛清会卡启动）；ready 后前 60s 可用
# 较短间隔清冗余，再拉长到阅读间隔；触摸后 CACHE_DEDUP_IDLE_S 秒内跳过 drop。
kpw4_dedup_start() {
    [ -x "$ZD/bin/vdloopdio" ] && [ -f "$SYSTEM_IMG" ] || return 0
    alive "$W/dedup.pid" && return 0

    # vdloop Mode 2（或 >=4.4 LOOP_SET_DIRECT_IO）激活时 /sys/block/<dev>/loop/dio=1，
    # 已无 vfat/eMMC 重复页缓存，免去定时 --drop；Mode 1 时 dio=0，仍照常按 idle-skip 去重。
    _dd_dio=1; _dd_any=0
    for _dd_l in $(img_loops); do
        _dd_any=1
        [ "$(cat "/sys/block/$_dd_l/loop/dio" 2>/dev/null)" = 1 ] || { _dd_dio=0; break; }
    done
    if [ "$_dd_any" = 1 ] && [ "$_dd_dio" = 1 ]; then
        if [ ! -f "$W/dedup.dio_skip" ]; then
            : > "$W/dedup.dio_skip" 2>/dev/null || true
            t "mem: loop cache dedup skipped (direct I/O / vdloop mode 2 active: $(img_loops | tr '\n' ' '))"
        fi
        return 0
    fi
    rm -f "$W/dedup.dio_skip" 2>/dev/null || true

    _d=$(awk '$2 == "/mnt/base-us" {print $1}' /proc/mounts | tail -n 1)
    # 兼容 KPW4 的 /dev/loop/0 与 /dev/loop0 两种设备名格式
    _n=$(printf '%s' "${_d##*/}" | sed 's/^loop//')
    _bk=
    case "$_d" in /dev/loop*)
        _bk=$(cat "/sys/block/loop$_n/loop/backing_file" 2>/dev/null)
        case "$_bk" in /dev/*) [ -b "$_bk" ] || _bk= ;; *) _bk= ;; esac ;;
    esac
    _boot_s=${CACHE_DEDUP_BOOT_S:-3}
    _read_s=${CACHE_DEDUP_S:-15}
    _idle_s=${CACHE_DEDUP_IDLE_S:-45}
    (
        _t_ready=
        while [ -f "$W/pid" ]; do
            if [ -f "$W/frozen" ] || [ -f "$W/saver_frozen" ]; then
                sleep 30
                continue
            fi
            # 微信读书/桌面未 ready 前不 drop，避免启动窗 3s 清缓存打冷 odex（diag: 进书干等 + TIME_TICK ANR）
            if [ ! -f "$W/ui.ready" ]; then
                sleep 5
                continue
            fi
            _up=$(cut -d. -f1 /proc/uptime 2>/dev/null || echo 0)
            if [ -z "$_t_ready" ]; then
                _t_ready=$_up
            fi
            _iv=$_read_s
            [ $((_up - _t_ready)) -lt 60 ] 2>/dev/null && _iv=$_boot_s

            # 触摸活跃窗口内跳过 drop，避免打掉正在用的 base.odex / 字形页缓存。
            # 优先 touch_ts/lasttouch（随触摸更新）；lastinput 可能仅随 poke 节流刷新。
            # 取所有来源中「最新一次触摸」的年龄，与 wall-clock 比较。
            _skip=0
            if [ "$_idle_s" -gt 0 ] 2>/dev/null; then
                _now=$(date +%s 2>/dev/null || echo 0)
                case "$_now" in ''|*[!0-9]*) _now=0 ;; esac
                if [ "$_now" -gt 0 ] 2>/dev/null; then
                    _best=
                    for _tsf in "$X/touch_ts" "$X/lasttouch" "$W/lastinput"; do
                        [ -e "$_tsf" ] || continue
                        _ts=
                        read -r _ts < "$_tsf" 2>/dev/null || _ts=
                        case "$_ts" in ''|*[!0-9]*) _ts=$(stat -c %Y "$_tsf" 2>/dev/null || echo 0) ;; esac
                        case "$_ts" in ''|*[!0-9]*) continue ;; esac
                        # 内容若是 uptime 量级（远小于 epoch），改用 mtime
                        if [ "$_ts" -lt 1000000000 ] 2>/dev/null; then
                            _ts=$(stat -c %Y "$_tsf" 2>/dev/null || echo 0)
                            case "$_ts" in ''|*[!0-9]*) continue ;; esac
                        fi
                        _age=$((_now - _ts))
                        [ "$_age" -ge 0 ] 2>/dev/null || continue
                        if [ -z "$_best" ] || [ "$_age" -lt "$_best" ] 2>/dev/null; then
                            _best=$_age
                        fi
                    done
                    if [ -n "$_best" ] && [ "$_best" -lt "$_idle_s" ] 2>/dev/null; then
                        _skip=1
                    fi
                fi
            fi
            if [ "$_skip" = 0 ]; then
                "$ZD/bin/vdloopdio" --drop "$SYSTEM_IMG" $_bk 2>/dev/null || true
                # 与 poke 时间线对齐：仅在真正 drop 时记一行（频率低，可忽略开销）
                if [ -f "$W/touchtrace.on" ]; then
                    _de=$(date +%s 2>/dev/null || echo 0)
                    _du=0
                    read -r _du _ < /proc/uptime 2>/dev/null || _du=0
                    printf 'epoch=%s up=%s drop\n' "$_de" "$_du" >> "$W/touchtrace.log" 2>/dev/null || true
                fi
            fi
            sleep "$_iv"
        done
    ) </dev/null >/dev/null 2>&1 &
    echo $! > "$W/dedup.pid"
    t "mem: loop cache dedup started ($SYSTEM_IMG${_bk:+ + $_bk}, boot ${_boot_s}s / read ${_read_s}s, idle-skip ${_idle_s}s, wait-ui.ready)"
}

kpw4_dedup_stop() {
    alive "$W/dedup.pid" && kill "$(cat "$W/dedup.pid")" 2>/dev/null || true
    rm -f "$W/dedup.pid"
}

# --- 4. CPU 调频调优（启动期 performance，运行期优化 ondemand/interactive）---
kpw4_cpu_set() {
    _g=/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor
    [ -w "$_g" ] || return 0
    [ -f "$W/cpu_gov.orig" ] || cat "$_g" > "$W/cpu_gov.orig" 2>/dev/null || true
    echo "$1" > "$_g" 2>/dev/null || true
}
kpw4_cpu_restore() {
    _g=/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor
    [ -f "$W/cpu_gov.orig" ] && [ -w "$_g" ] && cat "$W/cpu_gov.orig" > "$_g" 2>/dev/null || true
    rm -f "$W/cpu_gov.orig"
}
# 单核 CFS 调度切片（对齐上游 Mini 0.4.60 cfs_tune_on；KPW4 单核 A9）：首次修改前保存原值，停止时恢复
kpw4_cfs_tune_on() {
    [ "${CFS_TUNE:-1}" = 1 ] || return 0
    [ "$(grep -c '^processor' /proc/cpuinfo 2>/dev/null || echo 1)" -le 1 ] 2>/dev/null || return 0
    _cfs_ok=0; _cfs_log=
    for _cfs_kv in "sched_latency_ns:${SCHED_LATENCY_NS:-6000000}" \
                   "sched_min_granularity_ns:${SCHED_MIN_GRANULARITY:-750000}" \
                   "sched_wakeup_granularity_ns:${SCHED_WAKEUP_GRANULARITY:-1000000}"; do
        _cfs_k=${_cfs_kv%%:*}; _cfs_v=${_cfs_kv#*:}
        _cfs_f=/proc/sys/kernel/$_cfs_k
        [ -w "$_cfs_f" ] || continue
        read -r _cfs_cur < "$_cfs_f" 2>/dev/null || continue
        [ -f "$W/cfs.$_cfs_k.orig" ] || printf '%s\n' "$_cfs_cur" > "$W/cfs.$_cfs_k.orig" 2>/dev/null || continue
        _cfs_log="$_cfs_log $_cfs_k=$_cfs_cur->$_cfs_v"
        [ "$_cfs_cur" = "$_cfs_v" ] && continue
        echo "$_cfs_v" > "$_cfs_f" 2>/dev/null && _cfs_ok=1
    done
    [ -f "$W/cfs.logged" ] || { : > "$W/cfs.logged" 2>/dev/null; t "cfs: single-core slice${_cfs_log:- (unavailable)}"; }
}
kpw4_cfs_tune_restore() {
    for _cfs_k in sched_latency_ns sched_min_granularity_ns sched_wakeup_granularity_ns; do
        [ -f "$W/cfs.$_cfs_k.orig" ] || continue
        read -r _cfs_v < "$W/cfs.$_cfs_k.orig" 2>/dev/null
        [ -n "$_cfs_v" ] && [ -w "/proc/sys/kernel/$_cfs_k" ] && echo "$_cfs_v" > "/proc/sys/kernel/$_cfs_k" 2>/dev/null
        rm -f "$W/cfs.$_cfs_k.orig"
    done
    rm -f "$W/cfs.logged"
}
kpw4_cpu_tune_on() {
    kpw4_cfs_tune_on
    _g=/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor
    [ -r "$_g" ] || return 0
    read -r _gov < "$_g" 2>/dev/null || return 0
    case "$_gov" in
        ondemand)    _kvs="up_threshold:55 sampling_down_factor:4 io_is_busy:1" ;;
        interactive) _kvs="go_hispeed_load:60 min_sample_time:80000 timer_rate:20000" ;;
        *) return 0 ;;
    esac
    _dir=
    for _c in "/sys/devices/system/cpu/cpufreq/$_gov" "/sys/devices/system/cpu/cpu0/cpufreq/$_gov"; do
        [ -d "$_c" ] && { _dir=$_c; break; }
    done
    [ -n "$_dir" ] || return 0
    _save=0; [ -f "$W/cpu_tune.orig" ] || _save=1
    for _kv in $_kvs; do
        _k=${_kv%%:*}; _v=${_kv#*:}; _f="$_dir/$_k"
        [ -w "$_f" ] || continue
        [ "$_save" = 1 ] && printf '%s %s\n' "$_f" "$(cat "$_f" 2>/dev/null | head -n 1)" >> "$W/cpu_tune.orig"
        echo "$_v" > "$_f" 2>/dev/null || true
    done
}
kpw4_cpu_tune_restore() {
    kpw4_cfs_tune_restore
    [ -f "$W/cpu_tune.orig" ] || return 0
    while read -r _f _v; do [ -w "$_f" ] && echo "$_v" > "$_f" 2>/dev/null || true; done < "$W/cpu_tune.orig"
    rm -f "$W/cpu_tune.orig"
}

# --- 5. KPW4 专属 build.prop & init.kindle.rc 精简 ---
_bp_set() { # file key val
    [ -f "$1" ] && grep -qxF "$2=$3" "$1" 2>/dev/null && return 0
    if grep -q "^$2=" "$1" 2>/dev/null; then
        sed -i "s|^$2=.*|$2=$3|" "$1"
    else
        printf '%s=%s\n' "$2" "$3" >> "$1"
    fi
}

kpw4_android_props() {
    _f="$R/system/build.prop"
    [ -f "$_f" ] || return 0

    # KPW4 身份、300 ppi 与时区（同步写 build.prop 与 /data/property，首启即生效且无需开机后再 setprop）
    _tz=${TZ_OVERRIDE:-Asia/Shanghai}
    _bp_set "$_f" ro.product.model "Kindle Paperwhite 4"
    _bp_set "$_f" ro.product.brand "Kindle"
    _bp_set "$_f" ro.product.manufacturer "Amazon"
    _bp_set "$_f" ro.sf.lcd_density "$KPW4_DPI"
    _bp_set "$_f" persist.sys.timezone "$_tz"
    if [ -d "$SYS/data/property" ] && [ "$(cat "$SYS/data/property/persist.sys.timezone" 2>/dev/null)" != "$_tz" ]; then
        printf '%s' "$_tz" > "$SYS/data/property/persist.sys.timezone" 2>/dev/null \
            && chmod 600 "$SYS/data/property/persist.sys.timezone" 2>/dev/null || true
    fi

    # 512 MB + 单核 A9 ART / JIT / 堆参数（对齐上游 VeraDroid Mini 0.4.60 单核 PW4 实测 GC 余量，避免翻页连环 GC 卡死数秒）
    _bp_set "$_f" ro.vd.mini 1
    _bp_set "$_f" ro.config.low_ram true
    _bp_set "$_f" ro.logd.size 16K
    _bp_set "$_f" debug.sf.nobootanimation 1
    _bp_set "$_f" persist.sys.strictmode.disable true
    _bp_set "$_f" dalvik.vm.heapstartsize 24m
    # 微信读书 2.1.2/2.1.4 手写批注层 FullScreenHandWritingView 会申请 6.2MB 整屏非移动位图；
    # 128m 上限在长时间阅读后易触发 OOM 闪退，提至 160m 留出堆余量（配合 KINDLE_UI=stop + 256MB zram）
    _bp_set "$_f" dalvik.vm.heapgrowthlimit 160m
    _bp_set "$_f" dalvik.vm.heapsize 192m
    _bp_set "$_f" dalvik.vm.heapminfree 6m
    _bp_set "$_f" dalvik.vm.heapmaxfree 24m
    _bp_set "$_f" dalvik.vm.heaptargetutilization 0.60
    _bp_set "$_f" dalvik.vm.dex2oat-Xmx 128m
    _bp_set "$_f" dalvik.vm.dex2oat-threads 1
    _bp_set "$_f" dalvik.vm.image-dex2oat-threads 1
    _bp_set "$_f" dalvik.vm.usejit true
    _bp_set "$_f" dalvik.vm.usejitprofiles true
    _bp_set "$_f" dalvik.vm.jitmaxsize "${JIT_MAX_SIZE:-8m}"
    _bp_set "$_f" dalvik.vm.jit.codecachesize "${JIT_MAX_SIZE:-8m}"
    _bp_set "$_f" dalvik.vm.jitthreshold "${JIT_THRESHOLD:-3000}"
    # 保留 ART 临近 OOM 时的 HSpace 压缩防线，防止 6.2MB 整屏位图直接 OOM；清理旧测试版写入的禁用项
    if grep -qxF 'dalvik.vm.extra-opts=-XX:DisableHSpaceCompactForOOM' "$_f" 2>/dev/null; then
        sed -i '/^dalvik\.vm\.extra-opts=-XX:DisableHSpaceCompactForOOM$/d' "$_f"
    fi
    _bp_set "$_f" pm.dexopt.first-boot verify-at-runtime
    _bp_set "$_f" pm.dexopt.boot verify-at-runtime
    _bp_set "$_f" pm.dexopt.install verify-at-runtime
    _bp_set "$_f" pm.dexopt.bg-dexopt verify-at-runtime
    _bp_set "$_f" pm.dexopt.ab-ota verify-at-runtime
    _bp_set "$_f" pm.dexopt.forced-boot verify-at-runtime
    _bp_set "$_f" ro.config.max_starting_bg 2
    _bp_set "$_f" ro.sys.fw.bg_apps_limit 2

    # KPW4 300ppi (1072x1448) HWUI 缓存：避免按 256MB 标准砍太小导致 2.1.2/2.1.4 翻页/弹窗反复重绘字体纹理
    _bp_set "$_f" debug.hwui.render_dirty_regions false
    _bp_set "$_f" ro.hwui.texture_cache_size 24
    _bp_set "$_f" ro.hwui.layer_cache_size 16
    _bp_set "$_f" ro.hwui.path_cache_size 4
    _bp_set "$_f" ro.hwui.shape_cache_size 2
    _bp_set "$_f" ro.hwui.gradient_cache_size 1
    _bp_set "$_f" ro.hwui.drop_shadow_cache_size 2
    _bp_set "$_f" ro.hwui.r_buffer_cache_size 2
    _bp_set "$_f" persist.sys.scrollingcache 3
    _bp_set "$_f" ro.zygote.disable_gl_preload true
    for _k in bluetooth rtt mediaproj serial samplingprof networktime otadexopt atlas; do
        _bp_set "$_f" "config.disable_$_k" true
    done

    # 隐藏 su 防止加固检测
    [ -f "$R/system/xbin/su" ] && mv -f "$R/system/xbin/su" "$R/system/xbin/vdsu" 2>/dev/null || true

    # 彻底物理移除上游 VeraHome，并将自研 ZDroidHome.apk 同步为系统内置桌面（免开机 pm install、支持热更新）
    if [ -d "$R/system/priv-app/VeraHome" ] || [ -d "$SYS/data/data/com.veradroid.home" ]; then
        rm -rf "$R/system/priv-app/VeraHome" "$SYS/data/data/com.veradroid.home" \
               "$SYS/data/dalvik-cache/arm/system@priv-app@VeraHome@"* \
               "$SYS/data/.zd-home-sig" "$SYS/data/.zd-home-mode" "$SYS/data/.zd-sb-state" 2>/dev/null || true
        t "home: purged VeraHome from rootfs and /data"
    fi
    if [ -f "$ZD/runtime/ZDroidHome.apk" ]; then
        _zh_dir="$R/system/priv-app/ZDroidHome"
        _zh_apk="$_zh_dir/ZDroidHome.apk"
        if [ ! -f "$_zh_apk" ] || ! cmp -s "$ZD/runtime/ZDroidHome.apk" "$_zh_apk"; then
            mkdir -p "$_zh_dir" 2>/dev/null || true
            rm -rf "$_zh_dir/oat" "$SYS/data/app/com.zdroid.home-"* \
                   "$SYS/data/dalvik-cache/arm/system@priv-app@ZDroidHome@"* 2>/dev/null || true
            cp -f "$ZD/runtime/ZDroidHome.apk" "$_zh_apk" 2>/dev/null \
                && chmod 755 "$_zh_dir" 2>/dev/null && chmod 644 "$_zh_apk" 2>/dev/null \
                && t "home: synced ZDroidHome.apk -> /system/priv-app/ZDroidHome" || true
        fi
    fi

    # init.kindle.rc 禁用无用媒体服务与开机动画（若镜像已自带 init.kindle.slim.rc 则不重复追加）
    _rc="$R/init.kindle.rc"
    if [ -f "$_rc" ] && [ ! -f "$R/init.kindle.slim.rc" ] && ! grep -q '# >>> zdroid-slim' "$_rc" 2>/dev/null; then
        cat >> "$_rc" <<'RC'

# >>> zdroid-slim
service mediacodec /system/bin/mediacodec
    class main
    user mediacodec
    group camera drmrpc mediadrm
    disabled

service mediadrm /system/bin/mediadrmserver
    class main
    user media
    group mediadrm drmrpc
    disabled

service mediaextractor /system/bin/mediaextractor
    class main
    user mediaex
    group drmrpc mediadrm
    disabled

service bootanim /system/bin/true
    class core
    user graphics
    group graphics
    disabled
    oneshot
# <<< zdroid-slim
RC
        chmod 644 "$_rc" 2>/dev/null || true
    fi
}

# --- 6. 用户态 lmkd 阈值下发（4.1.15 无内核 LMK，用 vdlmk 覆盖大屏手机默认表）---
kpw4_lmkd_tune() {
    [ -x "$ZD/bin/vdlmk" ] || return 0
    # 只用 _lmk_pid。本函数由看门狗同壳调用，不能写 _wd_pid 或 _p。
    _lmk_pid=$(cat "$W/pid" 2>/dev/null)
    [ -n "$_lmk_pid" ] && kill -0 "$_lmk_pid" 2>/dev/null || return 0
    _sock="/proc/$_lmk_pid/root/dev/socket/lmkd"
    _i=0
    while [ ! -S "$_sock" ] && [ "$_i" -lt 20 ]; do sleep 1; _i=$((_i + 1)); done
    [ -S "$_sock" ] || return 0
    "$ZD/bin/vdlmk" "$_sock" 2048:0 3072:100 4096:200 8192:300 14336:900 16384:906 >/dev/null 2>&1 \
        && [ "${1:-}" != quiet ] && t "lmk: lmkd tuned (8/12/16/32/56/64MB)" || true
}
