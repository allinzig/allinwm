#!/usr/bin/env bash
set -euo pipefail

fail=0
warn=0

pass() { echo "PASS: $*"; }
warnf() { echo "WARN: $*"; warn=1; }
failf() { echo "FAIL: $*"; fail=1; }

check_cmd() {
  if command -v "$1" >/dev/null 2>&1; then
    pass "$1 ($2)"
  else
    failf "$1 missing ($2)"
  fi
}

check_lib() {
  # $1 pkg-config name, $2 human hint
  if ! command -v pkg-config >/dev/null 2>&1; then
    warnf "pkg-config not found; cannot verify lib $1 ($2)"
    return
  fi
  if pkg-config --exists "$1" 2>/dev/null; then
    pass "lib $1"
  else
    failf "lib $1 missing ($2)"
  fi
}

echo "== AllinWM preflight =="
echo "-- tools --"
check_cmd zig "build toolchain (pinned by build.zig.zon)"
check_cmd gcc "linker workaround used by build.zig"
check_cmd pkg-config "library checks"
check_cmd xdpyinfo "runtime X11 extension probe (also needed by scripts/try-xephyr.sh)"

echo "-- x11/compositor dev libs --"
for lib in xcb xcb-keysyms xcb-randr xcb-xinput xcb-composite xcb-damage xcb-xfixes xcb-render xcb-shape xcb-dri3 xcb-present xkbcommon xkbcommon-x11 egl glesv2 gbm libdrm; do
  check_lib "$lib" "install dev package for $lib"
done

echo "-- X11 extension/runtime readiness (compositor) --"
# Required for compositor: XComposite, XDamage, XFixes, XRender. DRI3/EGL preferred (fallback exists).
if [ -n "${DISPLAY:-}" ] && command -v xdpyinfo >/dev/null 2>&1; then
  exts="$(xdpyinfo 2>/dev/null | awk '
    /^number of extensions:/ { in_ext = 1; next }
    in_ext && /^[[:space:]]+[^[:space:]]/ { print $1; next }
    in_ext { exit }
  ' || true)"
  for ext in Composite DAMAGE XFIXES RENDER DRI3; do
    if printf '%s\n' "$exts" | grep -Fxq "$ext"; then
      pass "X11 extension $ext visible on ${DISPLAY}"
    else
      if [ "$ext" = "DRI3" ]; then
        warnf "X11 extension $ext not visible on ${DISPLAY} (compositor can fall back; software/present path may be limited)"
      else
        failf "X11 extension $ext not visible on ${DISPLAY} (required by compositor)"
      fi
    fi
  done
else
  warnf "DISPLAY/xdpyinfo unavailable; cannot probe runtime X11 extensions (need Composite, DAMAGE, XFIXES, RENDER; DRI3 preferred)"
fi
if command -v pkg-config >/dev/null 2>&1 && pkg-config --exists egl glesv2 2>/dev/null; then
  pass "EGL/GLESv2 dev libraries present"
else
  warnf "EGL/GLESv2 not fully verified (compositor needs EGL + OpenGL ES 2.0 runtime/dev)"
fi

echo "-- session --"
if [ -n "${DISPLAY:-}" ]; then
  pass "DISPLAY=${DISPLAY}"
else
  warnf "DISPLAY is not set (needed for real X11/Xephyr run)"
fi
if [ -n "${XAUTHORITY:-}" ]; then
  pass "XAUTHORITY is set"
elif [ -f "${HOME:-}/.Xauthority" ]; then
  pass "XAUTHORITY unset but ~/.Xauthority exists"
else
  warnf "XAUTHORITY unset and ~/.Xauthority missing (may be fine under some DMs)"
fi
if [ "${XDG_SESSION_TYPE:-}" = "x11" ]; then
  pass "XDG_SESSION_TYPE=x11"
elif [ -n "${XDG_SESSION_TYPE:-}" ]; then
  warnf "XDG_SESSION_TYPE=${XDG_SESSION_TYPE} (allinwm is X11-only)"
fi

echo "-- config/init --"
CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
CFG="$CONFIG_HOME/allinwm/allinwm.toml"
LEGACY="$CONFIG_HOME/allinwm/config"
if [ -f "$CFG" ]; then
  pass "config exists: $CFG"
elif [ -f "$LEGACY" ]; then
  warnf "legacy flat config found at $LEGACY (migrate to $CFG)"
else
  warnf "no config yet ($CFG). Run: ./scripts/config-init.sh"
fi

echo "-- optional runtime --"
if command -v Xephyr >/dev/null 2>&1; then
  pass "Xephyr found (safe nested test session)"
else
  warnf "Xephyr not found (optional, needed for ./scripts/try-xephyr.sh and Xephyr tests)"
fi
if command -v xterm >/dev/null 2>&1; then
  pass "xterm found (default Mod4+Return terminal)"
else
  warnf "xterm not found (set general.terminal in allinwm.toml)"
fi

echo ""
if [ "$fail" -ne 0 ]; then
  echo "Preflight: FAIL ($fail failure(s), $warn warning(s)). Fix failures, then rerun: ./scripts/preflight.sh"
  exit 1
fi
if [ "$warn" -ne 0 ]; then
  echo "Preflight: PASS with warnings ($warn warning(s))."
  exit 0
fi
echo "Preflight: PASS."
