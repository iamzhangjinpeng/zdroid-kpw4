# SPDX-License-Identifier: GPL-3.0-or-later
# ZDroid KPW4 — 微信读书 (1.9.7 / 2.1.2) 专属优化、瘦身、保活与自动安装

WEREAD_TMPFS_SPECS="files/xlog:8m files/tlog:2m files/bugly:2m files/beacon:2m files/mars:2m code_cache:2m"

# 屏蔽微信读书 RDelivery / RConfig 热更新域名（不影响书架/正文/登录同步）
weread_hosts_prepare() {
    _hs="$R/system/etc/hosts"
    [ -f "$_hs" ] || return 0
    cp "$_hs" "$W/hosts" 2>/dev/null || return 0
    for _d in rdelivery.qq.com p.rdelivery.qq.com t.rdelivery.qq.com content.rconfig.qq.com t.rconfig.qq.com; do
        grep -q "[[:space:]]$_d\$" "$W/hosts" 2>/dev/null || echo "0.0.0.0 $_d" >> "$W/hosts"
    done
    chmod 644 "$W/hosts" 2>/dev/null || true
}

# 容器内把高频日志目录挂到 tmpfs，消除翻页时的 eMMC 写阻塞
weread_mount_tmpfs_in_ns() { # target_data_dir
    _root=$1
    [ -d "$_root" ] && [ ! -L "$_root" ] || return 0
    _ug=$(stat -c '%u:%g' "$_root" 2>/dev/null)
    _u=${_ug%%:*}; _g=${_ug#*:}
    case "$_u:$_g" in [0-9]*:[0-9]*) ;; *) return 0 ;; esac
    mkdir -p "$_root/files/xlog" 2>/dev/null || true
    chown "$_u:$_g" "$_root/files" "$_root/files/xlog" 2>/dev/null || true
    chmod 0700 "$_root/files" "$_root/files/xlog" 2>/dev/null || true
    for _spec in $WEREAD_TMPFS_SPECS; do
        _rel=${_spec%%:*}; _sz=${_spec#*:}
        _d="$_root/$_rel"
        [ -d "$_d" ] && [ ! -L "$_d" ] || continue
        grep -q " $_d tmpfs " /proc/mounts 2>/dev/null && continue
        mount -t tmpfs -o "size=$_sz,mode=0700,uid=$_u,gid=$_g" tmpfs "$_d" 2>/dev/null || true
    done
}

# 尝试在容器 mount namespace 内卸载微信读书 tmpfs（卸载/降级前调用，避免残留旧 UID 挂载点）
weread_umount_ns_tmpfs() {
    _cp=$(cat "$W/pid" 2>/dev/null)
    [ -n "$_cp" ] && kill -0 "$_cp" 2>/dev/null || return 0
    command -v nsenter >/dev/null 2>&1 || return 0
    _pkg=${WEREAD_PKG:-com.tencent.weread.eink}
    for _spec in $WEREAD_TMPFS_SPECS; do
        _rel=${_spec%%:*}
        nsenter -t "$_cp" -m -r -w -- /system/bin/umount -l "/data/data/$_pkg/$_rel" 2>/dev/null || true
    done
}

# 保护微信读书主进程（oom_score_adj=-500 + nice=-5；绝不锁 memory.swappiness=0，
# 否则 512MB 下冷匿名页无法压进 zram0，会挤掉 82MB base.odex 页缓存引发主缺页颠簸死锁）
weread_protect() {
    _pkg=${WEREAD_PKG:-com.tencent.weread.eink}
    _pids=$(pidof "$_pkg" 2>/dev/null)
    [ -n "$_pids" ] || return 0
    # 兼容未重启设备从旧版热更新：解除旧 vdkeep cgroup 的 swappiness=0 锁定、迁回根 cgroup 并清理空目录
    _cg=/sys/fs/cgroup/memory/vdkeep
    if [ -d "$_cg" ]; then
        echo "${VM_SWAPPINESS:-100}" > "$_cg/memory.swappiness" 2>/dev/null || true
        if [ -w /sys/fs/cgroup/memory/cgroup.procs ]; then
            for _pid in $_pids; do
                echo "$_pid" > /sys/fs/cgroup/memory/cgroup.procs 2>/dev/null || true
            done
        fi
        rmdir "$_cg" 2>/dev/null || true
    fi
    for _pid in $_pids; do
        [ -w "/proc/$_pid/oom_score_adj" ] && echo -500 > "/proc/$_pid/oom_score_adj" 2>/dev/null || true
        renice -n -5 -p "$_pid" >/dev/null 2>&1 || renice -5 "$_pid" >/dev/null 2>&1 || true
    done
}

