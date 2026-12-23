#!/bin/bash
# Records the background-location video Google Play asks for, on an Android Automotive emulator
# against the local Firebase emulators. Nothing is uploaded.
#
#   tools/play-video.sh
#
# Starts a 1024x768 Automotive emulator if none is running. Output: build/play-video/v3-*.
set -euo pipefail
cd "$(dirname "$0")/.."
sdk="$(sed -n 's/^sdk\.dir=//p' local.properties)"
export PATH="$sdk/platform-tools:$sdk/emulator:$PATH"

is_car() { [ "$(adb -s "$1" shell pm has-feature android.hardware.type.automotive 2>/dev/null | tr -d '\r')" = true ]; }
pick() { for s in $(adb devices | awk '/^emulator-.*device$/{print $1}'); do if is_car "$s"; then echo "$s"; return; fi; done; }
# What the screen really is, including any "wm size" override (a portrait test setup, say).
landscape() { adb -s "$1" shell wm size 2>/dev/null | tr -d '\r' | sed '/^$/d' | tail -1 | grep -q '1024x768$'; }
pick_landscape() { for s in $(adb devices | awk '/^emulator-.*device$/{print $1}'); do if is_car "$s" && landscape "$s"; then echo "$s"; return; fi; done; }

adb start-server >/dev/null 2>&1
export ANDROID_SERIAL="${ANDROID_SERIAL:-$(pick_landscape)}"
[ -n "$ANDROID_SERIAL" ] || ANDROID_SERIAL="$(pick)"
if [ -z "$ANDROID_SERIAL" ]; then
  avd=""; fallback=""
  for c in "${ANDROID_AVD_HOME:-$HOME/.android/avd}"/*.avd/config.ini; do
    [ -f "$c" ] || continue
    grep -qi automotive "$c" || continue
    w="$(sed -n 's/^hw\.lcd\.width *= *//p' "$c")"; h="$(sed -n 's/^hw\.lcd\.height *= *//p' "$c")"
    if [ "${w:-0}" = 1024 ] && [ "${h:-0}" = 768 ]; then
      name="$(basename "$(dirname "$c")" .avd)"
      echo "Found emulator $name"
      # One named portrait is somebody's portrait setup: only if there's nothing else.
      case "$name" in *[Pp]ortrait*) fallback="${fallback:-$name}" ;; *) avd="${avd:-$name}" ;; esac
    fi
  done
  avd="${avd:-$fallback}"
  [ -n "$avd" ] || { echo "No 1024x768 Automotive emulator found. Start yours, then run this again."; exit 1; }
  echo "Starting emulator $avd"
  mkdir -p build/play-video
  nohup emulator -avd "$avd" >build/play-video/emulator.log 2>&1 &
  for _ in $(seq 90); do ANDROID_SERIAL="$(pick)"; [ -n "$ANDROID_SERIAL" ] && break; sleep 2; done
  [ -n "$ANDROID_SERIAL" ] || { echo "The emulator didn't start. See build/play-video/emulator.log"; exit 1; }
  until [ "$(adb shell getprop sys.boot_completed | tr -d '\r')" = 1 ]; do sleep 2; done
  sleep 15
fi
echo "Using $ANDROID_SERIAL"
./gradlew :automotive:assembleScreenshots
exec ios-native/tools/emulators.sh "node '$PWD/tools/play-video.js'"
