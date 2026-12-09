#!/usr/bin/env bash
set -e

SOURCE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$SOURCE_DIR"

if [ -z "${JAVA_HOME:-}" ] && [ -d "/snap/android-studio/current/jbr" ]; then
    export JAVA_HOME="/snap/android-studio/current/jbr"
    export PATH="$JAVA_HOME/bin:$PATH"
fi

if [ -z "${ANDROID_HOME:-}" ] && [ -d "$HOME/Android/Sdk" ]; then
    export ANDROID_HOME="$HOME/Android/Sdk"
    export PATH="$ANDROID_HOME/platform-tools:$PATH"
fi

APP_NAME="ai-type-agent"
VERSION="$(grep -m1 '^version:' pubspec.yaml | sed 's/version: *//' | cut -d '+' -f1)"
# versionCode tang dan don dieu theo thoi gian (giay / 10, luon < 2,100,000,000) de cai de khong bao gio bi downgrade
BUILD_NUMBER="${BUILD_NUMBER:-$(( $(date +%s) / 10 ))}"
DIST_DIR="$SOURCE_DIR/dist"
APK_OUT="$DIST_DIR/${APP_NAME}_${VERSION}_android.apk"

echo "=== BAT DAU BIEN DICH FILE APK ANDROID ($VERSION+$BUILD_NUMBER) ==="

FLUTTER_BIN="$(which flutter 2>/dev/null || echo '/snap/bin/flutter')"
echo "1. Dang bien dich ban release Android APK bang $FLUTTER_BIN (versionCode=$BUILD_NUMBER)..."
"$FLUTTER_BIN" build apk --release --build-number="$BUILD_NUMBER"

mkdir -p "$DIST_DIR"
cp -f "$SOURCE_DIR/build/app/outputs/flutter-apk/app-release.apk" "$APK_OUT"

APK_BASENAME="$(basename "$APK_OUT")"
APK_SHA256="$(sha256sum "$APK_OUT" | awk '{print $1}')"
APK_SIZE="$(stat -c%s "$APK_OUT" 2>/dev/null || wc -c < "$APK_OUT" | tr -d ' ')"
UPDATED_AT="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

(cd "$DIST_DIR" && sha256sum "$APK_BASENAME" > "${APK_BASENAME}.sha256")

if command -v python3 >/dev/null 2>&1; then
    MANIFEST_PATH="$DIST_DIR/latest_releases.json" \
    REL_PLATFORM="android" \
    REL_VERSION="$VERSION" \
    REL_BUILD_NUMBER="$BUILD_NUMBER" \
    REL_FILE_NAME="$APK_BASENAME" \
    REL_SIZE="$APK_SIZE" \
    REL_SHA256="$APK_SHA256" \
    REL_UPDATED_AT="$UPDATED_AT" \
    python3 - <<'PY'
import json, os

manifest_path = os.environ["MANIFEST_PATH"]
data = {"schema_version": 1, "platforms": {}}
if os.path.isfile(manifest_path):
    try:
        with open(manifest_path, "r", encoding="utf-8") as f:
            loaded = json.load(f)
            if isinstance(loaded, dict):
                data.update(loaded)
    except Exception:
        pass

platforms = data.get("platforms")
if not isinstance(platforms, dict):
    platforms = {}
    data["platforms"] = platforms

platforms[os.environ["REL_PLATFORM"]] = {
    "platform": os.environ["REL_PLATFORM"],
    "version_name": os.environ["REL_VERSION"],
    "version_code": int(os.environ["REL_BUILD_NUMBER"]),
    "file_name": os.environ["REL_FILE_NAME"],
    "size": int(os.environ["REL_SIZE"]),
    "sha256": os.environ["REL_SHA256"],
    "updated_at": os.environ["REL_UPDATED_AT"],
}
data["schema_version"] = 1
data["updated_at"] = os.environ["REL_UPDATED_AT"]

with open(manifest_path, "w", encoding="utf-8") as f:
    json.dump(data, f, ensure_ascii=False, indent=2)
    f.write("\n")
PY
fi

echo "=== HOAN TAT TAO FILE APK ==="
ls -lh "$APK_OUT" "$DIST_DIR/latest_releases.json" 2>/dev/null || ls -lh "$APK_OUT"
sha256sum "$APK_OUT"