# 禁用微信读书 1.9.7 / 2.1.2 无用推送、热更、内存监控与 512MB 易 ANR 的 :seg 分词子进程
# 通过 stdin 传类名给容器内 service call package 86（避免嵌套引号展开失效），并核验成功条数
weread_slim_components() {
    _pkg=${WEREAD_PKG:-com.tencent.weread.eink}
    grep -q "^$_pkg " "$SYS/data/system/packages.list" 2>/dev/null || return 0
    _vc=$(sed -n "s#.*<package name=\"$_pkg\" .* version=\"\([0-9]*\)\".*#\1#p" "$SYS/data/system/packages.xml" 2>/dev/null | head -n 1)
    [ -n "$_vc" ] && [ "$(cat "$SYS/data/.zd-slim-vc2" 2>/dev/null)" = "${_vc}+r2" ] && return 0

    _pref=$(zd_in) || return 0
    _ok=$(
        zd_art_stack
        printf '%s\n' \
            com.tencent.weread.reader.segment.aidl.SegmentService \
            com.tencent.rmonitor.natmem.NatMemReceiver \
            com.tencent.android.tpush.service.XGVipPushService \
            com.tencent.android.tpush.XGPushReceiver \
            com.tencent.android.tpush.rpc.XGRemoteService \
            com.tencent.tinker.lib.service.TinkerPatchService \
            com.tencent.tinker.lib.service.TinkerPatchForeService \
            com.tencent.tinker.lib.service.DefaultTinkerResultService \
            com.tencent.rfix.lib.engine.TinkerResultService \
            com.xiaomi.push.service.XMPushService \
            com.xiaomi.push.service.XMJobService \
            com.xiaomi.push.service.receivers.PingReceiver \
            com.huawei.hms.support.api.push.service.HmsMsgService \
            com.heytap.msp.push.service.DataMessageCallbackService \
            com.heytap.msp.push.service.CompatibleDataMessageCallbackService \
            com.vivo.push.sdk.service.CommandClientService \
            com.meizu.cloud.pushsdk.NotificationService \
            com.tencent.bugly.beta.upgrade.UpgradeStateListener \
        | zd_timeout 60 $_pref /system/bin/sh -c '
            export PATH=/system/bin:/system/xbin ANDROID_DATA=/data ANDROID_ROOT=/system
            p=$1; ok=0; seg=0
            while read -r c; do
                [ -n "$c" ] || continue
                r=$(service call package 86 i32 1 s16 "$p" s16 "$c" i32 2 i32 1 i32 0 2>&1)
                case "$r" in
                    *"00000000"*)
                        ok=$((ok + 1))
                        case "$c" in *SegmentService) seg=1 ;; esac ;;
                esac
            done
            echo "$ok:$seg"
        ' _ "$_pkg" 2>/dev/null | tail -n 1
    )
    _cnt=${_ok%%:*}; _seg=${_ok#*:}
    if [ "${_cnt:-0}" -gt 0 ] 2>/dev/null; then
        [ -n "$_vc" ] && echo "${_vc}+r2" > "$SYS/data/.zd-slim-vc2" 2>/dev/null || true
    fi
    t "weread: slim disabled ${_cnt:-0} component(s), SegmentService=${_seg:-0} (vc=${_vc:-?})"
}

