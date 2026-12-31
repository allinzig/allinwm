#!/usr/bin/env bash
# Shared helpers for the allinwm Xephyr regression suites.
set -u

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
BIN="${ALLINWM_TEST_BIN:-$ROOT/zig-out/bin/allinwm}"
if [ ! -x "$BIN" ]; then
  echo "missing executable: $BIN (build with zig build first)" >&2
  exit 1
fi

SUITE="${SUITE:-xephyr}"
BASE="${TMPDIR:-/tmp}/allinwm-xephyr-${SUITE}-$$"
rm -rf "$BASE"
mkdir -p "$BASE/config/allinwm" "$BASE/run" "$BASE/home" "$BASE/bin"
chmod 700 "$BASE/run"

for helper in xcb_click_client xcb_dialog_client xcb_dock_client xcb_late_dock_client xcb_argb_client xcb_activate xcb_wm_dummy xcb_input_focus xdumptree xcb_winattr; do
  cc -O2 -o "$BASE/bin/$helper" "$ROOT/tests/xephyr/helpers/$helper.c" -lxcb || {
    echo "failed to compile helper: $helper" >&2
    exit 1
  }
done

FAILS=0
PIDS=()
WM_PIDS=()
XEPHYR_PID=""
DNUM=""
OWNED_DISPLAY=0
KEEP_BASE="${KEEP_BASE:-0}"

cleanup() {
  local p alive i
  for p in "${PIDS[@]}" "${WM_PIDS[@]}" ${XEPHYR_PID}; do
    kill "$p" 2>/dev/null || true
  done
  for i in $(seq 1 20); do
    alive=0
    for p in "${PIDS[@]}" "${WM_PIDS[@]}" ${XEPHYR_PID}; do
      if kill -0 "$p" 2>/dev/null; then
        alive=1
      fi
    done
    [ "$alive" -eq 0 ] && break
    sleep 0.05
  done
  for p in "${PIDS[@]}" "${WM_PIDS[@]}" ${XEPHYR_PID}; do
    kill -9 "$p" 2>/dev/null || true
  done
  wait 2>/dev/null || true
  if [ -n "$DNUM" ] && [ "$OWNED_DISPLAY" -eq 1 ]; then
    rm -f "/tmp/.X11-unix/X${DNUM}" "/tmp/.X${DNUM}-lock" 2>/dev/null || true
  fi
  if [ "$FAILS" -eq 0 ] && [ "$KEEP_BASE" -ne 1 ]; then
    rm -rf "$BASE"
  else
    echo "logs kept in $BASE"
  fi
}
trap cleanup EXIT

if [ -n "${ALLINWM_TEST_DISPLAY:-}" ]; then
  D="$ALLINWM_TEST_DISPLAY"
  DNUM="${D#:}"
else
  for n in $(seq 50 99); do
    if [ ! -e "/tmp/.X11-unix/X$n" ] && [ ! -e "/tmp/.X$n-lock" ]; then
      D=":$n"
      DNUM="$n"
      break
    fi
  done
fi
if [ -z "${DNUM:-}" ]; then
  echo "no free Xephyr display found in :50..:99" >&2
  exit 1
fi

PARENT_DISPLAY="${XEPHYR_PARENT_DISPLAY:-${DISPLAY:-:0}}"
if [ -z "${XEPHYR_PARENT_DISPLAY:-}" ] && ! xdpyinfo -display "$PARENT_DISPLAY" >/dev/null 2>&1; then
  PARENT_DISPLAY=:0
fi
DISPLAY="$PARENT_DISPLAY" Xephyr "$D" -screen 1024x600 -ac -noreset >"$BASE/xephyr.log" 2>&1 &
XEPHYR_PID=$!

ready=0
for i in $(seq 1 100); do
  if xdpyinfo -display "$D" >/dev/null 2>&1; then
    ready=1
    break
  fi
  if ! kill -0 "$XEPHYR_PID" 2>/dev/null; then
    break
  fi
  sleep 0.05
done
if [ "$ready" -ne 1 ] || ! kill -0 "$XEPHYR_PID" 2>/dev/null; then
  echo "Xephyr $D failed to start" >&2
  cat "$BASE/xephyr.log" >&2 || true
  exit 1
fi
if [ -z "${ALLINWM_TEST_DISPLAY:-}" ]; then
  OWNED_DISPLAY=1
fi

export DISPLAY="$D"
export XDG_CONFIG_HOME="$BASE/config"
export XDG_RUNTIME_DIR="$BASE/run"
export HOME="$BASE/home"
unset XDG_CURRENT_DESKTOP XDG_SESSION_TYPE

WM_LOG="$BASE/allinwm.log"
LAST_WIN=""

pass() { echo "PASS: $*"; }
fail() { echo "FAIL: $*"; FAILS=$((FAILS + 1)); }

check_eq() {
  if [ "$2" = "$3" ]; then
    pass "$1 = $2"
  else
    fail "$1: got '$2' want '$3'"
  fi
}

check_contains() {
  if printf '%s' "$2" | grep -Fq -- "$3"; then
    pass "$1 contains $3"
  else
    fail "$1 missing '$3'"
  fi
}

check_not_contains() {
  if printf '%s' "$2" | grep -Fq -- "$3"; then
    fail "$1 unexpectedly contains '$3'"
  else
    pass "$1 does not contain $3"
  fi
}

