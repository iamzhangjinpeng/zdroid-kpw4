#!/system/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# ZDroid KPW4 — 容器内 /system/bin/cmd 包装脚本
# 拦截普通应用（uid >= 10000）自行调用 cmd package compile / bg-dexopt-job，
# 统一由宿主 zdroid-aot.sh 在插电空闲时按需安全编译。
case "$1 $2" in
    "package compile"|"package bg-dexopt-job"|"package force-dex-opt")
        u=$(id -u 2>/dev/null)
        if [ -n "$u" ] && [ "$u" -ge 10000 ] 2>/dev/null; then
            log -t zdroid "blocked app-initiated cmd $1 $2 (uid=$u)" 2>/dev/null || true
            echo Success
            exit 0
        fi ;;
esac
exec /dev/vdbin/cmd "$@"