# 清理安全缓存目录（绝不碰 databases / shared_prefs / 已下载书籍）
weread_clean_cache() {
    _base="$SYS/data/data/${WEREAD_PKG:-com.tencent.weread.eink}"
    _cache="$_base/cache"
    [ -d "$_cache" ] && [ ! -L "$_cache" ] || { echo 0; return 0; }
    _before=$(du -sk "$_cache" 2>/dev/null | awk '{print $1}')
    for _d in "$_cache"/image_cache "$_cache"/http_cache "$_cache"/okhttp* "$_cache"/fresco* "$_cache"/glide*; do
        [ -d "$_d" ] && [ ! -L "$_d" ] && rm -rf "$_d"/* 2>/dev/null || true
    done
    _after=$(du -sk "$_cache" 2>/dev/null | awk '{print $1}')
    _diff=$(( (${_before:-0} - ${_after:-0}) / 1024 ))
    [ "$_diff" -lt 0 ] && _diff=0
    echo "$_diff"
}

# 微信读书进程 PSS（所有匹配主/子进程之和，单位 MB）。只读 /proc，不走 dumpsys，避免回桌面时锁 AMS。
weread_pss_mb() {
    _wp_pkg=${1:-${WEREAD_PKG:-com.tencent.weread.eink}}
    _wp_pids=$(pidof "$_wp_pkg" 2>/dev/null)
    [ -n "$_wp_pids" ] || { echo 0; return 0; }
    _wp_kb=0
    for _wp_pid in $_wp_pids; do
        if [ -r "/proc/$_wp_pid/smaps_rollup" ]; then
            _wp_v=$(awk '/^Pss:/{print $2; exit}' "/proc/$_wp_pid/smaps_rollup" 2>/dev/null)
        else
            _wp_v=$(awk '/^Pss:/{s+=$2} END{print s+0}' "/proc/$_wp_pid/smaps" 2>/dev/null)
        fi
        case "$_wp_v" in ''|*[!0-9]*) _wp_v=0 ;; esac
        _wp_kb=$((_wp_kb + _wp_v))
    done
    echo $((_wp_kb / 1024))
}

# 回桌面内存提示：只检查和写结果文件，绝不自动杀进程；由用户在桌面决定是否重启微信读书。
weread_mem_hint() { # token
    _mh_tok=${1:-0}
    case "$_mh_tok" in ''|*[!0-9A-Za-z_-]*) _mh_tok=0 ;; esac
    # 先验 token：已被更新请求取代的直接退出，不白读一遍 smaps（单核上 PSS 汇总不便宜）
    _mh_latest=$(cat "$X/ctl/mem_hint.req" 2>/dev/null | tr -d '\r\n')
    [ "$_mh_latest" = "$_mh_tok" ] || return 0
    _mh_suggest=0
    _mh_pkg=${WEREAD_PKG:-com.tencent.weread.eink}
    _mh_pss=0
    _mh_mem=$(awk '/^MemAvailable:/{a=$2} /^MemFree:/{f=$2} /^Cached:/{c=$2} END{print int((a ? a : f + c) / 1024)}' /proc/meminfo 2>/dev/null)
    case "$_mh_mem" in ''|*[!0-9]*) _mh_mem=0 ;; esac

    _mh_thr_pss=${WEREAD_HINT_PSS_MB:-180}
    _mh_thr_mem=${WEREAD_HINT_MEM_MB:-80}
    _mh_cool=${WEREAD_HINT_COOLDOWN_S:-1800}
    case "$_mh_thr_pss" in ''|*[!0-9]*) _mh_thr_pss=180 ;; esac
    case "$_mh_thr_mem" in ''|*[!0-9]*) _mh_thr_mem=80 ;; esac
    case "$_mh_cool" in ''|*[!0-9]*) _mh_cool=1800 ;; esac

    _mh_why=
    if [ "${WEREAD_HINT:-1}" = 1 ] && pidof "$_mh_pkg" >/dev/null 2>&1; then
        _mh_pss=$(weread_pss_mb "$_mh_pkg")
        case "$_mh_pss" in ''|*[!0-9]*) _mh_pss=0 ;; esac
        if [ "$_mh_thr_pss" -gt 0 ] && [ "$_mh_pss" -ge "$_mh_thr_pss" ]; then
            _mh_suggest=1
            _mh_why="pss=${_mh_pss}MB>=${_mh_thr_pss}MB"
        elif [ "$_mh_thr_mem" -gt 0 ] && [ "$_mh_mem" -gt 0 ] && [ "$_mh_mem" -lt "$_mh_thr_mem" ]; then
            _mh_suggest=1
            _mh_why="memavail=${_mh_mem}MB<${_mh_thr_mem}MB"
        fi
    fi

    _mh_tmp="$X/ctl/mem_hint.tmp.$(exec sh -c 'echo $PPID')"
    {
        echo "seq=$_mh_tok"
        echo "suggest=$_mh_suggest"
        echo "pss=$_mh_pss"
        echo "memavail=$_mh_mem"
        echo "pss_thr=$_mh_thr_pss"
        echo "mem_thr=$_mh_thr_mem"
        echo "cooldown_s=$_mh_cool"
    } > "$_mh_tmp" || { rm -f "$_mh_tmp"; return 0; }
    chmod 644 "$_mh_tmp" 2>/dev/null || true
    # 计算期间可能又来了新请求：落盘前再验一次 token，旧结果不覆盖新请求。
    # check 与 mv 之间仍有极小竞态窗口（非原子 CAS），Java 侧 60s 节流下并发命中概率极低。
    _mh_latest=$(cat "$X/ctl/mem_hint.req" 2>/dev/null | tr -d '\r\n')
    if [ "$_mh_latest" != "$_mh_tok" ]; then
        rm -f "$_mh_tmp" 2>/dev/null || true
        return 0
    fi
    mv -f "$_mh_tmp" "$X/ctl/mem_hint" 2>/dev/null || rm -f "$_mh_tmp"
    if [ "$_mh_suggest" = 1 ]; then
        t "home-hint: suggest restart $_mh_pkg ($_mh_why)"
    fi
}

# 用户点击桌面「重启微信读书」后执行：只 force-stop 微信读书，由用户决定何时再打开。
weread_close_bg() { # token
    _wc_tok=${1:-0}
    case "$_wc_tok" in ''|*[!0-9A-Za-z_-]*) _wc_tok=0 ;; esac
    _wc_pkg=${WEREAD_PKG:-com.tencent.weread.eink}
    _wc_res=OK
    _wc_fg=$(cat "$X/fg" 2>/dev/null | tr -d '\r\n')
    if [ "$_wc_fg" != "com.zdroid.home" ]; then
        _wc_res=ERR
        t "home-hint: skipped close $_wc_pkg (foreground=$_wc_fg)"
    else
        _wc_pids=$(pidof "$_wc_pkg" 2>/dev/null)
        if [ -n "$_wc_pids" ]; then
            adb_sh_t 15 "am force-stop $_wc_pkg" >/dev/null 2>&1 || true
            _wc_i=0
            while [ -n "$(pidof "$_wc_pkg" 2>/dev/null)" ] && [ "$_wc_i" -lt 15 ]; do
                usleep 100000 2>/dev/null || sleep 1
                _wc_i=$((_wc_i + 1))
            done
            if [ -n "$(pidof "$_wc_pkg" 2>/dev/null)" ]; then
                _wc_res=ERR
            else
                t "home-hint: user closed $_wc_pkg via home banner"
            fi
        fi
    fi
    _wc_tmp="$X/ctl/weread_close.result.tmp.$(exec sh -c 'echo $PPID')"
    printf '%s|%s\n' "$_wc_res" "$_wc_tok" > "$_wc_tmp" && chmod 644 "$_wc_tmp" \
        && mv -f "$_wc_tmp" "$X/ctl/weread_close.result" || rm -f "$_wc_tmp"
}

# 从待安装 APK 精确解析包名（纯 Java AXML 解析，不依赖 aapt）
apk_read_pkg() { # container_apk_path
    _ap=$(adb_sh_t 15 "CLASSPATH=/system/priv-app/ZDroidHome/ZDroidHome.apk app_process /system/bin com.zdroid.home.ApkPkgReader '$1'" 2>/dev/null | tr -d '\r' | tail -n 1)
    case "$_ap" in
        ''|.*|*.|*..*|*[!A-Za-z0-9_.]*) echo "" ;;
        *.*) echo "$_ap" ;;
        *)   echo "" ;;
    esac
}

# 判断包名是否为已安装的用户第三方应用（绝不触碰系统/核心包）
apk_is_user_pkg() { # pkg
    case "$1" in
        ''|com.zdroid.home|com.veradroid.ime|android|com.android.*|.*|*.|*..*|*[!A-Za-z0-9_.]*) return 1 ;;
        *.*) ;;
        *)   return 1 ;;
    esac
    adb_sh_t 15 'pm list packages -3' 2>/dev/null | tr -d '\r' | grep -Fqx "package:$1"
}

# 扫描 /mnt/us/zdroid-apks/*.apk 自动安装或升降级覆盖（支持任意用户 App 精准降级，不误删微信读书）
weread_install_pending_apks() {
    _pkg=${WEREAD_PKG:-com.tencent.weread.eink}
    for _dir in "$SYS/preinstall" /mnt/us/zdroid-apks /mnt/base-us/zdroid-apks; do
        [ -d "$_dir" ] && [ ! -L "$_dir" ] || continue
        for _apk in "$_dir"/*.apk; do
            [ -f "$_apk" ] || continue
            _bn=$(basename "$_apk")
            t "weread: installing $_bn"
            zd_splash "正在安装 $_bn …" 34
            adb_sh_t 15 'setprop pm.dexopt.install verify-at-runtime' >/dev/null 2>&1 || true
            cp -f "$_apk" "$SYS/data/local/tmp/zdinst.apk" || continue
            _apk_pkg=$(apk_read_pkg /data/local/tmp/zdinst.apk)
            _inst_me=$(exec sh -c 'echo $PPID')
            echo "$_inst_me" > "$W/installing"
            _res=$(adb_sh_t 300 'pm install -r -d -g /data/local/tmp/zdinst.apk' 2>&1 || true)
            case "$_res" in
                *INSTALL_FAILED_VERSION_DOWNGRADE*|*INSTALL_FAILED_UPDATE_INCOMPATIBLE*)
                    if [ -z "$_apk_pkg" ]; then
                        _apk_pkg=$(printf '%s\n' "$_res" | sed -n 's/.*Package \([A-Za-z0-9_.]*\) .*/\1/p' | head -n 1)
                    fi
                    if [ -n "$_apk_pkg" ] && apk_is_user_pkg "$_apk_pkg"; then
                        t "weread: version downgrade/signature change, replacing $_apk_pkg"
                        [ "$_apk_pkg" = "$_pkg" ] && weread_umount_ns_tmpfs
                        adb_sh_t 60 "pm uninstall $_apk_pkg" >/dev/null 2>&1 || true
                        _res=$(adb_sh_t 300 'pm install -r -g /data/local/tmp/zdinst.apk' 2>&1 || true)
                    else
                        t "weread: downgrade/signature mismatch for $_bn, target pkg '${_apk_pkg:-unknown}' not safe to auto-uninstall"
                    fi ;;
            esac
            rm -f "$W/installing" "$SYS/data/local/tmp/zdinst.apk"
            case "$_res" in
                *Success*)
                    t "weread: installed $_bn (${_apk_pkg:-unknown}) OK"
                    rm -f "$SYS/preinstall/$_bn" "/mnt/us/zdroid-apks/$_bn" "/mnt/base-us/zdroid-apks/$_bn" 2>/dev/null || true
                    if [ -z "$_apk_pkg" ] || [ "$_apk_pkg" = "$_pkg" ]; then
                        rm -f "$SYS/data/.zd-slim-vc" "$SYS/data/.zd-slim-vc2" "$SYS/data/.zd-aot.ts" "$SYS/data/.zd-aot.pb" "$SYS/data/.zd-aot.warmup" "$SYS/data/.zd-aot-v2" 2>/dev/null || true
                    fi ;;
                *)
                    t "weread: install $_bn FAILED: $(printf '%s' "$_res" | tr '\r\n' ' ' | cut -c1-160)"
                    mv -f "$_apk" "$_apk.failed" 2>/dev/null || true ;;
            esac
        done
    done
}

