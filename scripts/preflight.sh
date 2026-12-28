#!/usr/bin/env bash
set -euo pipefail

missing=0
check_cmd() {
  if ! command -v "$1" >/dev/null 2>&1; then
    echo "MISSING: $1  ($2)"
    missing=1
  else
    echo "ok: $1"
  fi
}

check_lib() {
  # $1 pkg-config name, $2 human hint
  if command -v pkg-config >/dev/null 2>&1; then
    if pkg-config --exists "$1" 2>/dev/null; then
      echo "ok: lib $1"
    else
      echo "MISSING: lib $1  ($2)"
      missing=1
    fi
  else
    echo "note: pkg-config not found; cannot verify $1 ($2)"
  fi
}

echo "== allinwm preflight =="
echo "-- tools --"
check_cmd zig "build toolchain (pinned by build.zig.zon)"
check_cmd gcc "linker workaround used by build.zig"
check_cmd pkg-config "library checks"

echo "-- x11/compositor libs (dev) --"
for lib in xcb xcb-keysyms xcb-randr xcb-xinput xcb-composite xcb-damage xcb-xfixes xcb-render xcb-shape xcb-dri3 xcb-present xkbcommon xkbcommon-x11 egl glesv2 gbm libdrm; do
  check_lib "$lib" "install dev package for $lib"
done

echo "-- optional runtime --"
if command -v Xephyr >/dev/null 2>&1; then echo "ok: Xephyr (test sessions)"; else echo "note: Xephyr not found (optional, for safe test session)"; fi
if command -v xterm >/dev/null 2>&1; then echo "ok: xterm (default Mod4+Return terminal)"; else echo "note: xterm not found (set terminal= in config)"; fi

if [ "$missing" -ne 0 ]; then
  echo ""
  echo "Preflight failed. Install missing items, then rerun: ./scripts/preflight.sh"
  exit 1
fi
echo ""
echo "Preflight OK."
