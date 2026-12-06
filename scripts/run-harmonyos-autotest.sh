#!/usr/bin/env bash
set -euo pipefail

# Reusable end-to-end HarmonyOS automated test runner across PC (2in1), Tablet, and Phone emulators.
# Usage:
#   ./scripts/run-harmonyos-autotest.sh                        # tests all 3: XboxpadPC XboxpadTablet XboxpadPhone
#   ./scripts/run-harmonyos-autotest.sh XboxpadPC XboxpadTablet # tests selected emulator(s)

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
EMU="/Applications/DevEco-Studio.app/Contents/tools/emulator/Emulator"
HDC="/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/toolchains/hdc"
HAP="${HAP_PATH:-$ROOT_DIR/build-artifacts/harmonyos-v1.0.53/Xboxpad-1.0.53-unsigned.hap}"
OUT_DIR="${OUT_DIR:-/tmp/xboxpad-harmonyos-autotest}"

if [ ! -f "$HAP" ]; then
  HAP="$ROOT_DIR/HarmonyOS/entry/build/default/outputs/default/entry-default-unsigned.hap"
fi
if [ ! -f "$HAP" ]; then
  echo "ERROR: HAP not found at $HAP"
  exit 1
fi

if [ "$#" -gt 0 ]; then
  EMULATORS=("$@")
else
  EMULATORS=("XboxpadPC" "XboxpadTablet" "XboxpadPhone")
fi

mkdir -p "$OUT_DIR"
ACTIVE_EMU=""

cleanup() {
  if [ -n "$ACTIVE_EMU" ]; then
    "$EMU" -stop "$ACTIVE_EMU" >/dev/null 2>&1 || true
    ACTIVE_EMU=""
  fi
  "$HDC" kill >/dev/null 2>&1 || true
}
trap cleanup EXIT

TOTAL_DEVICES=0
PASSED_DEVICES=0

