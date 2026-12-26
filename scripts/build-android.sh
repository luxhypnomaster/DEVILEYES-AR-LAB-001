#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
: "${GODOT:=godot}"
: "${GRADLE:=gradle}"
: "${ANDROID_HOME:?Set ANDROID_HOME to Android SDK with platform 34 and Build Tools 34.0.0}"
"$GODOT" --version | awk '$0 ~ /^4\.3\.stable/ {found=1} END {exit !found}'
rm -rf "$root/android/app/build/godotAssets"
mkdir -p "$root/android/app/build/godotAssets" "$root/build"
"$GODOT" --headless --path "$root/godot" --editor --import 2>&1 | tee "$root/build/godot-import.log"
if grep -Eq 'SCRIPT ERROR:|Failed to load script' "$root/build/godot-import.log"; then
    exit 1
fi
"$GODOT" --headless --path "$root/godot" --export-pack Android "$root/build/godot-assets.zip"
python3 -m zipfile -e "$root/build/godot-assets.zip" "$root/android/app/build/godotAssets"
test -f "$root/android/app/build/godotAssets/project.binary"
"$GRADLE" --no-daemon -p "$root/android" :app:assembleDebug :calibration:assembleRelease
cp "$root/android/app/build/outputs/apk/debug/app-debug.apk" "$root/build/DEVILEYES-AR-LAB-001-debug.apk"
python3 - "$root/build/DEVILEYES-AR-LAB-001-debug.apk" "$root/build/godot-assets.zip" <<'PYTHON'
import sys
from zipfile import ZipFile
with ZipFile(sys.argv[1]) as apk, ZipFile(sys.argv[2]) as export:
    missing = {"assets/" + name for name in export.namelist() if not name.endswith("/")} - set(apk.namelist())
    if missing:
        raise SystemExit("Missing Godot assets in APK: " + ", ".join(sorted(missing)))
PYTHON
cp "$root/android/calibration/build/outputs/aar/calibration-release.aar" "$root/build/DEVILEYES-Calibration.aar"
(cd "$root/build" && sha256sum DEVILEYES-AR-LAB-001-debug.apk DEVILEYES-Calibration.aar > SHA256SUMS)
