#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
: "${OPENCV_DESKTOP_JAR:?Set path to org.openpnp:opencv:4.9.0-0}"
: "${JSON_JAR:?Set path to org.json:json:20240303}"
mkdir -p "$root/build/java-regression"
classpath="$OPENCV_DESKTOP_JAR:$JSON_JAR"
javac -cp "$classpath" -d "$root/build/java-regression" \
    "$root/android/calibration/src/main/java/io/github/devileyes/arlab/CalibrationMath.java" \
    "$root/tests/CalibrationRegression.java"
java -cp "$root/build/java-regression:$classpath" io.github.devileyes.arlab.CalibrationRegression
