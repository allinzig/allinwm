#!/usr/bin/env bash
set -euo pipefail

# Xephyr needs a valid host X auth cookie; prefer working XAUTHORITY.
if [ -n "${DISPLAY:-}" ] && ! xdpyinfo -display "${DISPLAY}" >/dev/null 2>&1; then
  if [ -f "${HOME:-}/.Xauthority" ] && XAUTHORITY="${HOME}/.Xauthority" xdpyinfo -display "${DISPLAY}" >/dev/null 2>&1; then
    export XAUTHORITY="${HOME}/.Xauthority"
  fi
fi

ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"

echo "== zig build =="
zig build

echo "== zig build test =="
zig build test

echo "== cli routing =="
bash tests/cli-routing.sh

echo "== xephyr suites =="
bash tests/xephyr/run.sh

echo "CI-LOCAL: PASS"
