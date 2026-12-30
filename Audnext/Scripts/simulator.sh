#!/bin/bash
# Build a separate simulator target configuration using only an in-memory
# example library. Never use this output for packaging.
set -euo pipefail
cd "$(dirname "$0")/../.."
work="$(mktemp -d "${TMPDIR:-/tmp}/audnext-sim.XXXXXXXX")"
out="$PWD/Audnext/build/screens"
capture="${AUDNEXT_CAPTURE:-true}"
if [[ "$capture" == true ]]; then mkdir -p "$out"; fi
sim_arch="$(uname -m)"
case "$sim_arch" in
  arm64|x86_64) ;;
  *) echo "Unsupported simulator host: $sim_arch" >&2; exit 1 ;;
esac
xcrun simctl list devices available -j > "$work/devices.json"
xcrun simctl list runtimes
# Keep the here-document out of command substitution. macOS ships Bash
# 3.2, which can parse quotes in the embedded Python as shell syntax.
python3 - "$work" "$(xcrun --sdk iphonesimulator --show-sdk-version)" <<'PY'
from pathlib import Path
import json,os,sys
root = Path(sys.argv[1])
sdk = ".iOS-" + sys.argv[2].replace(".", "-")
devices = json.loads((root / "devices.json").read_text())["devices"]
phones = [(runtime,d) for runtime,group in devices.items() if ".iOS-" in runtime
          for d in group if d["name"].startswith("iPhone") and d["isAvailable"]]
if not phones:
    raise SystemExit("iOS simulator runtime unavailable")
requested = os.environ.get("AUDNEXT_SIMULATOR")
if requested:
    selected = [(r,d) for r,d in phones if d["udid"] == requested]
    if len(selected) != 1:
        raise SystemExit("Requested iPhone simulator unavailable")
    runtime,primary = selected[0]
    print("Selected runtime", runtime, primary["name"])
    (root / "primary").write_text(primary["udid"])
    (root / "small").write_text("")
    sys.exit(0)
for name in ("iPhone 17", "iPhone 16", "iPhone 16 Pro", "iPhone 15"):
    preferred = [v for v in phones if v[1]["name"] == name]
    if preferred:
        phones = preferred
        break
runtime,primary = ([v for v in phones if v[0].endswith(sdk)] or phones)[-1]
print("Primary runtime",runtime,primary["name"])
(root / "primary").write_text(primary["udid"])
choices = [(runtime,d["udid"]) for runtime,group in devices.items() if ".iOS-" in runtime for d in group
           if d["name"].startswith("iPhone SE") and d["isAvailable"] and d["state"] == "Shutdown"
           and d["udid"] != primary["udid"]]
small = ""
if choices:
    older = [v for v in choices if ".iOS-18-" in v[0] or ".iOS-17-" in v[0]]
    version,small = sorted(older or choices)[-1]
    print("Small screen runtime",version)
(root / "small").write_text(small)
PY
device="$(cat "$work/primary")"
small="$(cat "$work/small")"
booted=false
smallBooted=false
if xcrun simctl boot "$device"; then booted=true; fi
cleanup() {
  if [[ "$booted" = true ]]; then
    xcrun simctl status_bar "$device" clear || true
    xcrun simctl shutdown "$device" || true
  fi
  if [[ "$smallBooted" = true ]]; then
    xcrun simctl status_bar "$small" clear || true
    xcrun simctl shutdown "$small" || true
  fi
  rm -rf "$work"
}
trap cleanup EXIT
xcodebuild -quiet -workspace Audnext.xcworkspace -scheme Audnext \
  -configuration Debug -sdk iphonesimulator -destination "platform=iOS Simulator,id=$device,arch=$sim_arch" \
  -derivedDataPath "$work/DerivedData" CODE_SIGN_IDENTITY="-" \
  AUDNEXT_BUNDLE_ID=com.audnext.preview \
  SWIFT_ACTIVE_COMPILATION_CONDITIONS="DEBUG AUDNEXT_SCREENSHOTS" build-for-testing
