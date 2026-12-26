#!/usr/bin/env bash
set -euo pipefail
apk="${1:?APK required}"
package=io.github.devileyes.arlab
activity="$package/.LabActivity"
mkdir -p build
trap 'timeout 10 adb logcat -d > build/android-logcat.log || true; timeout 10 adb exec-out screencap -p > build/android-startup.png || true' EXIT
echo "Installing $apk"
timeout 110 adb install --no-streaming -r "$apk"
adb logcat -c
echo "Launching $activity"
timeout 50 adb shell am start -W -n "$activity"
ready=false
for attempt in $(seq 1 36); do
    if ! timeout 8 adb logcat -d -s godot:V Godot:V AndroidRuntime:E > build/android-startup-tail.log; then
        sleep 3
        continue
    fi
    if grep -q 'AR_LAB_READY android=true plugin=true' build/android-startup-tail.log && timeout 8 adb shell pidof "$package" >/dev/null; then
        ready=true
        break
    fi
    sleep 2
done
if [[ "$ready" != true ]]; then
    grep -Ei 'FATAL|AndroidRuntime|Godot|Fatal signal' build/android-startup-tail.log | tail -65 || true
    exit 1
fi
sleep 5
adb shell pidof "$package"
adb logcat -b crash -d > build/android-crashes.log
if grep -q "$package" build/android-crashes.log; then
    cat build/android-crashes.log
    exit 1
fi
echo 'PASS: laboratory scene ready, Godot Android plugin registered, process remained alive'
