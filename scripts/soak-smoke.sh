#!/usr/bin/env bash
set -euo pipefail

# Xephyr needs a valid host X auth cookie; prefer working XAUTHORITY.
HOST_DISPLAY="${DISPLAY:-:0}"
if ! xdpyinfo -display "${HOST_DISPLAY}" >/dev/null 2>&1; then
  if [ -f "${HOME:-}/.Xauthority" ] && XAUTHORITY="${HOME}/.Xauthority" xdpyinfo -display "${HOST_DISPLAY}" >/dev/null 2>&1; then
    export XAUTHORITY="${HOME}/.Xauthority"
  fi
fi

# Short nested-Xephyr soak smoke: create/destroy many clients and ensure WM stays alive.
# Not a leak profiler; use as a quick stability signal.

ROOT=$(cd "$(dirname "$0")/.." && pwd)
BIN="${ALLINWM_TEST_BIN:-$ROOT/zig-out/bin/allinwm}"
D="${1:-:22}"
N="${N:-30}"
BASE="${TMPDIR:-/tmp}/allinwm-soak-$$"
KEEP_BASE="${KEEP_BASE:-0}"

cleanup() {
  for p in ${PIDS:-} ${WPID:-} ${XPID:-}; do kill "$p" 2>/dev/null || true; done
  wait 2>/dev/null || true
  if [ "${KEEP_BASE:-0}" != "1" ]; then
    rm -rf "$BASE"
  fi
}
trap cleanup EXIT

mkdir -p "$BASE/config/allinwm" "$BASE/bin"
cc -O2 -o "$BASE/bin/xcb_click_client" "$ROOT/tests/xephyr/helpers/xcb_click_client.c" -lxcb >/dev/null

DISPLAY="$HOST_DISPLAY" Xephyr "$D" -screen 1024x768 -ac >"$BASE/xephyr.log" 2>&1 &
XPID=$!
sleep 1
DISPLAY="$D" XDG_CONFIG_HOME="$BASE/config" "$BIN" >"$BASE/wm.log" 2>&1 &
WPID=$!
sleep 1

PIDS=""
for i in $(seq 1 "$N"); do
  DISPLAY="$D" "$BASE/bin/xcb_click_client" "SOAK$i" "$BASE/c$i.log" 100 100 >/dev/null 2>&1 &
  PIDS="$PIDS $!"
done
sleep 2
verify_failed=0
CLIENT_LOGS=$(grep -l '^window=0x' "$BASE"/c*.log 2>/dev/null | wc -l || true)
if [ "${CLIENT_LOGS:-0}" -lt "$N" ]; then
  echo "soak-smoke: FAIL (only ${CLIENT_LOGS:-0}/$N client logs have window ids)" >&2
  verify_failed=1
fi
if command -v xprop >/dev/null 2>&1; then
  MANAGED=$(DISPLAY="$D" xprop -root -notype _NET_CLIENT_LIST 2>/dev/null | grep -o '0x[0-9a-fA-F]*' | wc -l || true)
  if [ "${MANAGED:-0}" -lt "$N" ]; then
    echo "soak-smoke: FAIL (only ${MANAGED:-0}/$N clients in _NET_CLIENT_LIST)" >&2
    verify_failed=1
  fi
fi
if [ "$verify_failed" -ne 0 ]; then
  KEEP_BASE=1
  tail -20 "$BASE/wm.log" >&2 || true
  exit 1
fi
for p in $PIDS; do kill "$p" 2>/dev/null || true; done
sleep 2

if kill -0 "$WPID" 2>/dev/null; then
  echo "soak-smoke: PASS (wm alive after $N clients)"
else
  echo "soak-smoke: FAIL (wm exited)" >&2
  tail -20 "$BASE/wm.log" >&2 || true
  KEEP_BASE=1
  exit 1
fi
