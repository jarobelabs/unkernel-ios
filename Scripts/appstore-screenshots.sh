#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Captures the App Store screenshots: iPhone 6.9" (1320x2868) and iPad 13"
# (2064x2752) from fresh simulators on an iOS 27 runtime.
#
#   Scripts/appstore-screenshots.sh [--device iphone|ipad|all] [--scenes 1,2,...]
#                                   [--out DIR] [--manual 09] [--keep-sim]
#
# The UI test UnkernelUITests/AppStoreScreenshots drives the app through each
# scene and writes <tmp>/NN-name.ready; this script then takes the PNG with
# `xcrun simctl io <udid> screenshot` (so the status bar override applies) and
# writes NN-name.done. A scene the test cannot reach writes NN-name.skip.
#
# Output: <out>/iphone-6.9/NN-name.png and <out>/ipad-13/NN-name.png
# (default out: appstore-screenshots/, gitignored).
#
# Needs Xcode 27+ with an iOS 27 simulator runtime (the guest needs JSPI),
# xcodegen, and the network once for Scripts/fetch-distros.sh and for scenes
# 3-4 (packages come from Debian's mirrors inside the guest).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

DEVICE="all"
SCENES="1,2,3,4,5,6,7,8,9"
OUT="appstore-screenshots"
KEEP_SIM=0
MANUAL=""

usage() {
  sed -n '2,18p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

die() {
  echo "error: $*" >&2
  exit 1
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --device) DEVICE="${2:?--device needs a value}"; shift 2 ;;
    --scenes) SCENES="${2:?--scenes needs a value}"; shift 2 ;;
    --out) OUT="${2:?--out needs a value}"; shift 2 ;;
    --manual) MANUAL="${2:?--manual needs a scene number}"; shift 2 ;;
    --keep-sim) KEEP_SIM=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; die "unknown argument: $1" ;;
  esac
done

case "$DEVICE" in
  iphone) DEVICES=(iphone) ;;
  ipad) DEVICES=(ipad) ;;
  all) DEVICES=(iphone ipad) ;;
  *) die "--device must be iphone, ipad or all" ;;
esac

# Normalise "1, 2,09" to "1,2,9" for the test and validate the numbers.
SCENE_LIST=()
IFS=',' read -r -a raw_scenes <<<"$SCENES"
for s in "${raw_scenes[@]}"; do
  s="${s//[[:space:]]/}"
  [[ "$s" =~ ^0*[1-9]$ ]] || die "--scenes: '$s' is not a scene 1-9"
  SCENE_LIST+=("$((10#$s))")
done
SCENES="$(IFS=','; echo "${SCENE_LIST[*]}")"
if [[ -n "$MANUAL" ]]; then
  [[ "$MANUAL" =~ ^0*9$ ]] || die "--manual: only scene 09 (iPad Split View) is manual"
  MANUAL="09"
fi

# --- Preflight: nothing is created or downloaded unless all of this passes ---

command -v xcodebuild >/dev/null || die "xcodebuild not found; install Xcode 27 or later"
command -v xcodegen >/dev/null || die "xcodegen not found (brew install xcodegen)"
XCODE_VERSION="$(xcodebuild -version | awk 'NR == 1 { print $2 }')"
XCODE_MAJOR="${XCODE_VERSION%%.*}"
if ! [[ "$XCODE_MAJOR" =~ ^[0-9]+$ ]] || (( XCODE_MAJOR < 27 )); then
  die "Xcode ${XCODE_VERSION:-?} is selected; screenshots need Xcode 27 or later with an iOS 27 simulator runtime (the guest needs JSPI, which earlier simulators lack). Install it and select it with xcode-select."
fi

RUNTIME="$(xcrun simctl list runtimes --json | python3 -I -c '
import json
import sys