tree_line() { "$BASE/bin/xdumptree" 2>/dev/null | awk -v w="$1" '$1 == w { print; exit }'; }
geom_of() { tree_line "$1" | awk '{print $2}'; }
win_geom_part() { geom_of "$1" | awk -F'[x+]' -v i="$2" '{print $i}'; }
geom_at() {
  xdotool getwindowgeometry --shell "$1" 2>/dev/null | awk -F= '
    /^X=/ { x=$2 }
    /^Y=/ { y=$2 }
    /^WIDTH=/ { w=$2 }
    /^HEIGHT=/ { h=$2 }
    END { printf "%d,%d,%d,%d", x,y,w,h }'
}
frame_of() {
  "$BASE/bin/xdumptree" 2>/dev/null | awk -v w="$1" '
    {
      indent = match($0, /^ */); d = RLENGTH;
      if (d == 2) cur = $1;
      if ($1 == w) { if (d == 2) print ""; else print cur; exit }
    }'
}
map_of() { tree_line "$1" | sed -n 's/.* map=\([0-9-]*\).*/\1/p'; }
active_window() { xprop -root -notype _NET_ACTIVE_WINDOW 2>/dev/null | grep -o '0x[0-9a-fA-F]*' | head -1; }
current_desktop() { xprop -root -notype _NET_CURRENT_DESKTOP 2>/dev/null | sed -n 's/.*= //p' | head -1; }
win_desktop() { xprop -id "$1" -notype _NET_WM_DESKTOP 2>/dev/null | sed -n 's/.*= //p' | head -1; }
num_desktops() { xprop -root -notype _NET_NUMBER_OF_DESKTOPS 2>/dev/null | sed -n 's/.*= //p' | head -1; }
state_has() { xprop -id "$1" -notype _NET_WM_STATE 2>/dev/null | grep -Fq -- "$2"; }
state_present() { state_has "$1" "$2" && echo yes || echo no; }
pixel_at() {
  convert "x:root" -crop 1x1+"$1"+"$2" -depth 8 txt:- 2>/dev/null |
    sed -n 's/.*#\([0-9A-Fa-f]\{6\}\).*/\1/p' | tr 'A-F' 'a-f' | head -1
}
border_bw() { "$BASE/bin/xcb_winattr" "$1" 2>/dev/null | sed -n 's/.*bw=\([0-9]*\).*/\1/p'; }

keys() {
  xdotool keydown Super_L
  local k
  for k in "$@"; do
    xdotool key "$k"
  done
  xdotool keyup Super_L
  sleep 0.35
}
keys_shift() {
  xdotool keydown Super_L
  xdotool keydown Shift_L
  xdotool key "$1"
  xdotool keyup Shift_L
  xdotool keyup Super_L
  sleep 0.35
}
reload() {
  xdotool keydown Super_L
  xdotool keydown Shift_L
  xdotool key c
  xdotool keyup Shift_L
  xdotool keyup Super_L
  sleep 0.7
}

start_wm() {
  local log=$1
  shift
  "$BIN" "$@" >>"$log" 2>&1 &
  WPID=$!
  WM_PIDS+=("$WPID")
  WM_LOG="$log"
  sleep 0.8
  if ! kill -0 "$WPID" 2>/dev/null; then
    fail "wm exited early (log: $log)"
    tail -20 "$log" 2>/dev/null || true
  fi
}

wait_pid_exit() {
  local pid=$1 tries=${2:-40} i
  for ((i = 0; i < tries; i++)); do
    if ! kill -0 "$pid" 2>/dev/null; then
      return 0
    fi
    sleep 0.1
  done
  return 1
}

wait_log_window() {
  local log=$1 i
  for i in $(seq 1 50); do
    if [ -s "$log" ]; then
      break
    fi
    sleep 0.05
  done
  LAST_WIN=$(awk -F'[ =]' '/window=0x/{print $2; exit}' "$log")
  if [ -z "$LAST_WIN" ]; then
    fail "client did not report window in $log"
  fi
}

start_client() {
  local title=$1 px=$2 py=$3 mode=${4:-} log
  log="$BASE/$title.log"
  rm -f "$log"
  "$BASE/bin/xcb_click_client" "$title" "$log" "$px" "$py" "$mode" >/dev/null 2>&1 &
  PIDS+=("$!")
  wait_log_window "$log"
}

start_dialog() {
  local title=$1 parent=$2 px=$3 py=$4 w=$5 h=$6 mode=${7:-} log
  log="$BASE/$title.log"
  rm -f "$log"
  "$BASE/bin/xcb_dialog_client" "$title" "$log" "$parent" "$px" "$py" "$w" "$h" "$mode" >/dev/null 2>&1 &
  PIDS+=("$!")
  wait_log_window "$log"
}

start_dock() {
  local title=$1 px=$2 py=$3 w=$4 h=$5 strut=$6 spec=${7:-} log
  log="$BASE/$title.log"
  rm -f "$log"
  "$BASE/bin/xcb_dock_client" "$title" "$log" "$px" "$py" "$w" "$h" "$strut" "$spec" >/dev/null 2>&1 &
  PIDS+=("$!")
  wait_log_window "$log"
}

workarea() {
  xprop -root -notype _NET_WORKAREA 2>/dev/null | sed -n 's/.*= //p' | head -1
}

common_finish() {
  echo "FAILS=$FAILS"
  exit "$FAILS"
}
