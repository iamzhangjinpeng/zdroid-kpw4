#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Build & sign ZDroidHome.apk (pure Android 7.1 API 25 Java, zero Gradle/AndroidX bloat)
set -eu

REPO=$(cd "$(dirname "$0")/.." && pwd)
APP_DIR="$REPO/apps/zdroid-home"
BUILD_DIR="$REPO/out/zdroid-home-build"
OUT_APK="${1:-$REPO/runtime/ZDroidHome.apk}"
KEYSTORE="${ZDROID_KEYSTORE:-$REPO/out/zdroid-home.keystore}"

# Auto-detect Android SDK
SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
if [ -z "$SDK" ]; then
    for _cand in /opt/homebrew/share/android-commandlinetools "$HOME/Library/Android/sdk" /usr/local/share/android-commandlinetools "$HOME/Android/Sdk" /opt/android-sdk; do
        [ -d "$_cand/build-tools" ] && { SDK="$_cand"; break; }
    done
fi
[ -n "$SDK" ] && [ -d "$SDK/build-tools" ] || { echo "ERROR: Android SDK not found (set ANDROID_HOME)" >&2; exit 1; }

BT_DIR=$(ls -1d "$SDK"/build-tools/* 2>/dev/null | sort -V | tail -n 1)
PLAT_JAR=$(ls -1 "$SDK"/platforms/android-*/android.jar 2>/dev/null | sort -V | tail -n 1)
[ -x "$BT_DIR/aapt2" ] && [ -x "$BT_DIR/d8" ] && [ -x "$BT_DIR/zipalign" ] && [ -x "$BT_DIR/apksigner" ] \
    || { echo "ERROR: build-tools incomplete in $BT_DIR" >&2; exit 1; }
[ -f "$PLAT_JAR" ] || { echo "ERROR: android.jar not found under $SDK/platforms" >&2; exit 1; }

echo "Using SDK: $SDK"
echo "  build-tools: $(basename "$BT_DIR")"
echo "  android.jar: $PLAT_JAR"

rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR/res_flat" "$BUILD_DIR/gen" "$BUILD_DIR/classes" "$BUILD_DIR/dex" "$(dirname "$OUT_APK")" "$(dirname "$KEYSTORE")"

# 1. Compile & link resources with aapt2
"$BT_DIR/aapt2" compile --dir "$APP_DIR/res" -o "$BUILD_DIR/res_flat/res.zip"
"$BT_DIR/aapt2" link \
    -o "$BUILD_DIR/unaligned.apk" \
    -I "$PLAT_JAR" \
    --manifest "$APP_DIR/AndroidManifest.xml" \
    --min-sdk-version 25 \
    --target-sdk-version 25 \
    --java "$BUILD_DIR/gen" \
    "$BUILD_DIR/res_flat/res.zip"

# 2. Compile Java 8 bytecode (100% compatible with Android 7.1 ART/d8; quote paths for spaces)
find "$APP_DIR/src" "$BUILD_DIR/gen" -name '*.java' -exec printf '"%s"\n' {} + > "$BUILD_DIR/sources.txt"
javac -encoding UTF-8 -source 8 -target 8 \
    -Xlint:-options \
    -classpath "$PLAT_JAR" \
    -d "$BUILD_DIR/classes" \
    @"$BUILD_DIR/sources.txt"

# 3. Dex to API 25 bytecode (space-safe invocation)
find "$BUILD_DIR/classes" -name '*.class' -exec "$BT_DIR/d8" --min-api 25 --lib "$PLAT_JAR" --output "$BUILD_DIR/dex" {} +

# 4. Pack classes.dex into APK
( cd "$BUILD_DIR/dex" && zip -q -u "$BUILD_DIR/unaligned.apk" classes.dex )

# 5. Zipalign (4-byte alignment)
"$BT_DIR/zipalign" -f -p 4 "$BUILD_DIR/unaligned.apk" "$BUILD_DIR/aligned.apk"

# 6. Generate keystore if missing & sign with V1 + V2 for Android 7.1
if [ ! -f "$KEYSTORE" ]; then
    keytool -genkeypair -v \
        -keystore "$KEYSTORE" \
        -storepass zdroidkpw4 \
        -keypass zdroidkpw4 \
        -alias zdroid \
        -keyalg RSA -keysize 2048 -validity 10000 \
        -dname "CN=ZDroid KPW4, O=ZDroid, C=CN" >/dev/null 2>&1
fi

"$BT_DIR/apksigner" sign \
    --ks "$KEYSTORE" \
    --ks-key-alias zdroid \
    --ks-pass pass:zdroidkpw4 \
    --key-pass pass:zdroidkpw4 \
    --v1-signing-enabled true \
    --v2-signing-enabled true \
    --v3-signing-enabled false \
    --v4-signing-enabled false \
    --out "$OUT_APK" \
    "$BUILD_DIR/aligned.apk"

"$BT_DIR/apksigner" verify --verbose "$OUT_APK" >/dev/null
ls -lh "$OUT_APK"
echo "OK: built & verified $OUT_APK"