runtimes = [
    r
    for r in json.load(sys.stdin)["runtimes"]
    if r.get("isAvailable") and r.get("platform") == "iOS"
    and int(r["version"].split(".")[0]) >= 27
]
if runtimes:
    newest = max(runtimes, key=lambda r: [int(p) for p in r["version"].split(".")])
    print(newest["identifier"])
')"
[[ -n "$RUNTIME" ]] || die "no iOS 27 simulator runtime is installed (Xcode > Settings > Components)"

# Prints the identifier of the first device type that exists: the preferred
# identifier, else the first matching name.
device_type() {
  xcrun simctl list devicetypes --json | python3 -I -c '
import json
import sys

wanted = sys.argv[1:]
types = json.load(sys.stdin)["devicetypes"]
by_id = {t["identifier"]: t["identifier"] for t in types}
by_name = {t["name"]: t["identifier"] for t in types}
for w in wanted:
    if w in by_id:
        print(by_id[w])
        break
    if w in by_name:
        print(by_name[w])
        break
' "$@"
}

# Per device: output folder and expected portrait PNG size (App Store 6.9" / 13").
# Functions, not associative arrays: macOS ships bash 3.2.
dir_for() { case "$1" in iphone) echo "iphone-6.9" ;; ipad) echo "ipad-13" ;; esac; }
size_for() { case "$1" in iphone) echo "1320x2868" ;; ipad) echo "2064x2752" ;; esac; }
type_for() {
  case "$1" in
    iphone) device_type com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro-Max "iPhone 17 Pro Max" "iPhone 16 Pro Max" ;;
    ipad) device_type com.apple.CoreSimulator.SimDeviceType.iPad-Pro-13-inch-M5 "iPad Pro 13-inch (M5)" "iPad Pro 13-inch (M4)" ;;
  esac
}
# Resolved up front, index-matched with DEVICES.
TYPES=()
for d in "${DEVICES[@]}"; do
  t="$(type_for "$d")"
  [[ -n "$t" ]] || die "no $d device type for the App Store size is available in this Xcode"
  TYPES+=("$t")
done

# --- Cleanup: always clear the status bar and delete our simulators ---