# 避开每分钟 :32-:59 秒段，为微信读书 2.1.2 冷启动留足 38+ 秒窗口，彻底避开整点 TIME_TICK 10s ANR
weread_wait_tick_window() {
    _pkg=${WEREAD_PKG:-com.tencent.weread.eink}
    pidof "$_pkg" >/dev/null 2>&1 && return 0
    _sec=$(date +%S 2>/dev/null || echo 0)
    _sec=${_sec#0}
    if [ "${_sec:-0}" -ge 32 ] 2>/dev/null; then
        _wait=$((62 - _sec))
        t "weread: waiting ${_wait}s past :00 TIME_TICK before cold launch"
        sleep "$_wait"
    fi
}

# 可靠拉起微信读书主界面（先解析并缓存 LauncherActivity，避免查表耗 5s 挤掉冷启动安全窗口）
weread_launch() {
    _pkg=${WEREAD_PKG:-com.tencent.weread.eink}
    _act=$(cat "$W/weread.act" 2>/dev/null || true)
    if [ -z "$_act" ]; then
        if [ "$_pkg" = com.tencent.weread.eink ]; then
            _act="com.tencent.weread.eink/com.tencent.weread.LauncherActivity"
        else
            _act=$(adb_sh_t 15 "cmd package resolve-activity --brief $_pkg 2>/dev/null | tail -n 1" 2>/dev/null | tr -d '\r\n')
        fi
        case "$_act" in */*) echo "$_act" > "$W/weread.act" 2>/dev/null || true ;; esac
    fi
    weread_wait_tick_window
    case "$_act" in
        */*)
            _lout=$(adb_sh_t 30 "am start -f 0x10200000 -n $_act" 2>&1 | tr '\r\n' ' ' | cut -c1-120)
            t "weread: am start $_act -> $_lout" ;;
        *)
            _lout=$(adb_sh_t 30 "monkey -p $_pkg -c android.intent.category.LAUNCHER 1" 2>&1 | tr '\r\n' ' ' | cut -c1-120)
            t "weread: monkey $_pkg -> $_lout" ;;
    esac
    if [ -d "$X" ]; then
        [ -f "$X/fg" ] || kfb_home_chown
        printf '%s\n' "$_pkg" > "$X/fg" 2>/dev/null || true
    fi
}

