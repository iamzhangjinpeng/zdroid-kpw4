#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Build display/epd.c into a static veradroid-epd for KPW4.
# The binary on the device runs NEON in the Y8 row compare, so this passes -mfpu=neon.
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
if [ ! -f "$FB/libunibreak/configure.ac" ]; then
    git -C "$FB" submodule update --init --depth 1 font8x8 stb libunibreak i2c-tools
fi
if [ ! -f "$FB/.zdroid-fbink-patch" ]; then
    if patch -p1 --forward --batch -d "$FB" < "$ROOT/tools/cross/fbink-state-dump.patch"; then
        echo applied > "$FB/.zdroid-fbink-patch"
    else
        echo "FBInk patch does not match this revision; building without it (only the fbink CLI needed it)"
        echo skipped > "$FB/.zdroid-fbink-patch"
    fi
fi
# Kindle builds do not link libi2c, but the Makefile still stamps it. A shallow
# clone has no i2c-tools submodule, and current i2c-tools dropped install-lib.
if ! grep -q '^install-lib' "$FB/i2c-tools/Makefile" "$FB/i2c-tools/lib/Module.mk" 2>/dev/null; then
    mkdir -p "$FB/i2c-tools"
    printf 'install-lib install-include:\n\t@true\n' > "$FB/i2c-tools/Makefile"
fi
printf 'dev\n' > "$FB/VERSION"

docker run --rm --cpus=4 --memory=4g \
    -v "$ROOT/display":/s:ro -v "$FB":/fbink -v "$WORK":/o \
    "$IMAGE" sh -c '
set -e
cd /fbink
FPU="-march=armv7-a -mtune=cortex-a9 -mfpu=neon -mfloat-abi=hard"
# A previously built libfbink.a is not rebuilt just because flags changed.
if ! grep -qx "$FPU" .kpw4-fpu 2>/dev/null || [ ! -f Release/libfbink.a ]; then
    rm -rf Release
    make kindle CROSS_TC=arm-linux-gnueabihf EXTRA_CFLAGS="$FPU" || [ -f Release/libfbink.a ]
    printf "%s\n" "$FPU" > .kpw4-fpu
fi
[ -f Release/libfbink.a ]
arm-linux-gnueabihf-gcc -O2 -static -pthread -Wall -Wno-unused-function \
    $FPU -I /fbink -c /s/epd.c -o /tmp/epd.o
if ! arm-linux-gnueabihf-readelf -A /tmp/epd.o | grep -q Tag_Advanced_SIMD; then
    echo "epd.o has no NEON; the page compare would be the C loop" >&2
    exit 1
fi
arm-linux-gnueabihf-gcc -O2 -static -pthread $FPU \
    /tmp/epd.o /fbink/Release/libfbink.a -lm -o /o/veradroid-epd
arm-linux-gnueabihf-strip /o/veradroid-epd
file /o/veradroid-epd
arm-linux-gnueabihf-readelf -A /o/veradroid-epd | grep -E "Tag_CPU_name|Tag_FP_arch|Tag_Advanced_SIMD"
'
echo "built $WORK/veradroid-epd"