SIMS=()
XCB_PID=""
WORK="$(mktemp -d "${TMPDIR:-/tmp}/unkernel-shots.XXXXXX")"
cleanup() {
  local status=$?
  if [[ -n "$XCB_PID" ]] && kill -0 "$XCB_PID" 2>/dev/null; then
    kill "$XCB_PID" 2>/dev/null || true
    wait "$XCB_PID" 2>/dev/null || true
  fi
  for udid in "${SIMS[@]+"${SIMS[@]}"}"; do
    xcrun simctl status_bar "$udid" clear >/dev/null 2>&1 || true
    if (( KEEP_SIM )); then
      echo "kept simulator $udid"
    else
      xcrun simctl shutdown "$udid" >/dev/null 2>&1 || true
      xcrun simctl delete "$udid" >/dev/null 2>&1 || true
    fi
  done
  rm -rf "$WORK"
  exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

echo "Xcode $XCODE_VERSION, runtime $RUNTIME, scenes $SCENES"
Scripts/fetch-distros.sh
xcodegen generate

# Builds once for all devices; each test run below reuses it.
DERIVED="$ROOT/.build-screenshots"

# --- One device ---

# Answers the test's .ready / .skip markers in $1 until xcodebuild ($XCB_PID) exits.
serve_markers() {
  local shots="$1" udid="$2" dest="$3"
  local marker base
  while :; do
    local running=0
    kill -0 "$XCB_PID" 2>/dev/null && running=1
    for marker in "$shots"/*.ready "$shots"/*.skip; do
      [[ -e "$marker" ]] || continue
      base="$(basename "$marker")"
      case "$base" in
        *.ready)
          base="${base%.ready}"
          if [[ -n "$MANUAL" && "$base" == "$MANUAL"-* ]]; then
            echo
            echo ">>> $base: put the simulator in Split View by hand (drag another app"
            echo ">>> from the Dock to the side of Unkernel), then press Enter."
            read -r _ </dev/tty
          fi
          xcrun simctl io "$udid" screenshot --type=png "$dest/$base.png" >/dev/null
          echo "shot $dest/$base.png"
          mv "$marker" "$shots/$base.taken"
          : >"$shots/$base.done"
          ;;
        *.skip)
          echo "skipped ${base%.skip}: $(cat "$marker")"
          mv "$marker" "$marker.logged"
          ;;
      esac
    done
    (( running )) || break
    sleep 0.3
  done
}

capture() {
  local d="$1" type="$2"
  local dest
  dest="$OUT/$(dir_for "$d")"
  local shots="$WORK/$d"
  mkdir -p "$dest" "$shots"

  local udid
  udid="$(xcrun simctl create "Unkernel Screenshots $d $$" "$type" "$RUNTIME")"
  SIMS+=("$udid")
  echo "== $d: simulator $udid ($type)"
  xcrun simctl bootstatus "$udid" -b >/dev/null
  xcrun simctl status_bar "$udid" override \
    --time 9:41 \
    --batteryState charged --batteryLevel 100 \
    --cellularMode active --cellularBars 4 \
    --wifiMode active --wifiBars 3 \
    --dataNetwork wifi \
    --operatorName ""

  local timeout=60
  [[ -n "$MANUAL" ]] && timeout=1800
  TEST_RUNNER_UK_SHOT_DIR="$shots" \
  TEST_RUNNER_UK_SCENES="$SCENES" \
  TEST_RUNNER_UK_SHOT_TIMEOUT="$timeout" \
    xcodebuild test \
      -project Unkernel.xcodeproj \
      -scheme Unkernel \
      -destination "platform=iOS Simulator,id=$udid" \
      -derivedDataPath "$DERIVED" \
      -only-testing:UnkernelUITests/AppStoreScreenshots \
      -parallel-testing-enabled NO \
      CODE_SIGNING_ALLOWED=NO >"$WORK/xcodebuild-$d.log" 2>&1 &
  XCB_PID=$!
  serve_markers "$shots" "$udid" "$dest"
  local status=0
  wait "$XCB_PID" || status=$?
  XCB_PID=""
  if (( status != 0 )); then
    cp "$WORK/xcodebuild-$d.log" "$OUT/xcodebuild-$d.log"
    tail -n 40 "$OUT/xcodebuild-$d.log" >&2
    die "$d: the screenshot test failed (exit $status); full log in $OUT/xcodebuild-$d.log"
  fi
}

# PNG sizes App Store Connect accepts for this device (portrait or landscape).
check_sizes() {
  local d="$1" png w h dest want
  dest="$OUT/$(dir_for "$d")"
  want="$(size_for "$d")"
  local pw="${want%x*}" ph="${want#*x}" bad=0 count=0
  for png in "$dest"/*.png; do
    [[ -e "$png" ]] || continue
    count=$((count + 1))
    w="$(sips -g pixelWidth "$png" | awk '/pixelWidth/ { print $2 }')"
    h="$(sips -g pixelHeight "$png" | awk '/pixelHeight/ { print $2 }')"
    if [[ "${w}x${h}" == "$pw"x"$ph" || ( "$d" == ipad && "${w}x${h}" == "$ph"x"$pw" ) ]]; then
      echo "ok  ${w}x${h}  $png"
    else
      echo "BAD ${w}x${h}  $png (want $want)" >&2
      bad=1
    fi
  done
  (( count > 0 )) || { echo "warning: no screenshots for $d" >&2; }
  return "$bad"
}

for i in "${!DEVICES[@]}"; do
  capture "${DEVICES[$i]}" "${TYPES[$i]}"
done

failed=0
for d in "${DEVICES[@]}"; do
  check_sizes "$d" || failed=1
done
(( failed == 0 )) || die "some screenshots have the wrong size for App Store Connect"
echo "Done: $OUT/"