# Android boot_completed 后的首次初始化 + 拉起微信读书
weread_after_boot() {
    _pkg=${WEREAD_PKG:-com.tencent.weread.eink}
    _t0=$(cut -d. -f1 /proc/uptime 2>/dev/null || echo 0)
    _p0=$(cat "$W/pid" 2>/dev/null)

    # 等待 Android 启动完成（最多 10 分钟）
    while :; do
        _boot_pid=$(cat "$W/pid" 2>/dev/null)
        [ -n "$_boot_pid" ] && [ "$_boot_pid" = "$_p0" ] && kill -0 "$_boot_pid" 2>/dev/null || return 0
        [ "$(adb_sh_t 10 'getprop sys.boot_completed' 2>/dev/null | tr -d '\r\n')" = 1 ] && break
        _now=$(cut -d. -f1 /proc/uptime 2>/dev/null || echo 0)
        [ $((_now - _t0)) -ge 600 ] && { t "after_boot: timeout waiting for boot_completed"; kpw4_cpu_restore; return 0; }
        sleep 2
    done

    t "after_boot: sys.boot_completed=1"
    cut -d. -f1 /proc/uptime > "$W/booted"
    rm -f "$ZD/state/loop-kmod.pending" 2>/dev/null || true

    # 一次性系统设置（跳过开机向导、保留 ANR「等待/关闭」弹窗防误杀、动画归零、禁用无用包、启用 VeraIME）
    if [ ! -f "$SYS/data/.zd-init-done" ]; then
        adb_sh_t 60 '
            settings put global device_provisioned 1
            settings put secure user_setup_complete 1
            settings put secure install_non_market_apps 1
            settings put global hide_error_dialogs 0
            settings put global show_first_crash_dialog 0
            settings put global show_restart_in_crash_dialog 0
            settings put global window_animation_scale 0
            settings put global transition_animation_scale 0
            settings put global animator_duration_scale 0
            settings put secure backup_enabled 0
            settings put global wifi_scan_always_enabled 0
            for p in android.ext.services com.android.providers.media com.android.printspooler com.android.managedprovisioning com.android.bookmarkprovider com.android.providers.calendar com.android.calendar com.android.sharedstoragebackup com.android.camera2 com.android.gallery3d; do
                pm disable-user --user 0 "$p" >/dev/null 2>&1 || true
            done
        ' >/dev/null 2>&1 || true
        if grep -q '^com.veradroid.ime ' "$SYS/data/system/packages.list" 2>/dev/null; then
            adb_sh_t 20 "settings put secure enabled_input_methods 'com.veradroid.ime/.VeraImeService'; settings put secure default_input_method 'com.veradroid.ime/.VeraImeService'" >/dev/null 2>&1 || true
        fi
        : > "$SYS/data/.zd-init-done"
    fi

    # WebView 无 GPU 命令行配置
    mkdir -p "$SYS/data/local/tmp"
    if [ -f "$R/system/lib/libGLESv2_vdnull.so" ]; then
        echo "webview --skip-gpu-data-loading --disable-accelerated-video-decode --disable-webrtc-hw-encoding --disable-webrtc-hw-decoding --disable-accelerated-2d-canvas --disable-webgl --disable-gpu-rasterization" > "$SYS/data/local/tmp/webview-command-line"
    else
        echo "webview --skip-gpu-data-loading --disable-gpu" > "$SYS/data/local/tmp/webview-command-line"
    fi
    chmod 644 "$SYS/data/local/tmp/webview-command-line"

    # 每次开机不持久的系统调优（纯原生 C 命令，不启 settings/am JVM，省 8–10 秒开机时间）
    kpw4_lmkd_tune
    adb_sh_t 15 "service call activity 51 i32 ${PROC_LIMIT:-2}; service call trust 5; setprop pm.dexopt.install verify-at-runtime; setprop pm.dexopt.bg-dexopt verify-at-runtime" >/dev/null 2>&1 || true

    # 检查并安装预置/拖入的微信读书 APK，并确保 $X/home 归属 ZDroidHome
    weread_install_pending_apks
    kfb_home_chown
    # 全新首次开机时 $X/home 刚完成赋权，确保 PanelTriggerService 立即挂载 FileObserver
    if [ ! -f "$SYS/data/.zd-home-armed" ] || ! pidof com.zdroid.home >/dev/null 2>&1; then
        adb_sh_t 10 'am startservice -n com.zdroid.home/.PanelTriggerService' >/dev/null 2>&1 || true
        : > "$SYS/data/.zd-home-armed" 2>/dev/null || true
    fi

    # 微信读书瘦身、首次离线预校验（消除 2.1.2 verify-at-runtime 首启 TIME_TICK ANR）与拉起
    if grep -q "^$_pkg " "$SYS/data/system/packages.list" 2>/dev/null; then
        weread_slim_components
        # 若 base.odex 仍未优化（verify-at-runtime / unknown / none，含上次被后台 dex2oat 写坏的情况），
        # 在拉起微信读书前先离线完成一次 interpret-only 预校验（仅一次，约 1–2 分钟），
        # 避免 ART 把 25 个 DEX 全解压到内存导致 89% 内核换页 + TIME_TICK ANR！
        # 一次调用读取 OAT 状态与 profile 大小
        _aot_st=$(ZD="$ZD" sh "$ZD/runtime/zdroid-aot.sh" status 2>/dev/null || true)
        _cur_oat=$(printf '%s\n' "$_aot_st" | awk '/compiler-filter:/{print $2}')
        _cur_pb=$(printf '%s\n' "$_aot_st" | awk '/profile bytes:/{print $3}'); _cur_pb=${_cur_pb:-0}
        t "weread: current odex filter=${_cur_oat:-none} profile=${_cur_pb}B"
        case "${_cur_oat:-none}" in
            speed|everything) ;;
            speed-profile)
                # 已是 speed-profile：先用 primary.prof 字节数 vs .zd-aot.pb 做 0 秒快筛（无变化绝不启动 profman）；
                # 1) 磨合期（前 AOT_WARMUP_RUNS=5 次有新热点变化的开机）：每次走 --check-prof true 由 profman 精确去重
                # 2) 磨合期满后：开机距上次检查满 AOT_BOOT_INTERVAL_D=7 天且档案有变化才例行体检
                if [ -f "$ZD/.reset-aot-warmup" ]; then
                    rm -f "$SYS/data/.zd-aot.warmup" "$ZD/.reset-aot-warmup" 2>/dev/null || true
                    t "weread: reset AOT warmup counter to 0"
                fi
                _warmup_max=${AOT_WARMUP_RUNS:-5}
                _warmup_n=$(cat "$SYS/data/.zd-aot.warmup" 2>/dev/null || echo 0)
                case "$_warmup_n" in ''|*[!0-9]*) _warmup_n=0 ;; esac
                _last_pb=$(cat "$SYS/data/.zd-aot.pb" 2>/dev/null || echo 0)
                case "$_last_pb" in ''|*[!0-9]*) _last_pb=0 ;; esac
                _int_d=${AOT_BOOT_INTERVAL_D:-7}
                _now_ts=$(date +%s 2>/dev/null || echo 0); _now_ts=${_now_ts:-0}
                _last_ts=$(cat "$SYS/data/.zd-aot.ts" 2>/dev/null || echo 0); _last_ts=${_last_ts:-0}
                # 旧版 bug 会把 .zd-aot.pb 写成 0；已是 speed-profile 时只种子化，绝不因此误触发 warmup
                if [ "$_last_pb" -eq 0 ] 2>/dev/null && [ "$_cur_pb" -ge 4096 ] 2>/dev/null; then
                    echo "$_cur_pb" > "$SYS/data/.zd-aot.pb" 2>/dev/null || true
                    [ "$_last_ts" -gt 0 ] 2>/dev/null || date +%s > "$SYS/data/.zd-aot.ts" 2>/dev/null || true
                    t "weread: seeded .zd-aot.pb=${_cur_pb}B (skip false warmup from empty baseline)"
                    _last_pb=$_cur_pb
                fi
                if [ "$_cur_pb" -ge 4096 ] 2>/dev/null && [ "$_cur_pb" -ne "$_last_pb" ] 2>/dev/null; then
                    if [ "$_warmup_max" -gt 0 ] 2>/dev/null && [ "$_warmup_n" -lt "$_warmup_max" ] 2>/dev/null; then
                        _wn=$((_warmup_n + 1))
                        t "weread: warmup AOT check ${_wn}/${_warmup_max} (prof=${_last_pb}B -> ${_cur_pb}B), running --check-prof true"
                        zd_splash "正在磨合检查阅读热点（${_wn}/${_warmup_max}，无新增将快速跳过）…" 32
                        if ZD="$ZD" sh "$ZD/runtime/zdroid-aot.sh" smart; then
                            echo "$_wn" > "$SYS/data/.zd-aot.warmup" 2>/dev/null || true
                        fi
                    elif [ "$_int_d" -gt 0 ] 2>/dev/null \
                         && [ "$_now_ts" -ge 1700000000 ] 2>/dev/null \
                         && [ $((_now_ts - _last_ts)) -ge $((_int_d * 86400)) ] 2>/dev/null; then
                        t "weread: ${_int_d}d AOT check due (age=$(( (_now_ts - _last_ts) / 86400 ))d, prof=${_last_pb}B -> ${_cur_pb}B), running --check-prof true"
                        zd_splash "正在例行检查阅读热点（无新增将快速跳过）…" 32
                        ZD="$ZD" sh "$ZD/runtime/zdroid-aot.sh" smart || true
                    fi
                fi ;;
            interpret-only)
                # 若已经积累 >= 4KB 热点档案，趁微信读书尚未启动（内存最充裕）一步离线升级到 speed-profile（自带硬链接原子回滚）
                if [ "${_cur_pb:-0}" -ge 4096 ] 2>/dev/null; then
                    t "weread: upgrading interpret-only -> speed-profile offline (profile=${_cur_pb}B)"
                    zd_splash "正在将已记录的阅读热点编译为机器码…

