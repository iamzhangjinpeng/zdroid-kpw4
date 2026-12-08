#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# ZDroid KPW4 — 上游双仓库更新检查与差异筛选工具
# 用法：
#   sh tools/check-upstream.sh          拉取 upstream-mini 与 upstream-full，展示新提交与 KPW4 重点变更
#   sh tools/check-upstream.sh --sync   检查完后将本地 upstream-mini / upstream-full 分支快进到最新
#   sh tools/check-upstream.sh --offline 仅对比本地分支，不联网 fetch
set -u

REPO=$(cd "$(dirname "$0")/.." && pwd)
cd "$REPO" || exit 1

DO_FETCH=1
DO_SYNC=0
for _arg in "$@"; do
    case "$_arg" in
        --sync)    DO_SYNC=1 ;;
        --offline) DO_FETCH=0 ;;
        -h|--help)
            echo "Usage: sh tools/check-upstream.sh [--sync] [--offline]"
            exit 0 ;;
    esac
done

check_one() { # remote local_branch label filter_regex
    _rem=$1; _br=$2; _label=$3; _flt=$4
    echo "============================================================"
    echo "[$_label] remote=$_rem  local_branch=$_br"
    echo "============================================================"

    if ! git remote get-url "$_rem" >/dev/null 2>&1; then
        echo "  ! remote '$_rem' not configured"
        return 0
    fi

    if [ "$DO_FETCH" = 1 ]; then
        echo "  -> fetching $_rem/main ..."
        if ! git fetch "$_rem" main; then
            echo "  ! fetch failed for $_rem (network/proxy issue)"
            return 0
        fi
    fi

    if ! git rev-parse --verify "$_rem/main" >/dev/null 2>&1; then
        echo "  ! missing ref $_rem/main"
        return 0
    fi

    _local=$(git rev-parse --short "$_br" 2>/dev/null || echo "none")
    _remote=$(git rev-parse --short "$_rem/main" 2>/dev/null || echo "none")
    echo "  local: $_local   remote: $_remote"

    if [ "$_local" = "$_remote" ]; then
        echo "  OK: already up to date."
        echo
        return 0
    fi

    echo
    echo "  --- New commits ($_br..$_rem/main) ---"
    git log --oneline "$_br..$_rem/main" 2>/dev/null || git log --oneline -n 10 "$_rem/main"

    echo
    echo "  --- KPW4-relevant changed files ---"
    _files=$(git diff --name-only "$_br..$_rem/main" 2>/dev/null || true)
    _hits=$(printf '%s\n' "$_files" | grep -E "$_flt" || true)
    if [ -n "$_hits" ]; then
        printf '%s\n' "$_hits" | sed 's/^/    * /'
    else
        echo "    (none matched KPW4 filter; total changed files: $(printf '%s\n' "$_files" | grep -c .))"
    fi

    if [ "$DO_SYNC" = 1 ]; then
        _cur_br=$(git symbolic-ref --short HEAD 2>/dev/null || true)
        if [ "$_cur_br" = "$_br" ]; then
            echo "  ! skip updating '$_br' because it is currently checked out"
        elif git merge-base --is-ancestor "$_br" "$_rem/main" 2>/dev/null || ! git rev-parse --verify "$_br" >/dev/null 2>&1; then
            echo
            echo "  -> fast-forwarding local branch '$_br' -> $_rem/main"
            git branch -f "$_br" "$_rem/main"
        else
            echo "  ! local '$_br' diverged from $_rem/main; update manually if intended"
        fi
    else
        echo
        echo "  Tip: inspect diff with:"
        echo "    git diff $_br..$_rem/main -- <path>"
        echo "  Fast-forward local tracking branch with:"
        echo "    sh tools/check-upstream.sh --sync"
    fi
    echo
}

MINI_FILTER='^(host/boot/|host/models/pw4|installer/bootstrap-mini|android/MiniStub|builder/)'
FULL_FILTER='^(host/legacy/|display/|input/|kpm/|tools/|patches/|android/packages/)'

check_one upstream-mini upstream-mini "VeraDroid Mini (512MB Single-App)" "$MINI_FILTER"
check_one upstream-full upstream-full "VeraDroid Full (Core C/Kernel/Framework)" "$FULL_FILTER"
