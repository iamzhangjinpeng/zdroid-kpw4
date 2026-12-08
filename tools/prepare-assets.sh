#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# ZDroid KPW4 — 从上游离线发布包提取本机 KPW4 专属底座资产（bin / kmod / rootfs）并校验 SHA-256
#
# 这些上游预编译二进制与 124MB rootfs 镜像不提交到 Git 仓库，仅保存在本地 assets/ 目录中。
#
# 用法：
#   sh tools/prepare-assets.sh --verify
#   sh tools/prepare-assets.sh \
#       --mini   /path/to/veradroid-mini-legacy-0.1.0.tar.gz \
#       --legacy /path/to/VeraDroid-Offline-Legacy.zip
#   （--legacy 也可直接传解压出来的 veradroid-legacy-0.9.5.tar.gz）
set -eu
export COPYFILE_DISABLE=1

REPO=$(cd "$(dirname "$0")/.." && pwd)
ASSETS="$REPO/assets"
MANIFEST="$ASSETS/MANIFEST.txt"

BINS="fbink hwcomposer.kindle.so libvdshim.so netd-hostnet pivot_init vdkaf vdkaf-sf vdlmk vdloopdio vdmemd vdminipanel vdnocap vdshutwatch veradroid-epd veradroid-input"

usage() {
    cat <<EOF
Usage:
  sh tools/prepare-assets.sh --verify
  sh tools/prepare-assets.sh --mini <veradroid-mini-legacy-*.tar.gz> --legacy <VeraDroid-Offline-Legacy.zip|veradroid-legacy-*.tar.gz>
EOF
    exit 1
}

sha256_of() {
    if command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$1" | awk '{print $1}'
    else
        sha256sum "$1" | awk '{print $1}'
    fi
}

verify_manifest() {
    [ -f "$MANIFEST" ] || { echo "[assets] missing $MANIFEST"; exit 1; }
    _ok=0; _miss=0; _diff=0
    while IFS= read -r _line || [ -n "$_line" ]; do
        case "$_line" in ''|'#'*) continue ;; esac
        _want=$(printf '%s\n' "$_line" | awk '{print $1}')
        _rel=$(printf '%s\n' "$_line" | awk '{print $2}')
        _f="$ASSETS/$_rel"
        if [ ! -f "$_f" ]; then
            echo "  MISSING: assets/$_rel"
            _miss=$((_miss + 1))
            continue
        fi
        _got=$(sha256_of "$_f")
        if [ "$_got" = "$_want" ]; then
            _ok=$((_ok + 1))
        else
            echo "  DIFF:    assets/$_rel (expected $_want, got $_got)"
            _diff=$((_diff + 1))
        fi
    done < "$MANIFEST"
    echo "[assets] verify summary: ok=$_ok missing=$_miss diff=$_diff"
    [ "$_miss" = 0 ] || return 1
    if [ "$_diff" != 0 ]; then
        if [ "${1:-}" = strict ]; then
            echo "[assets] ERROR: SHA-256 mismatch detected."
            return 1
        fi
        echo "[assets] NOTE: SHA-256 differs from reference MANIFEST (normal if extracted from a newer upstream release)."
    fi
    return 0
}

MINI_TAR=""
LEGACY_ARC=""
DO_VERIFY=0

[ $# -ge 1 ] || usage
while [ $# -ge 1 ]; do
    case "$1" in
        --verify) DO_VERIFY=1; shift ;;
        --mini)   [ $# -ge 2 ] || usage; MINI_TAR=$2; shift 2 ;;
        --legacy) [ $# -ge 2 ] || usage; LEGACY_ARC=$2; shift 2 ;;
        -h|--help) usage ;;
        *) usage ;;
    esac
done

if [ "$DO_VERIFY" = 1 ] && [ -z "$MINI_TAR" ] && [ -z "$LEGACY_ARC" ]; then
    verify_manifest strict
    exit $?
fi

TMP=$(mktemp -d "${TMPDIR:-/tmp}/zdroid-assets.XXXXXX")
trap 'rm -rf "$TMP"' EXIT
trap 'rm -rf "$TMP"; exit 130' INT
trap 'rm -rf "$TMP"; exit 143' TERM HUP

