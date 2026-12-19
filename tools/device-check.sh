#!/usr/bin/env bash
# Health check of Convoy on one connected car or emulator, over adb.
#   tools/device-check.sh 07515753406065010238        (QX60)
#   tools/device-check.sh emulator-5554
# Checks: device clock, network and DNS to Firebase, Convoy installed + version + permissions,
# launches Convoy, then reads its log for connection state, clock correction, errors and crashes,
# and saves a screenshot. Report and screenshot go to build/diag/.
set -uo pipefail
S="${1:?usage: device-check.sh <adb serial>}"
ADB="${ADB:-$(command -v adb || echo "$HOME/Library/Android/sdk/platform-tools/adb")}"
PKG=com.marvelapps.convoy
cd "$(dirname "$0")/.." && mkdir -p build/diag
STAMP=$(date +%Y%m%d-%H%M%S); OUT="build/diag/device-$S-$STAMP.txt"; SHOT="build/diag/device-$S-$STAMP.png"
a() { "$ADB" -s "$S" "$@"; }
pass=0; warn=0; fail=0
ok()   { echo "PASS  $*"; pass=$((pass+1)); }
wn()   { echo "WARN  $*"; warn=$((warn+1)); }
bad()  { echo "FAIL  $*"; fail=$((fail+1)); }

{
echo "Convoy device check · $S · $(date)"
if ! a get-state >/dev/null 2>&1; then bad "device $S not connected (adb devices)"; exit 1; fi
echo "device: $(a shell getprop ro.product.manufacturer | tr -d '\r') $(a shell getprop ro.product.model | tr -d '\r') · Android $(a shell getprop ro.build.version.release | tr -d '\r')"

# Clock: Convoy corrects for it, but a big error is worth knowing.
host=$(date -u +%s); dev=$(a shell date -u +%s | tr -d '\r'); skew=$((dev - host))
if [ ${skew#-} -le 60 ]; then ok "clock within 60 s of this Mac ($skew s)"; else wn "clock off by $skew s (Convoy corrects for this)"; fi

# Network and DNS to the servers Convoy needs.
conn=$(a shell dumpsys connectivity 2>/dev/null | tr -d '\r')
if echo "$conn" | grep -q "VALIDATED"; then ok "Android sees a working (validated) network"
elif echo "$conn" | grep -q "INTERNET"; then wn "network up but not validated by Android (some car networks never are)"
else bad "no network"; fi
for host in convoy-c1dbd-default-rtdb.firebaseio.com us-central1-convoy-c1dbd.cloudfunctions.net firebaseinstallations.googleapis.com; do
  r=$(a shell ping -c 1 -W 3 "$host" 2>&1 | tr -d '\r')
  if echo "$r" | grep -qiE "unknown host|bad address"; then bad "DNS can't resolve $host"; else ok "DNS resolves $host"; fi
done

# App installed, version, permissions.
pkg=$(a shell dumpsys package $PKG 2>/dev/null | tr -d '\r')
if [ -z "$(echo "$pkg" | grep versionName)" ]; then bad "Convoy not installed"; exit 1; fi
ok "Convoy $(echo "$pkg" | grep -m1 versionName | xargs) ($(echo "$pkg" | grep -m1 versionCode | awk '{print $1}')) · installed $(echo "$pkg" | grep -m1 lastUpdateTime | cut -d= -f2)"
for p in ACCESS_FINE_LOCATION ACCESS_BACKGROUND_LOCATION POST_NOTIFICATIONS; do
  if echo "$pkg" | grep -q "android.permission.$p: granted=true"; then ok "$p granted"; else wn "$p not granted"; fi
done

# Launch and watch for 25 s.
a logcat -c
a shell am start -n $PKG/androidx.car.app.activity.CarAppActivity >/dev/null 2>&1 || a shell monkey -p $PKG 1 >/dev/null 2>&1
echo "launched Convoy; watching 25 s…"; sleep 25
pid=$(a shell pidof $PKG | tr -d '\r')
if [ -n "$pid" ]; then ok "Convoy running (pid $pid)"; else bad "Convoy not running after launch"; fi
log=$(a logcat -d -v time 2>/dev/null | tr -d '\r')
appLog=$(echo "$log" | grep -E "Connectivity|ServerClock|ConvoyBackend|ConvoyPerf|Diagnostics|LocationShare|AndroidRuntime|FirebaseAuth|PersistentConnection")
if echo "$log" | grep -q "FATAL EXCEPTION"; then bad "crash: $(echo "$log" | grep -A3 'FATAL EXCEPTION' | head -4 | tr '\n' ' ')"; else ok "no crashes"; fi
c=$(echo "$appLog" | grep "Connectivity" | tail -1)
case "$c" in
  *ONLINE*) ok "Convoy is connected to its server";;
  *SERVER_UNREACHABLE*) bad "network up but Convoy can't reach its server (carmaker data plan? try a hotspot): $c";;
  *NO_NETWORK*) bad "no network for Convoy: $c";;
  *) ok "no connection warnings (connected at start)";;
esac
echo "$appLog" | grep -q "ServerClock" && wn "$(echo "$appLog" | grep ServerClock | tail -1 | sed 's/.*ServerClock[^:]*: //')"
errs=$(echo "$appLog" | grep -E " [EW]/(ConvoyBackend|Diagnostics)" | tail -5)
if [ -n "$errs" ]; then wn "Convoy warnings:"; echo "$errs" | sed 's/^/        /'; else ok "no Convoy warnings"; fi
fixes=$(echo "$appLog" | grep -c "Fix from")
if [ "$fixes" -gt 0 ]; then ok "GPS: $fixes fixes in 25 s"; else wn "no GPS fix in 25 s (emulator without a location set, or no permission)"; fi
echo "$appLog" | grep ConvoyPerf | tail -5 | sed 's/^/        perf /'

a exec-out screencap -p > "$SHOT" 2>/dev/null && echo "screenshot: $SHOT"
echo; echo "result: $pass pass · $warn warn · $fail fail"
echo; echo "---- Convoy log (last 60 lines) ----"; echo "$appLog" | grep -v "Fix from" | tail -60
} 2>&1 | tee "$OUT"
echo "report: $OUT"
