#!/system/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# ZDroid KPW4 — 容器内 /system/bin/dex2oat 包装脚本
# 1. 拦截应用对 /data 或 /storage 动态插件发起的编译（降级为 verify-at-runtime）。
# 2. 拦截 Android BackgroundDexOptService 在后台私自对已装 App 重编译（避免和微信读书抢内存或中断损坏 base.odex）：
#    只有宿主主动设置 /dev/kfb/aot.allow 时才放行对 /data/app 的编译。
sec=0
data_app=0
last=
for a in "$@"; do
    case "$a" in
        --dex-file=/data/app/*|--oat-file=/data/app/*|--oat-location=/data/app/*|--zip-location=/data/app/*) data_app=1 ;;
        --dex-file=/data/*|--dex-file=/storage/*|--dex-file=/sdcard/*|--dex-file=/mnt/*) sec=1 ;;
        --compiler-filter=*) last=${a#--compiler-filter=} ;;
    esac
done
if [ "$sec" = 1 ]; then
    case "$last" in
        verify-none|verify-at-runtime|extract) ;;
        *) set -- "$@" --compiler-filter=verify-at-runtime ;;
    esac
elif [ "$data_app" = 1 ] && [ ! -f /dev/kfb/aot.allow ]; then
    case "$last" in
        verify-none|verify-at-runtime|extract) ;;
        *) set -- "$@" --compiler-filter=verify-at-runtime ;;
    esac
fi
exec /dev/vdbin/dex2oat "$@"
