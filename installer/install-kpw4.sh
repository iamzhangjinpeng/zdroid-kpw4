#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# ZDroid KPW4 — 100% 独立离线安装与升级脚本（直接使用本仓库提取的 assets/，不再需要外部官方包）
#
# 准备工作（电脑 USB 挂载 Kindle 后一条命令完成）：
#   sh tools/deploy-kpw4.sh --stage-usb /Volumes/Kindle
#   # 并把微信读书墨水屏版 APK（weread_1.9.7.apk 或 weread_2.1.2.apk）放入 Kindle 的 zdroid-apks/
#
# 运行方式（弹出 USB 后，KPW4 通过 SSH 执行）：
#   sh /mnt/us/zdroid-kpw4-src/installer/install-kpw4.sh
#   # 可选指定 ext4 镜像大小（默认 1536 MB）：
#   IMG_MB=1536 sh /mnt/us/zdroid-kpw4-src/installer/install-kpw4.sh
{
set -u
PATH=/usr/bin:/bin:/usr/sbin:/sbin:$PATH
export PATH

ZD=/mnt/base-us/zdroid-kpw4
SYS=/mnt/base-us/system/zdroid-kpw4
SYSTEM_IMG=/mnt/base-us/zdroid-kpw4-sys.img
DOC=/mnt/us/documents
IMG_MB=${IMG_MB:-1536}

SRC_DIR=$(cd "$(dirname "$0")/.." && pwd)
ASSETS_DIR="$SRC_DIR/assets"
ROOTFS_TAR="$ASSETS_DIR/rootfs/kpw4-rootfs.tar.gz"
INST_LOG=/tmp/zdroid-kpw4-install.log

# 原子并发锁必须在清空日志与复制 fbink 之前获取，防止双击破坏进行中的安装
LOCK=/tmp/zdroid-kpw4-install.lock
if ! mkdir "$LOCK" 2>/dev/null; then
    _li=0
    while [ "$_li" -lt 5 ]; do
        _lp=$(cat "$LOCK/pid" 2>/dev/null || true)
        [ -n "$_lp" ] && break
        usleep 100000 2>/dev/null || sleep 1
        _li=$((_li + 1))
    done
    if [ -n "${_lp:-}" ] && kill -0 "$_lp" 2>/dev/null; then
        exit 0
    fi
    rm -rf "$LOCK" 2>/dev/null || true
    mkdir "$LOCK" 2>/dev/null || exit 0
fi
echo $$ > "$LOCK/pid"
trap 'rm -f "$LOCK/pid" 2>/dev/null || true; rmdir "$LOCK" 2>/dev/null || true' EXIT

: > "$INST_LOG" 2>/dev/null || true

# 拷贝 fbink 到 tmpfs 以绕过 /mnt/us 可能的 noexec，确保书架点击安装也能清晰显示中文进度
FBINK=
if [ -f "$ASSETS_DIR/bin/fbink" ] && cp -f "$ASSETS_DIR/bin/fbink" /tmp/zd-inst-fbink 2>/dev/null; then
    chmod 755 /tmp/zd-inst-fbink 2>/dev/null || true
    /tmp/zd-inst-fbink -e >/dev/null 2>&1 && FBINK=/tmp/zd-inst-fbink
fi
if [ -z "$FBINK" ]; then
    for _fb in /mnt/us/koreader/fbink /mnt/us/libkh/bin/fbink; do
        [ -x "$_fb" ] && "$_fb" -e >/dev/null 2>&1 && { FBINK=$_fb; break; }
    done
fi
KFONT=
for _kf in /usr/java/lib/fonts/STHeitiMedium.ttf /usr/java/lib/fonts/STSongMedium.ttf; do
    [ -f "$_kf" ] && { KFONT=$_kf; break; }
done

say() {
    echo "[install] $1${2:+ ($2)}"
    echo "[install] $1${2:+ ($2)}" >> "$INST_LOG" 2>/dev/null || true
    if [ -x "$FBINK" ] && [ -n "$KFONT" ]; then
        "$FBINK" -q -c -m -M -t "regular=$KFONT,px=34" "$1${2:+

$2}" 2>/dev/null && return 0
    fi
    if command -v eips >/dev/null 2>&1; then
        eips -c >/dev/null 2>&1 || true
        eips 1 3 "$1" >/dev/null 2>&1 || true
        [ -n "${2:-}" ] && eips 1 5 "$2" >/dev/null 2>&1 || true
    fi
}

