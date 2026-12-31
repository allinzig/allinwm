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
if ! command -v xdpyinfo >/dev/null 2>&1; then
  echo "FAIL: xdpyinfo not found. Install x11-utils/xdpyinfo, then rerun." >&2
  exit 1
fi

echo "== build =="
zig build

echo "== start Xephyr $DISPLAY_NUM =="
Xephyr "$DISPLAY_NUM" -screen 1280x720 &
XEPHYR_PID=$!
cleanup() {
  for p in "${WM_PID:-}" "${COMP_PID:-}" "$XEPHYR_PID"; do
    if [ -n "$p" ]; then
      kill "$p" 2>/dev/null || true
    fi
  done
}
on_signal() {
  trap - EXIT INT TERM
  cleanup
  exit "$1"
}
trap cleanup EXIT
trap 'on_signal 130' INT
trap 'on_signal 143' TERM

ready=0
for i in $(seq 1 100); do
  if xdpyinfo -display "$DISPLAY_NUM" >/dev/null 2>&1; then
    ready=1
    break
  fi
  if ! kill -0 "$XEPHYR_PID" 2>/dev/null; then
    break
  fi
  sleep 0.05
done
if [ "$ready" -ne 1 ] || ! kill -0 "$XEPHYR_PID" 2>/dev/null; then
  echo "FAIL: Xephyr failed to start on $DISPLAY_NUM (is the display already in use?)." >&2
  exit 1
fi

echo "== start wm =="
DISPLAY="$DISPLAY_NUM" ./zig-out/bin/allinwm --replace &
WM_PID=$!
wm_ready=0
for i in $(seq 1 100); do
  if ! kill -0 "$WM_PID" 2>/dev/null; then
    break
  fi
  if ! command -v xprop >/dev/null 2>&1; then
    sleep 0.2
    wm_ready=1
    break
  fi
  if xprop -display "$DISPLAY_NUM" -root _NET_SUPPORTING_WM_CHECK 2>/dev/null | grep -q 'window id'; then
    wm_ready=1
    break
  fi
  sleep 0.05
done
if [ "$wm_ready" -ne 1 ] || ! kill -0 "$WM_PID" 2>/dev/null; then
  echo "FAIL: wm did not become ready on $DISPLAY_NUM." >&2
  exit 1
fi

echo "== start compositor (optional, may fallback without DRI3) =="
DISPLAY="$DISPLAY_NUM" ./zig-out/bin/allinwm comp --replace &
COMP_PID=$!
sleep 0.2
if ! kill -0 "$COMP_PID" 2>/dev/null; then
  echo "FAIL: compositor exited during startup on $DISPLAY_NUM." >&2
  exit 1
fi

echo ""
echo "PASS: trial session running on $DISPLAY_NUM"
echo "Open a client with:"
echo "  DISPLAY=$DISPLAY_NUM xterm"
echo "Press Ctrl+C here to stop."
set +e
wait "$WM_PID"
rc=$?
set -e
if [ "$rc" -ne 0 ]; then
  echo "FAIL: wm exited with status $rc" >&2
  exit "$rc"
fi