app="$work/DerivedData/Build/Products/Debug-iphonesimulator/Audnext.app"
plans=("$work"/DerivedData/Build/Products/*.xctestrun)
[[ ${#plans[@]} -eq 1 && -s "${plans[0]}" ]]
xcrun simctl bootstatus "$device" -b
xcrun simctl install "$device" "$app"
xcrun simctl status_bar "$device" override --time "9:41" --batteryState charged --batteryLevel 100 --wifiBars 3 || true
# Check actual AVQueuePlayer behavior separately from the layout fixtures.
check_audio() {
  local target="$1" data report i
  data="$(xcrun simctl get_app_container "$target" com.audnext.preview data)"
  report="$data/tmp/audnext-media-check.txt"
  rm -f "$report"
  SIMCTL_CHILD_AUDNEXT_SCREEN=audio xcrun simctl launch --terminate-running-process "$target" com.audnext.preview
  for ((i=0; i<75; i++)); do
    [[ -s "$report" ]] && break
    sleep 1
  done
  [[ -s "$report" ]] || { echo "No simulator media report"; exit 1; }
  cat "$report"
  echo
  grep -qx 'PASS' "$report"
  xcrun simctl terminate "$target" com.audnext.preview
}
check_audio "$device"

check_interactions() {
  local target="$1" bundle="$work/$1.xcresult" status=0 log="$work/ui-$1.log"
  xcodebuild test-without-building -xctestrun "${plans[0]}" \
    -destination "platform=iOS Simulator,id=$target,arch=$sim_arch" \
    -parallel-testing-enabled NO -resultBundlePath "$bundle" >"$log" 2>&1 || status=$?
  if [[ "$status" != 0 ]]; then
    grep -E 'Test Case |: error:|XCTAssert|Asynchronous wait' "$log" || true
    tail -120 "$log"
    # The app has already exited. Use the state seen by XCTest, not a
    # screenshot of the simulator's home screen. Only export sample images.
    if [[ "$capture" == true && -d "$bundle" ]]; then
      local attachments="$work/failures-$target" file n=0
      xcrun xcresulttool export attachments --path "$bundle" --output-path "$attachments" --only-failures || true
      for file in "$attachments"/*; do
        case "$file" in
          *.png|*.jpg|*.jpeg|*.heic)
            n=$((n + 1))
            sips -s format png "$file" --out "$out/failed-interactions-$target-$n.png" || true
            ;;
        esac
      done
    fi
  fi
  xcrun xcresulttool get test-results summary --path "$bundle" > "$work/results.json"
  python3 - "$work/results.json" <<'PY'
import json, sys
summary = json.load(open(sys.argv[1]))
for failure in summary.get("testFailures", []):
    print(failure.get("testName"), failure.get("failureText", "")[:600])
count = summary["totalTestCount"]
if summary["result"] != "Passed" or count < 4 or count != summary["passedTests"]:
    raise SystemExit("Incomplete simulator interaction checks")
print("Reader interactions passed:", count)
PY
  return "$status"
}
check_interactions "$device"

capture_layouts() {
  local target="$1" prefix="$2" screen name data marker attempt deadline
  shift 2
  data="$(xcrun simctl get_app_container "$target" com.audnext.preview data)"
  marker="$data/tmp/audnext-preview-ready.txt"
  local files=()
  for screen in "$@"; do
    name="$prefix$screen"
    # A cold simulator can stall during launch. Retry only the missing
    # preview, keeping the exact marker and distinct-image checks below.
    for attempt in 1 2; do
      rm -f "$marker"
      SIMCTL_CHILD_AUDNEXT_SCREEN="$screen" xcrun simctl launch --terminate-running-process "$target" com.audnext.preview \
        -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN
      deadline=$((SECONDS + 75))
      while [[ ! -s "$marker" && $SECONDS -lt $deadline ]]; do
        sleep 0.3
      done
      [[ -s "$marker" ]] && break
      if [[ "$attempt" == 1 ]]; then
        echo "Preview $name did not signal readiness. Relaunching once."
        xcrun simctl terminate "$target" com.audnext.preview || true
      fi
    done
    [[ -s "$marker" && "$(cat "$marker")" == "$screen" ]] || {
      echo "No rendered preview for $name"
      xcrun simctl io "$target" screenshot "$out/failed-$name.png" || true
      exit 1
    }
    xcrun simctl io "$target" screenshot "$out/$name.png"
    files+=("$name")
    xcrun simctl terminate "$target" com.audnext.preview
  done
  python3 - "$out" "${files[@]}" <<'PY'
from pathlib import Path
import sys,hashlib
files = [Path(sys.argv[1]) / (mode + ".png") for mode in sys.argv[2:]]
if len({hashlib.sha256(f.read_bytes()).digest() for f in files}) != len(files):
    raise SystemExit("Unexpected duplicate or missing previews")
PY
}

if [[ "$capture" == true ]]; then
  screens=(home long-home mini dots waves classic discover search book notes related intro cached-album cached-search large-book preparing player night black solid effects repeat profile login speed sleep journal chapters captions preferences playback-options tools network security reminders history finished-history about update membership renewal recovery connection marks downloads choose-download review-tracks local-directory local-album undo offline-shelf cached-shelf review inspect storage queue favorite-queue favorite-player skip export large large-home large-downloads large-choose-download wide)
  capture_layouts "$device" "" "${screens[@]}"
fi

if [[ -n "$small" ]]; then
  if [[ "$booted" = true ]]; then
    xcrun simctl status_bar "$device" clear
    xcrun simctl shutdown "$device"
    booted=false
  fi
  xcrun simctl boot "$small"
  smallBooted=true
  xcrun simctl bootstatus "$small" -b
  xcrun simctl install "$small" "$app"
  xcrun simctl status_bar "$small" override --time "9:41" --batteryState charged --batteryLevel 100 --wifiBars 3 || true
  check_audio "$small"
  check_interactions "$small"
  if [[ "$capture" == true ]]; then
    capture_layouts "$small" "small-" home long-home mini book cached-album cached-shelf preparing player favorite-player favorite-queue history sleep search journal login renewal recovery wide preferences choose-download downloads update
  fi
fi