die() {
    say "安装失败：$1" "${2:-请插 USB 查看 zdroid-kpw4/logs/install.log}"
    sleep 10
    exit 1
}

# 防止安装期间自动休眠
_mounted=0
_cleaned=0
_orig_ps=$(lipc-get-prop com.lab126.powerd preventScreenSaver 2>/dev/null || echo 0)
lipc-set-prop -i com.lab126.powerd preventScreenSaver 1 2>/dev/null || true
cleanup() {
    [ "$_cleaned" = 1 ] && return 0
    _cleaned=1
    rm -f "$SYSTEM_IMG.tmp" 2>/dev/null || true
    if [ "$_mounted" = 1 ]; then
        rm -rf "$SYS/rootfs.new" 2>/dev/null || true
        sync 2>/dev/null || true
        storage_umount >/dev/null 2>&1 || true
        _mounted=0
    fi
    lipc-set-prop -i com.lab126.powerd preventScreenSaver "${_orig_ps:-0}" 2>/dev/null || true
    rm -f /tmp/zd-inst-fbink "$LOCK/pid" 2>/dev/null || true
    rmdir "$LOCK" 2>/dev/null || true
    mkdir -p "$ZD/logs" 2>/dev/null || true
    [ -f "$INST_LOG" ] && cp -f "$INST_LOG" "$ZD/logs/install.log" 2>/dev/null || true
}
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM HUP
trap cleanup EXIT

say "ZDroid KPW4 离线安装" "纯本地 assets/，无需联网"

# 1. 基础环境与本地 assets 完整性校验
KREL=$(uname -r)
KV=$(uname -v)
say "Kernel: $KREL | $KV"
case "$KREL" in
    4.1.*) ;;
    *) say "WARNING: expected KPW4 4.1.x kernel, got $KREL" ;;
esac

[ -d "$ASSETS_DIR/bin" ]  || die "Missing $ASSETS_DIR/bin"  "Run deploy-kpw4.sh --stage-usb first"
[ -d "$ASSETS_DIR/kmod" ] || die "Missing $ASSETS_DIR/kmod" "Run deploy-kpw4.sh --stage-usb first"
[ -f "$ROOTFS_TAR" ]      || die "Missing $ROOTFS_TAR"      "Run deploy-kpw4.sh --stage-usb first"

# 2. 严格校验本机 KPW4 4.1.15 binder.ko uname-v 精确匹配
say "Checking KPW4 4.1.15 binder.ko..." "$KREL"
_kmod_ok=0
for _uf in "$ASSETS_DIR/kmod/$KREL"/pw4-*/uname-v; do
    [ -f "$_uf" ] || continue
    while IFS= read -r _line || [ -n "$_line" ]; do
        if [ "$_line" = "$KV" ]; then
            _kmod_ok=1
            say "Matched kmod: $(basename "$(dirname "$_uf")")"
            break
        fi
    done < "$_uf"
    [ "$_kmod_ok" = 1 ] && break
done
if [ "$_kmod_ok" != 1 ]; then
    die "No matching KPW4 binder.ko for this firmware" "uname-v: $KV"
fi

# 3. 先确保 /mnt/base-us 可执行，再停掉可能仍在运行的旧容器
case "$(stat -f -c %T /mnt/base-us 2>/dev/null || true)" in
    vfat|msdos|exfat) mount -o remount,exec /mnt/base-us 2>/dev/null || true ;;
esac

if [ -f "$ZD/runtime/zdroid-stop.sh" ]; then
    say "Stopping running ZDroid container..."
    ZD="$ZD" sh "$ZD/runtime/zdroid-stop.sh" >/dev/null 2>&1 || true
fi