for NAME in "${EMULATORS[@]}"; do
  TOTAL_DEVICES=$((TOTAL_DEVICES + 1))
  DEV_DIR="$OUT_DIR/$NAME"
  rm -rf "$DEV_DIR"
  mkdir -p "$DEV_DIR"

  echo ""
  echo "=================================================================="
  echo "  Automated Test Target: $NAME"
  echo "=================================================================="

  "$HDC" kill >/dev/null 2>&1 || true
  ACTIVE_EMU="$NAME"
  "$EMU" -start "$NAME" -bootMode coldboot -noWindow > "$DEV_DIR/emu.log" 2>&1 &
  sleep 4

  TARGET=""
  for i in $(seq 1 120); do
    OUT=$("$HDC" list targets 2>/dev/null | tr -d '\r' | grep -v '^\[Empty\]' | grep -v '^$' | head -n 1 || true)
    if [ -n "$OUT" ]; then
      TARGET="$OUT"
      break
    fi
    if [ $((i % 10)) -eq 0 ]; then
      echo "[$NAME] waiting for HDC... $((i * 2))s"
      "$HDC" tconn 127.0.0.1:5555 >/dev/null 2>&1 || true
    fi
    sleep 2
  done

  if [ -z "$TARGET" ]; then
    echo "FAIL [$NAME]: emulator failed to attach to HDC"
    cat "$DEV_DIR/emu.log" || true
    "$EMU" -stop "$NAME" >/dev/null 2>&1 || true
    ACTIVE_EMU=""
    continue
  fi

  for i in $(seq 1 50); do
    BOOT=$("$HDC" -t "$TARGET" shell param get bootevent.boot.completed 2>/dev/null | tr -d '\r\n' || true)
    if [ "$BOOT" = "true" ]; then
      break
    fi
    sleep 2
  done
  sleep 5

  echo "[$NAME] HDC target=$TARGET — installing HAP..."
  "$HDC" -t "$TARGET" install -r "$HAP" >/dev/null

  echo "[$NAME] Clearing hilog and launching com.xbox.pad (--pb autotest true)..."
  "$HDC" -t "$TARGET" shell power-shell wakeup >/dev/null 2>&1 || true
  "$HDC" -t "$TARGET" shell power-shell setmode 602 >/dev/null 2>&1 || true
  "$HDC" -t "$TARGET" shell hilog -r >/dev/null 2>&1 || true
  "$HDC" -t "$TARGET" shell hilog -b I -D 0x3211 >/dev/null 2>&1 || true
  "$HDC" -t "$TARGET" shell hilog -b I -D 0x3219 >/dev/null 2>&1 || true
  "$HDC" -t "$TARGET" shell aa force-stop com.xbox.pad >/dev/null 2>&1 || true
  sleep 2

  LAUNCH_OK=0
  for attempt in $(seq 1 8); do
    LAUNCH_OUT=$("$HDC" -t "$TARGET" shell aa start -a EntryAbility -b com.xbox.pad --pb autotest true 2>&1 || true)
    echo "$LAUNCH_OUT"
    if echo "$LAUNCH_OUT" | grep -q "start ability successfully"; then
      LAUNCH_OK=1
      break
    fi
    echo "[$NAME] launch attempt $attempt waiting for screen unlock..."
    "$HDC" -t "$TARGET" shell power-shell wakeup >/dev/null 2>&1 || true
    "$HDC" -t "$TARGET" shell uinput -T -m 600 1200 600 300 200 >/dev/null 2>&1 || true
    sleep 3
  done
  if [ "$LAUNCH_OK" -ne 1 ]; then
    echo "[$NAME] ERROR: failed to launch EntryAbility after retries"
  fi

  # Wait up to 45s for [AUTOTEST_SUMMARY] to appear in hilog
  SUMMARY=""
  for i in $(seq 1 25); do
    sleep 2
    LOGS=$("$HDC" -t "$TARGET" shell hilog -x 2>/dev/null || true)
    SUMMARY=$(printf "%s\n" "$LOGS" | grep "AUTOTEST_SUMMARY" | tail -n 1 || true)
    if [ -n "$SUMMARY" ]; then
      printf "%s\n" "$LOGS" > "$DEV_DIR/hilog_full.txt"
      break
    fi
  done

  if [ -z "$SUMMARY" ]; then
    "$HDC" -t "$TARGET" shell hilog -x > "$DEV_DIR/hilog_full.txt" 2>/dev/null || true
  fi

  echo "--- [$NAME] Structured Test Results ---"
  grep -E "AUTOTEST|SelfTest|HW Probe|CPP_CRASH|JS_ERROR" "$DEV_DIR/hilog_full.txt" || echo "(no autotest lines captured)"

  # Capture live UI screenshot
  "$EMU" -instance "$NAME" -screenshot -screenshotPath "$DEV_DIR" >/dev/null 2>&1 || true
  sleep 2

  # Check app process still alive (zero crash)
  ALIVE=$("$HDC" -t "$TARGET" shell "ps -ef | grep com.xbox.pad | grep -v grep" 2>/dev/null || true)
  CRASHES=$(grep -E "CPP_CRASH|JS_ERROR" "$DEV_DIR/hilog_full.txt" | grep "com.xbox.pad" || true)

  if echo "$SUMMARY" | grep -q "failed=0" && [ -n "$ALIVE" ] && [ -z "$CRASHES" ]; then
    echo ">>> [$NAME] OVERALL: PASS <<<"
    PASSED_DEVICES=$((PASSED_DEVICES + 1))
  else
    ALIVE_N=$(printf "%s" "$ALIVE" | grep -c . || true)
    CRASH_N=$(printf "%s" "$CRASHES" | grep -c . || true)
    echo ">>> [$NAME] OVERALL: FAIL (summary='${SUMMARY}' alive='${ALIVE_N}' crashes='${CRASH_N}') <<<"
  fi

  "$EMU" -stop "$NAME" >/dev/null 2>&1 || true
  ACTIVE_EMU=""
  sleep 2
done

"$HDC" kill >/dev/null 2>&1 || true

echo ""
echo "=================================================================="
echo "  FINAL SUMMARY: $PASSED_DEVICES / $TOTAL_DEVICES emulators PASSED"
echo "=================================================================="
[ "$PASSED_DEVICES" -eq "$TOTAL_DEVICES" ]
