#!/bin/bash
# Build a separate simulator target configuration using only an in-memory
# example library. Never use this output for packaging.
set -euo pipefail
cd "$(dirname "$0")/../.."
work="$(mktemp -d "${TMPDIR:-/tmp}/audnext-sim.XXXXXXXX")"
out="$PWD/Audnext/build/screens"
mkdir -p "$out"
xcrun simctl list devices available -j > "$work/devices.json"
device="$(python3 - "$work/devices.json" <<'PY'
import json,sys
devices = json.load(open(sys.argv[1]))["devices"]
phones = [d for name,group in devices.items() if ".iOS-" in name for d in group if d["name"].startswith("iPhone") and d["isAvailable"]]
for name in ("iPhone 17", "iPhone 16", "iPhone 16 Pro", "iPhone 15"):
    preferred = [p for p in phones if p["name"] == name]
    if preferred:
        phones = preferred
        break
if not phones: raise SystemExit("iOS simulator runtime unavailable")
print(phones[-1]["udid"])
PY
)"
booted=false
if xcrun simctl boot "$device"; then booted=true; fi
cleanup() {
  xcrun simctl status_bar "$device" clear || true
  if [[ "$booted" = true ]]; then xcrun simctl shutdown "$device" || true; fi
  rm -rf "$work"
}
trap cleanup EXIT
xcodebuild -quiet -workspace Audnext.xcworkspace -scheme Audnext \
  -configuration Debug -sdk iphonesimulator -destination "platform=iOS Simulator,id=$device,arch=arm64" \
  -derivedDataPath "$work/DerivedData" CODE_SIGN_IDENTITY="-" \
  PRODUCT_BUNDLE_IDENTIFIER=com.audnext.preview \
  SWIFT_ACTIVE_COMPILATION_CONDITIONS="DEBUG AUDNEXT_SCREENSHOTS" build
app="$work/DerivedData/Build/Products/Debug-iphonesimulator/Audnext.app"
xcrun simctl bootstatus "$device" -b
xcrun simctl install "$device" "$app"
xcrun simctl status_bar "$device" override --time "9:41" --batteryState charged --batteryLevel 100 --wifiBars 3 || true
screens=(home discover search book notes related intro player night effects repeat profile login)
for screen in "${screens[@]}"; do
  SIMCTL_CHILD_AUDNEXT_SCREEN="$screen" xcrun simctl launch --terminate-running-process "$device" com.audnext.preview \
    -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN
  if [[ "$screen" == "home" ]]; then sleep 12; else sleep 5; fi
  xcrun simctl io "$device" screenshot "$out/$screen.png"
  xcrun simctl terminate "$device" com.audnext.preview
done
python3 - "$out" "${screens[@]}" <<'PY'
from pathlib import Path
import sys,hashlib
files = [Path(sys.argv[1]) / (mode + ".png") for mode in sys.argv[2:]]
if len({hashlib.sha256(f.read_bytes()).digest() for f in files}) != len(files):
    raise SystemExit("Unexpected duplicate or missing previews")
PY

# Check actual AVQueuePlayer behavior separately from the layout fixtures.
data="$(xcrun simctl get_app_container "$device" com.audnext.preview data)"
report="$data/tmp/audnext-media-check.txt"
rm -f "$report"
SIMCTL_CHILD_AUDNEXT_SCREEN=audio xcrun simctl launch --terminate-running-process "$device" com.audnext.preview
for ((i=0; i<75; i++)); do
  [[ -s "$report" ]] && break
  sleep 1
done
[[ -s "$report" ]] || { echo "No simulator media report"; exit 1; }
cat "$report"
echo
grep -qx 'PASS' "$report"
xcrun simctl terminate "$device" com.audnext.preview
