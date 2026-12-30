#!/usr/bin/env bash
set -euo pipefail

DISPLAY_NUM="${1:-:1}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

if ! command -v Xephyr >/dev/null 2>&1; then
  echo "FAIL: Xephyr not found. Install Xephyr/xserver-xephyr, then rerun." >&2
  exit 1
fi
if ! command -v zig >/dev/null 2>&1; then
  echo "FAIL: zig not found. Run ./scripts/preflight.sh for full checks." >&2
  exit 1
fi

echo "== build =="
zig build

echo "== start Xephyr $DISPLAY_NUM =="
Xephyr "$DISPLAY_NUM" -screen 1280x720 &
XEPHYR_PID=$!
cleanup() { kill "${COMP_PID:-}" "${WM_PID:-}" "$XEPHYR_PID" 2>/dev/null || true; }
trap cleanup EXIT INT TERM
sleep 0.5
if ! kill -0 "$XEPHYR_PID" 2>/dev/null; then
  echo "FAIL: Xephyr failed to start on $DISPLAY_NUM (is the display already in use?)." >&2
  exit 1
fi

echo "== start wm =="
DISPLAY="$DISPLAY_NUM" ./zig-out/bin/allinwm --replace &
WM_PID=$!
sleep 0.2

echo "== start compositor (optional, may fallback without DRI3) =="
DISPLAY="$DISPLAY_NUM" ./zig-out/bin/allinwm comp --replace &
COMP_PID=$!

echo ""
echo "PASS: trial session running on $DISPLAY_NUM"
echo "Open a client with:"
echo "  DISPLAY=$DISPLAY_NUM xterm"
echo "Press Ctrl+C here to stop."
wait $WM_PID