# 4. 安装本仓库提取的 KPW4 专属 bin/、kmod/ 与运行时脚本（vfat 上使用 cp -rf 避免 cp -a 报 EPERM）
say "Installing KPW4 bin, kmod & runtime..."
mkdir -p "$ZD/bin" "$ZD/kmod" "$ZD/config" "$ZD/runtime/lib" "$ZD/entries" "$ZD/logs" "$ZD/screensaver" "$ZD/tools"

cp -rf "$ASSETS_DIR/bin/." "$ZD/bin/" || die "Failed to copy assets/bin"
cp -rf "$ASSETS_DIR/kmod/." "$ZD/kmod/" || die "Failed to copy assets/kmod"
# 底座包里的 veradroid-epd 是上游旧文件。本仓库的先画页、再等 600ms 全刷在 prebuilt 里，有就盖上去。
if [ -f "$SRC_DIR/prebuilt/kpw4/veradroid-epd" ]; then
    cp -f "$SRC_DIR/prebuilt/kpw4/veradroid-epd" "$ZD/bin/veradroid-epd" || die "Failed to copy prebuilt veradroid-epd"
    say "Installed prebuilt veradroid-epd"
fi
chmod 755 "$ZD/bin/"* 2>/dev/null || true
chmod 644 "$ZD/bin/hwcomposer.kindle.so" "$ZD/bin/libvdshim.so" 2>/dev/null || true

cp -rf "$SRC_DIR/runtime/." "$ZD/runtime/" || die "Failed to copy runtime/"
cp -rf "$SRC_DIR/entries/." "$ZD/entries/" || die "Failed to copy entries/"
[ -f "$SRC_DIR/tools/diag-kpw4.sh" ] && cp -f "$SRC_DIR/tools/diag-kpw4.sh" "$ZD/tools/"
[ -f "$SRC_DIR/LICENSE" ] && cp -f "$SRC_DIR/LICENSE" "$ZD/"
[ -f "$ZD/config/zdroid.conf" ] && cp -f "$ZD/config/zdroid.conf" "$ZD/config/zdroid.conf.bak" 2>/dev/null || true
cp -f "$SRC_DIR/config/zdroid.conf" "$ZD/config/zdroid.conf" || die "Failed to copy zdroid.conf"
chmod 755 "$ZD/runtime/"*.sh "$ZD/entries/"*.sh "$ZD/tools/"*.sh 2>/dev/null || true

# 5. 创建或复用 ext4 系统盘镜像（先清旧 .tmp 再验空间；8MB 分块低优先级写入 + sync 防看门狗超时）
if [ ! -f "$SYSTEM_IMG" ]; then
    rm -f "$SYSTEM_IMG.tmp"
    _free_mb=$(df -Pm /mnt/base-us 2>/dev/null | awk 'NR==2 {print $4}')
    _need_mb=$((IMG_MB + 200))
    if [ "${_free_mb:-0}" -lt "$_need_mb" ] 2>/dev/null; then
        die "Not enough free space on /mnt/base-us (${_free_mb:-0}MB < ${_need_mb}MB)"
    fi
    say "Creating ${IMG_MB}MB ext4 image..." "Chunked 8MB writes (2-4 min)"
    _chunks=$((IMG_MB / 8))
    _c=0
    while [ "$_c" -lt "$_chunks" ]; do
        nice -n 19 dd if=/dev/zero bs=1048576 count=8 >> "$SYSTEM_IMG.tmp" 2>/dev/null \
            || die "dd failed at chunk $_c/$_chunks"
        _c=$((_c + 1))
        if [ $((_c % 8)) -eq 0 ]; then
            sync 2>/dev/null || true
            usleep 100000 2>/dev/null || true
            say "Image progress: $((_c * 8)) / ${IMG_MB} MB"
        fi
    done
    sync 2>/dev/null || true
    say "Formatting ext4 system image..."
    nice -n 19 mkfs.ext4 -F -O ^metadata_csum "$SYSTEM_IMG.tmp" >/dev/null 2>&1 \
        || nice -n 19 mkfs.ext4 -F "$SYSTEM_IMG.tmp" >/dev/null 2>&1 \
        || die "mkfs.ext4 failed"
    mv -f "$SYSTEM_IMG.tmp" "$SYSTEM_IMG"
