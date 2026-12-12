#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Build display/epd.c into a static veradroid-epd for KPW4.
# i.MX6SLL has VFPv3-D16 and no NEON, so this does not pass -mfpu=neon.
# Needs Docker. Output: out/epd-kpw4/veradroid-epd (out/ is gitignored).
#   sh tools/cross/build-epd-kpw4.sh
set -eu
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
IMAGE=vdcross-legacy:gcc5-glibc219
WORK=${VD_BUILD:-$ROOT/out/epd-kpw4}
FB=${FBINK_DIR:-$WORK/FBInk}

mkdir -p "$WORK"
if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
    docker build -t "$IMAGE" -f "$ROOT/tools/cross/Dockerfile.legacy" "$ROOT/tools/cross"
fi

if [ ! -f "$FB/fbink.c" ]; then
    git clone --depth 1 https://github.com/NiLuJe/FBInk.git "$FB"
fi
if [ ! -f "$FB/.zdroid-fbink-patch" ]; then
    patch -p1 -d "$FB" < "$ROOT/tools/cross/fbink-state-dump.patch"
    : > "$FB/.zdroid-fbink-patch"
fi

docker run --rm --cpus=4 --memory=4g \
    -v "$ROOT/display":/s:ro -v "$FB":/fbink -v "$WORK":/o \
    "$IMAGE" sh -c '
set -e
cd /fbink
if [ ! -f Release/libfbink.a ]; then
    make kindle CROSS_TC=arm-linux-gnueabihf || [ -f Release/libfbink.a ]
fi
[ -f Release/libfbink.a ]
arm-linux-gnueabihf-gcc -O2 -static -pthread -Wall -Wno-unused-function \
    -march=armv7-a -mtune=cortex-a9 -mfpu=vfpv3-d16 -mfloat-abi=hard \
    -I /fbink /s/epd.c /fbink/Release/libfbink.a -lm -o /o/veradroid-epd
arm-linux-gnueabihf-strip /o/veradroid-epd
file /o/veradroid-epd
'
echo "built $WORK/veradroid-epd"
