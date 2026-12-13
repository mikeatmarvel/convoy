#!/usr/bin/env bash
# Capture Play Store screenshots of the Convoy car app from a running Android Automotive emulator.
#
# Google asks for at least two landscape (1024x768) and two portrait (800x1280) car screenshots,
# taken on a generic system image with no carmaker branding. Use the "Automotive (1024p landscape)"
# and "Automotive Portrait" emulator profiles; the Polestar image shows Polestar's own system UI.
#
# Usage: tools/capture-car-screenshots.sh landscape|portrait [name]
#   Open the screen you want in Convoy on the emulator, then run this. Repeat per screen.
set -euo pipefail
shape="${1:?landscape or portrait}"
name="${2:-shot-$(date +%H%M%S)}"
case "$shape" in
  landscape) size="1024x768" ;;
  portrait)  size="800x1280" ;;
  *) echo "first argument must be landscape or portrait" >&2; exit 1 ;;
esac
out="store/car-screenshots/captured/$shape"
mkdir -p "$out"
raw="$out/$name-raw.png"
adb exec-out screencap -p > "$raw"
# Resize to exactly what Play asks for (fills the frame, then crops any extra edge).
if command -v magick >/dev/null; then
  magick "$raw" -resize "${size}^" -gravity center -extent "$size" -alpha off "$out/$name.png"
else
  w=${size%x*}; h=${size#*x}
  sips -z "$h" "$w" "$raw" --out "$out/$name.png" >/dev/null
fi
rm "$raw"
echo "Saved $out/$name.png ($size)"