else
    say "Reusing existing $SYSTEM_IMG (user data preserved)"
fi

# 6. 挂载系统盘并解压 KPW4 专属 AOSP 7.1.1 rootfs（ro.vd.oec=2，保留 $SYS/data 与 user.conf；安装期固定走标准 loop）
_inst_fbink=$FBINK
LOOP_KMOD=0
export LOOP_KMOD
. "$ZD/runtime/lib/core.sh"
[ -z "$FBINK" ] && FBINK=$_inst_fbink
storage_mount || die "Failed to mount $SYSTEM_IMG"
_mounted=1

say "Extracting KPW4 AOSP rootfs..." "Please wait 1-2 minutes"
rm -rf "$SYS/rootfs.new" "$SYS/rootfs.old" "$SYS/data/dalvik-cache"/* 2>/dev/null || true
mkdir -p "$SYS/rootfs.new" "$SYS/data" "$SYS/preinstall"
nice -n 19 tar -xzf "$ROOTFS_TAR" -C "$SYS/rootfs.new" \
    || die "Failed to extract $ROOTFS_TAR"

# 彻底移除上游 VeraHome 与残留用户覆盖包，内置自研极简桌面 ZDroidHome.apk
rm -rf "$SYS/rootfs.new/system/priv-app/VeraHome" "$SYS/data/data/com.veradroid.home" "$SYS/data/app/com.zdroid.home-"* 2>/dev/null || true
if [ -f "$ZD/runtime/ZDroidHome.apk" ]; then
    mkdir -p "$SYS/rootfs.new/system/priv-app/ZDroidHome" || die "Failed to create ZDroidHome dir"
    cp -f "$ZD/runtime/ZDroidHome.apk" "$SYS/rootfs.new/system/priv-app/ZDroidHome/ZDroidHome.apk" \
        || die "Failed to install ZDroidHome.apk"
    chmod 755 "$SYS/rootfs.new/system/priv-app/ZDroidHome" 2>/dev/null || true
    chmod 644 "$SYS/rootfs.new/system/priv-app/ZDroidHome/ZDroidHome.apk" 2>/dev/null || true
fi

if [ -d "$SYS/rootfs" ]; then
    mv "$SYS/rootfs" "$SYS/rootfs.old" || die "Failed to rotate existing rootfs"
fi
mv "$SYS/rootfs.new" "$SYS/rootfs" || {
    [ -d "$SYS/rootfs.old" ] && mv "$SYS/rootfs.old" "$SYS/rootfs" 2>/dev/null || true
    die "Failed to activate new rootfs"
}
rm -rf "$SYS/rootfs.old"

# 7. 预置微信读书 APK（/mnt/base-us 与 /mnt/us 为同一盘，仅扫一次防重复拷贝）
mkdir -p /mnt/base-us/zdroid-apks 2>/dev/null || true
for _apk in /mnt/base-us/zdroid-apks/*.apk; do
    [ -f "$_apk" ] || continue
    say "Staging APK: $(basename "$_apk")"
    cp -f "$_apk" "$SYS/preinstall/" 2>/dev/null || true
done

# 8. 安装 Kindle 书架启动脚本（启动 / 彻底关闭 / 一键热点编译 / 一键诊断）
mkdir -p "$DOC" 2>/dev/null || true
for _e in ZDroid-WeRead.sh ZDroid-Stop.sh ZDroid-AOT.sh ZDroid-Diag.sh; do
    [ -f "$ZD/entries/$_e" ] && cp -f "$ZD/entries/$_e" "$DOC/$_e" && chmod 755 "$DOC/$_e" 2>/dev/null || true
done

# 9. 安全卸载系统盘，保证立即可插 USB
sync 2>/dev/null || true
storage_umount
_mounted=0

say "ZDroid KPW4 安装完成！" "请返回书架点击 ZDroid-WeRead.sh 启动微信读书"
sleep 5
exit 0
}