仅执行一次（约 1 分钟），请稍候" 32
                    _vt0=$(cut -d. -f1 /proc/uptime 2>/dev/null || echo 0)
                    if ZD="$ZD" sh "$ZD/runtime/zdroid-aot.sh" compile; then
                        _vt1=$(cut -d. -f1 /proc/uptime 2>/dev/null || echo 0)
                        t "weread: offline speed-profile OK in $((_vt1 - _vt0))s"
                    else
                        t "weread: offline speed-profile incomplete, kept safe interpret-only"
                    fi
                fi ;;
            *)
                t "weread: pre-verifying $_pkg to interpret-only (was ${_cur_oat:-none})"
                zd_splash "首次启动正在预优化微信读书…

仅执行一次（约 1–2 分钟），请稍候" 32
                : > "$X/aot.allow" 2>/dev/null || true
                chmod 644 "$X/aot.allow" 2>/dev/null || true
                _vt0=$(cut -d. -f1 /proc/uptime 2>/dev/null || echo 0)
                if adb_sh_t 360 "cmd package compile -m interpret-only -f $_pkg" >/dev/null 2>&1; then
                    _vt1=$(cut -d. -f1 /proc/uptime 2>/dev/null || echo 0)
                    _after_oat=$(ZD="$ZD" sh "$ZD/runtime/zdroid-aot.sh" status 2>/dev/null | awk '/compiler-filter:/{print $2}')
                    t "weread: interpret-only pre-verify OK in $((_vt1 - _vt0))s (now=${_after_oat:-?})"
                else
                    t "weread: interpret-only pre-verify skipped/timed out, continuing"
                fi
                rm -f "$X/aot.allow" ;;
        esac

        # 容器运行态补挂 tmpfs（仅当 nsenter 可用时进入容器 mnt_ns 挂载；若已有降级残留挂载则同步新 UID 属主）
        _wx_dir="/data/data/$_pkg"
        if [ -d "$SYS$_wx_dir" ]; then
            _ug=$(stat -c '%u:%g' "$SYS$_wx_dir" 2>/dev/null)
            _u=${_ug%%:*}; _g=${_ug#*:}
            case "$_u:$_g" in [0-9]*:[0-9]*)
                for _spec in $WEREAD_TMPFS_SPECS; do
                    _rel=${_spec%%:*}
                    _mp="/proc/$_p0/root$_wx_dir/$_rel"
                    [ -d "$_mp" ] && chown "$_u:$_g" "$_mp" 2>/dev/null || true
                done
                if ! grep -q " $_wx_dir/files/xlog tmpfs " "/proc/$_p0/mounts" 2>/dev/null; then
                    mkdir -p "$SYS$_wx_dir/files/xlog" 2>/dev/null || true
                    chown "$_u:$_g" "$SYS$_wx_dir/files" "$SYS$_wx_dir/files/xlog" 2>/dev/null || true
                    chmod 0700 "$SYS$_wx_dir/files" "$SYS$_wx_dir/files/xlog" 2>/dev/null || true
                    if command -v nsenter >/dev/null 2>&1; then
                        zd_timeout 10 nsenter -t "$_p0" -m -r -w -- /system/bin/mount -t tmpfs -o "size=8m,mode=0700,uid=$_u,gid=$_g" tmpfs "$_wx_dir/files/xlog" 2>/dev/null \
                            && t "weread: mounted runtime xlog tmpfs" || true
                    else
                        t "weread: nsenter unavailable; xlog tmpfs will activate on next container boot"
                    fi
                fi ;;
            esac
        fi

        # 冷启动前先回收已启动的闲置辅助包，避免 am start 之后再起多个 ART 进程抢单核
        _pre_stop=""
        pidof com.android.defcontainer >/dev/null 2>&1 && _pre_stop="$_pre_stop am force-stop com.android.defcontainer;"
        pidof com.veradroid.ime >/dev/null 2>&1 && _pre_stop="$_pre_stop am force-stop com.veradroid.ime;"
        [ -n "$_pre_stop" ] && adb_sh_t 10 "$_pre_stop" >/dev/null 2>&1 || true

        # 若配置 BOOT_TO_HOME=1，开机停留在 ZDroidHome 书架网格；默认 BOOT_TO_HOME=0 直接启动微信读书
        if [ "${BOOT_TO_HOME:-0}" = 1 ]; then
            adb_sh_t 15 'am start -n com.zdroid.home/.HomeActivity' >/dev/null 2>&1 || true
            rm -f "$W/splash.on" "$X/ctl/sleep"
            epd_send FULL || true
            kpw4_cpu_restore
            kpw4_cpu_tune_on
            : > "$W/ui.ready" 2>/dev/null || true
            t "after_boot: ready (home)"
            return 0
        fi

        # 先完成 :32-:59 避让等待并发起微信读书启动，再撤掉开屏页，避免短暂露出桌面
        weread_wait_tick_window
        weread_launch
        rm -f "$W/splash.on" "$X/ctl/sleep"
        epd_send FULL || true
        sleep 2
        weread_protect
        : > "$W/ui.ready" 2>/dev/null || true
        t "after_boot: ready"

        # 在 after_boot 自身进程内给微信读书冷启动留足 45 秒全速 996MHz（覆盖首屏书架同步与首个整点 TIME_TICK，受 afterboot.pid 追踪）
        _si=0
        while [ "$_si" -lt 9 ]; do
            sleep 5
            _boot_pid=$(cat "$W/pid" 2>/dev/null)
            [ -n "$_boot_pid" ] && [ "$_boot_pid" = "$_p0" ] && kill -0 "$_boot_pid" 2>/dev/null || return 0
            _si=$((_si + 1))
        done
        if [ ! -f "$W/frozen" ]; then
            kpw4_cpu_restore
            kpw4_cpu_tune_on
            [ ! -f "$W/saver_frozen" ] && weread_protect
            t "after_boot: settled (cpu restored)"
        fi
        return 0
    else
        t "weread: $_pkg not installed; opening ZDroidHome shelf"
        adb_sh_t 15 'am start -n com.zdroid.home/.HomeActivity' >/dev/null 2>&1 || true
        rm -f "$W/splash.on" "$X/ctl/sleep"
        epd_send FULL || true
        kpw4_cpu_restore
        kpw4_cpu_tune_on
    fi
    : > "$W/ui.ready" 2>/dev/null || true
    t "after_boot: ready"
}