if [ -n "$MINI_TAR" ]; then
    [ -f "$MINI_TAR" ] || { echo "[assets] file not found: $MINI_TAR"; exit 1; }
    echo "[assets] extracting KPW4 bin/ and kmod/ from $MINI_TAR ..."
    mkdir -p "$TMP/mini" "$ASSETS/bin" "$ASSETS/kmod/4.1.15-lab126" "$ASSETS/kmod/extra/4.1.15-lab126"
    tar -xzf "$MINI_TAR" -C "$TMP/mini"

    _mroot=$(find "$TMP/mini" -maxdepth 3 -type d -name bin | head -n 1)
    [ -n "$_mroot" ] || { echo "[assets] could not locate bin/ inside $MINI_TAR"; exit 1; }
    _mroot=$(dirname "$_mroot")

    for _b in $BINS; do
        if [ -f "$_mroot/bin/$_b" ]; then
            cp -f "$_mroot/bin/$_b" "$ASSETS/bin/$_b"
        else
            echo "  WARN: $_b not found in $_mroot/bin/"
        fi
    done
    chmod 755 "$ASSETS/bin/"* 2>/dev/null || true
    chmod 644 "$ASSETS/bin/hwcomposer.kindle.so" "$ASSETS/bin/libvdshim.so" 2>/dev/null || true

    if [ -d "$_mroot/kmod/4.1.15-lab126" ]; then
        for _d in "$_mroot"/kmod/4.1.15-lab126/pw4-*; do
            [ -d "$_d" ] || continue
            rm -rf "$ASSETS/kmod/4.1.15-lab126/$(basename "$_d")"
            cp -R "$_d" "$ASSETS/kmod/4.1.15-lab126/"
        done
    fi
    if [ -d "$_mroot/kmod/extra/4.1.15-lab126" ]; then
        for _d in "$_mroot"/kmod/extra/4.1.15-lab126/pw4-*; do
            [ -d "$_d" ] || continue
            rm -rf "$ASSETS/kmod/extra/4.1.15-lab126/$(basename "$_d")"
            cp -R "$_d" "$ASSETS/kmod/extra/4.1.15-lab126/"
        done
    fi
    echo "[assets] extracted bin/ and KPW4 kmod/."
fi

if [ -n "$LEGACY_ARC" ]; then
    [ -f "$LEGACY_ARC" ] || { echo "[assets] file not found: $LEGACY_ARC"; exit 1; }
    echo "[assets] extracting KPW4 rootfs from $LEGACY_ARC ..."
    mkdir -p "$TMP/legacy" "$ASSETS/rootfs"
    _ltar="$LEGACY_ARC"
    case "$LEGACY_ARC" in
        *.zip|*.ZIP)
            unzip -q "$LEGACY_ARC" -d "$TMP/legacy_zip"
            _ltar=$(find "$TMP/legacy_zip" -type f -name 'veradroid-legacy-*.tar.gz' | head -n 1)
            [ -n "$_ltar" ] || { echo "[assets] veradroid-legacy-*.tar.gz not found inside $LEGACY_ARC"; exit 1; } ;;
    esac

    _rpath=$(tar -tzf "$_ltar" | grep -E '(^|/)rootfs\.tar\.gz$' | head -n 1 || true)
    if [ -n "$_rpath" ]; then
        tar -xzf "$_ltar" -C "$TMP/legacy" "$_rpath"
        mv -f "$TMP/legacy/$_rpath" "$ASSETS/rootfs/kpw4-rootfs.tar.gz"
    else
        tar -xzf "$_ltar" -C "$TMP/legacy"
        _rdir=$(find "$TMP/legacy" -maxdepth 3 -type d -name rootfs | head -n 1)
        [ -n "$_rdir" ] || { echo "[assets] could not locate rootfs inside $_ltar"; exit 1; }
        tar --format=ustar -czf "$ASSETS/rootfs/kpw4-rootfs.tar.gz" -C "$_rdir" .
    fi
    echo "[assets] prepared assets/rootfs/kpw4-rootfs.tar.gz."
fi

verify_manifest
