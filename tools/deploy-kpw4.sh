#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# ZDroid KPW4 — 开发机同步与热部署工具（自动 sh -n 校验 + 备份回滚）
# 用法：
#   sh tools/deploy-kpw4.sh --check                 仅做全量 POSIX sh -n 语法检查
#   sh tools/deploy-kpw4.sh --stage-usb /Volumes/Kindle
#                                                   首次离线安装前，把整个仓库部署到 Kindle 的 zdroid-kpw4-src/
#   sh tools/deploy-kpw4.sh --usb /Volumes/Kindle   USB 挂载后直接更新已安装的 runtime/config/entries（带自动备份）
#   sh tools/deploy-kpw4.sh --ssh root@192.168.x.x  Wi-Fi SSH 热更新到 KPW4（不重装 rootfs，带自动备份）
#   sh tools/deploy-kpw4.sh --rollback-ssh root@192.168.x.x
#                                                   回滚上次 SSH 部署的 runtime/config 备份
set -eu
export COPYFILE_DISABLE=1

REPO=$(cd "$(dirname "$0")/.." && pwd)

check_syntax() {
    echo "[deploy] running sh -n syntax check..."
    _fail=0
    for _f in \
        "$REPO"/config/zdroid.conf \
        "$REPO"/runtime/*.sh \
        "$REPO"/runtime/lib/*.sh \
        "$REPO"/entries/*.sh \
        "$REPO"/installer/*.sh \
        "$REPO"/tools/*.sh; do
        [ -f "$_f" ] || continue
        if ! sh -n "$_f"; then
            echo "  FAIL: $_f"
            _fail=1
        fi
    done
    [ "$_fail" = 0 ] || { echo "[deploy] syntax check failed, aborting."; exit 1; }
    echo "[deploy] all scripts passed sh -n."
}

usage() {
    cat <<EOF
Usage:
  sh tools/deploy-kpw4.sh --check
  sh tools/deploy-kpw4.sh --stage-usb <kindle_usb_mount>
  sh tools/deploy-kpw4.sh --usb <kindle_usb_mount>
  sh tools/deploy-kpw4.sh --ssh <user@kindle_ip>
  sh tools/deploy-kpw4.sh --rollback-ssh <user@kindle_ip>
EOF
    exit 1
}

[ $# -ge 1 ] || usage
MODE=$1
TARGET=${2:-}

case "$MODE" in
    --check)
        check_syntax
        exit 0 ;;
    --stage-usb)
        [ -n "$TARGET" ] && [ -d "$TARGET" ] || { echo "Error: mount point '$TARGET' not found"; exit 1; }
        check_syntax
        [ -d "$REPO/assets/bin" ] && [ -d "$REPO/assets/kmod" ] && [ -f "$REPO/assets/rootfs/kpw4-rootfs.tar.gz" ] \
            || { echo "Error: incomplete assets/ under $REPO (extract release tarball or run prepare-assets.sh first)"; exit 1; }
        _dst="$TARGET/zdroid-kpw4-src"
        mkdir -p "$_dst" "$TARGET/zdroid-apks" "$TARGET/documents"
        rm -rf "$_dst/runtime" "$_dst/config" "$_dst/entries" "$_dst/installer" "$_dst/tools" "$_dst/assets" "$_dst/prebuilt"
        cp -R "$REPO/runtime" "$REPO/config" "$REPO/entries" "$REPO/installer" "$REPO/tools" "$REPO/assets" "$REPO/LICENSE" "$_dst/"
        [ -d "$REPO/prebuilt" ] && cp -R "$REPO/prebuilt" "$_dst/prebuilt"
        cp -f "$REPO/entries/ZDroid-Install.sh" "$TARGET/documents/ZDroid-Install.sh"
        find "$_dst" -name '._*' -delete 2>/dev/null || true
        rm -f "$TARGET/documents/._ZDroid-"* 2>/dev/null || true
        echo "[deploy] staged standalone offline bundle (including KPW4 assets/) to $_dst"
        echo "[deploy] installed bookshelf installer: $TARGET/documents/ZDroid-Install.sh"
        echo "Next steps:"
        echo "  1. Put WeRead 1.9.7 or 2.1.2 APK in $TARGET/zdroid-apks/"
        echo "  2. Eject USB, then tap 'ZDroid Install' directly on Kindle bookshelf!" ;;
    --usb)
        [ -n "$TARGET" ] && [ -d "$TARGET/zdroid-kpw4" ] || { echo "Error: '$TARGET/zdroid-kpw4' not found (run --stage-usb + install first)"; exit 1; }
        check_syntax
        _dst="$TARGET/zdroid-kpw4"
        _bak="$_dst/backup.prev"
        rm -rf "$_bak"
        mkdir -p "$_bak" "$_dst/config" "$_dst/entries" "$_dst/tools"
        [ -d "$_dst/runtime" ] && cp -R "$_dst/runtime" "$_bak/"
        [ -d "$_dst/config" ] && cp -R "$_dst/config" "$_bak/"
        rm -rf "$_dst/runtime"
        cp -R "$REPO/runtime" "$_dst/runtime"
        cp -f "$REPO/config/zdroid.conf" "$_dst/config/zdroid.conf"
        cp -f "$REPO/entries/"*.sh "$_dst/entries/"
        for _e in ZDroid-WeRead.sh ZDroid-Diag.sh; do
            [ -f "$REPO/entries/$_e" ] && cp -f "$REPO/entries/$_e" "$TARGET/documents/$_e" 2>/dev/null || true
        done
        for _e in ZDroid-Stop.sh ZDroid-AOT.sh ZDroid-Install.sh; do
            [ -f "$TARGET/documents/$_e" ] && [ -f "$REPO/entries/$_e" ] \
                && cp -f "$REPO/entries/$_e" "$TARGET/documents/$_e" 2>/dev/null || true
        done
        cp -f "$REPO/tools/diag-kpw4.sh" "$_dst/tools/diag-kpw4.sh"
        cp -f "$REPO/tools/test-weread-trim.sh" "$_dst/tools/test-weread-trim.sh"
        if [ -f "$REPO/assets/bin/hwcomposer.kindle.so" ] && [ -d "$_dst/bin" ] \
            && ! cmp -s "$REPO/assets/bin/hwcomposer.kindle.so" "$_dst/bin/hwcomposer.kindle.so" 2>/dev/null; then
            [ -f "$_dst/bin/hwcomposer.kindle.so" ] && cp -f "$_dst/bin/hwcomposer.kindle.so" "$_bak/hwcomposer.kindle.so" 2>/dev/null || true
            cp -f "$REPO/assets/bin/hwcomposer.kindle.so" "$_dst/bin/hwcomposer.kindle.so"
            chmod 644 "$_dst/bin/hwcomposer.kindle.so" 2>/dev/null || true
            echo "[deploy] updated $_dst/bin/hwcomposer.kindle.so"
        fi
        if [ -f "$REPO/assets/bin/vdminipanel" ] && [ -d "$_dst/bin" ] \
            && ! cmp -s "$REPO/assets/bin/vdminipanel" "$_dst/bin/vdminipanel" 2>/dev/null; then
            [ -f "$_dst/bin/vdminipanel" ] && cp -f "$_dst/bin/vdminipanel" "$_bak/vdminipanel" 2>/dev/null || true
            cp -f "$REPO/assets/bin/vdminipanel" "$_dst/bin/vdminipanel"
            chmod 755 "$_dst/bin/vdminipanel" 2>/dev/null || true
            echo "[deploy] updated $_dst/bin/vdminipanel"
        fi
        if [ -f "$REPO/prebuilt/kpw4/veradroid-epd" ] && [ -d "$_dst/bin" ] \
            && ! cmp -s "$REPO/prebuilt/kpw4/veradroid-epd" "$_dst/bin/veradroid-epd" 2>/dev/null; then
            [ -f "$_dst/bin/veradroid-epd" ] && cp -f "$_dst/bin/veradroid-epd" "$_bak/veradroid-epd" 2>/dev/null || true
            cp -f "$REPO/prebuilt/kpw4/veradroid-epd" "$_dst/bin/veradroid-epd"
            chmod 755 "$_dst/bin/veradroid-epd" 2>/dev/null || true
            echo "[deploy] updated $_dst/bin/veradroid-epd"
        fi
        # 若本地已放置 vdloop.ko（按套件或单文件），同步到 Kindle 的 kmod/extra/4.1.15-lab126/
        if [ -d "$REPO/assets/kmod/extra/4.1.15-lab126" ] && [ -d "$_dst/kmod" ]; then
            _vdsynced=0
            for _vko in "$REPO/assets/kmod/extra/4.1.15-lab126/vdloop.ko" "$REPO/assets/kmod/extra/4.1.15-lab126"/*/vdloop.ko; do
                [ -f "$_vko" ] || continue
                _vrel=${_vko#"$REPO/assets/"}
                mkdir -p "$_dst/$(dirname "$_vrel")"
                if ! cmp -s "$_vko" "$_dst/$_vrel" 2>/dev/null; then
                    cp -f "$_vko" "$_dst/$_vrel"
                    _vdsynced=$((_vdsynced + 1))
                fi
            done
            [ "$_vdsynced" -gt 0 ] && echo "[deploy] synced $_vdsynced vdloop.ko module(s)"
        fi
        find "$_dst" -name '._*' -delete 2>/dev/null || true
        rm -f "$TARGET/documents/._ZDroid-"* 2>/dev/null || true
        echo "[deploy] updated $_dst (previous version backed up to $_bak)" ;;
    --ssh)
        [ -n "$TARGET" ] || usage
        check_syntax
        echo "[deploy] syncing runtime/config/entries to $TARGET:/mnt/base-us/zdroid-kpw4 ..."
        ssh "$TARGET" 'set -e; [ -d /mnt/base-us/zdroid-kpw4 ]; mkdir -p /mnt/base-us/zdroid-kpw4/backup.prev /mnt/base-us/zdroid-kpw4/config /mnt/base-us/zdroid-kpw4/tools /mnt/base-us/zdroid-kpw4/entries; rm -rf /mnt/base-us/zdroid-kpw4/backup.prev/*; [ -d /mnt/base-us/zdroid-kpw4/runtime ] && cp -rf /mnt/base-us/zdroid-kpw4/runtime /mnt/base-us/zdroid-kpw4/backup.prev/; [ -d /mnt/base-us/zdroid-kpw4/config ] && cp -rf /mnt/base-us/zdroid-kpw4/config /mnt/base-us/zdroid-kpw4/backup.prev/'
        tar --format=ustar -cf - -C "$REPO" runtime config/zdroid.conf entries tools/diag-kpw4.sh tools/test-weread-trim.sh \
            | ssh "$TARGET" 'set -e; tar -xf - -C /mnt/base-us/zdroid-kpw4; chmod 755 /mnt/base-us/zdroid-kpw4/runtime/*.sh /mnt/base-us/zdroid-kpw4/entries/*.sh /mnt/base-us/zdroid-kpw4/tools/*.sh 2>/dev/null || true; for _e in ZDroid-WeRead.sh ZDroid-Diag.sh; do [ -f "/mnt/base-us/zdroid-kpw4/entries/$_e" ] && cp -f "/mnt/base-us/zdroid-kpw4/entries/$_e" "/mnt/us/documents/$_e" 2>/dev/null || true; done; for _e in ZDroid-Stop.sh ZDroid-AOT.sh ZDroid-Install.sh; do [ -f "/mnt/us/documents/$_e" ] && [ -f "/mnt/base-us/zdroid-kpw4/entries/$_e" ] && cp -f "/mnt/base-us/zdroid-kpw4/entries/$_e" "/mnt/us/documents/$_e" 2>/dev/null || true; done'
        if [ -f "$REPO/assets/bin/hwcomposer.kindle.so" ]; then
            tar --format=ustar -cf - -C "$REPO/assets/bin" hwcomposer.kindle.so \
                | ssh "$TARGET" 'set -e; [ -d /mnt/base-us/zdroid-kpw4/bin ] && tar -xf - -C /mnt/base-us/zdroid-kpw4/bin && chmod 644 /mnt/base-us/zdroid-kpw4/bin/hwcomposer.kindle.so'
            echo "[deploy] synced bin/hwcomposer.kindle.so"
        fi
        if [ -f "$REPO/assets/bin/vdminipanel" ]; then
            tar --format=ustar -cf - -C "$REPO/assets/bin" vdminipanel \
                | ssh "$TARGET" 'set -e; [ -d /mnt/base-us/zdroid-kpw4/bin ] && tar -xf - -C /mnt/base-us/zdroid-kpw4/bin && chmod 755 /mnt/base-us/zdroid-kpw4/bin/vdminipanel'
            echo "[deploy] synced bin/vdminipanel"
        fi
        if [ -f "$REPO/prebuilt/kpw4/veradroid-epd" ]; then
            tar --format=ustar -cf - -C "$REPO/prebuilt/kpw4" veradroid-epd \
                | ssh "$TARGET" 'set -e; [ -d /mnt/base-us/zdroid-kpw4/bin ] && tar -xf - -C /mnt/base-us/zdroid-kpw4/bin && chmod 755 /mnt/base-us/zdroid-kpw4/bin/veradroid-epd'
            echo "[deploy] synced bin/veradroid-epd"
        fi
        if [ -d "$REPO/assets/kmod/extra/4.1.15-lab126" ]; then
            _vkos=$(cd "$REPO/assets" && find kmod/extra/4.1.15-lab126 -name 'vdloop.ko' 2>/dev/null || true)
            if [ -n "$_vkos" ]; then
                # shellcheck disable=SC2086
                tar --format=ustar -cf - -C "$REPO/assets" $_vkos \
                    | ssh "$TARGET" 'set -e; [ -d /mnt/base-us/zdroid-kpw4/kmod ] && tar -xf - -C /mnt/base-us/zdroid-kpw4'
                echo "[deploy] synced vdloop.ko module(s)"
            fi
        fi
        echo "[deploy] SSH deploy complete. Changes take effect on next restart (or run zdroid-stop.sh && zdroid-start.sh)." ;;
    --rollback-ssh)
        [ -n "$TARGET" ] || usage
        echo "[deploy] rolling back $TARGET:/mnt/base-us/zdroid-kpw4 from backup.prev ..."
        ssh "$TARGET" 'set -e; [ -d /mnt/base-us/zdroid-kpw4/backup.prev/runtime ]; rm -rf /mnt/base-us/zdroid-kpw4/runtime.restore; cp -rf /mnt/base-us/zdroid-kpw4/backup.prev/runtime /mnt/base-us/zdroid-kpw4/runtime.restore; rm -rf /mnt/base-us/zdroid-kpw4/runtime; mv /mnt/base-us/zdroid-kpw4/runtime.restore /mnt/base-us/zdroid-kpw4/runtime; if [ -f /mnt/base-us/zdroid-kpw4/backup.prev/config/zdroid.conf ]; then mkdir -p /mnt/base-us/zdroid-kpw4/config; cp -f /mnt/base-us/zdroid-kpw4/backup.prev/config/zdroid.conf /mnt/base-us/zdroid-kpw4/config/zdroid.conf; fi'
        echo "[deploy] rollback complete." ;;
    *)
        usage ;;
esac
