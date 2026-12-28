#!/usr/bin/env bash
set -u

SUITE=randr
source "$(dirname "$0")/common.sh"

wa4() { workarea | cut -d, -f1-4 | tr -d ' '; }

wait_wa() {
  local want=$1 i
  for ((i = 0; i < 30; i++)); do
    [ "$(wa4)" = "$want" ] && return 0
    sleep 0.1
  done
  return 1
}

start_wm "$BASE/allinwm.log"
check_eq "initial workarea" "$(wa4)" "0,0,1024,600"

OUT=$(xrandr --query 2>/dev/null | awk '/ connected/{print $1; exit}')
if [ -z "$OUT" ]; then
  echo "BLOCKED: no connected RandR output reported by xrandr; skipping mode change checks"
  common_finish
fi

if ! xrandr --query 2>/dev/null | grep -Fq "800x600"; then
  echo "BLOCKED: RandR output $OUT has no 800x600 mode; skipping mode change checks"
  common_finish
fi

# Normal client that will be pushed off-screen by the smaller mode.
start_client NORMAL 100 100
NORMAL_W=$LAST_WIN
NORMAL_F=$(frame_of "$NORMAL_W")
sleep 0.4
if [ -n "$NORMAL_F" ]; then pass "normal window has a frame"; else fail "normal window has no frame"; fi
check_eq "normal initial frame" "$(geom_of "$NORMAL_F")" "300x180+100+100"
check_eq "normal initial client" "$(geom_at "$NORMAL_W")" "100,120,300,160"
xdotool windowmove "$NORMAL_W" 700 500
sleep 0.4
check_eq "normal moved frame" "$(geom_of "$NORMAL_F")" "300x180+700+420"
check_eq "normal moved client" "$(geom_at "$NORMAL_W")" "700,440,300,160"

# Maximized client follows the new work area.
start_client MAXED 100 100
MAXED_W=$LAST_WIN
MAXED_F=$(frame_of "$MAXED_W")
sleep 0.4
if [ -n "$MAXED_F" ]; then pass "maximized window has a frame"; else fail "maximized window has no frame"; fi
keys_shift m
state_has "$MAXED_W" _NET_WM_STATE_MAXIMIZED_HORZ && pass "maximized state horz before randr" || fail "maximized missing horz state before randr"
state_has "$MAXED_W" _NET_WM_STATE_MAXIMIZED_VERT && pass "maximized state vert before randr" || fail "maximized missing vert state before randr"
check_eq "maximized frame before randr" "$(geom_of "$MAXED_F")" "1024x600+0+0"
check_eq "maximized client before randr" "$(geom_at "$MAXED_W")" "0,20,1024,580"

# Fullscreen client tracks the monitor bounds.
start_client FULL 100 100
FULL_W=$LAST_WIN
FULL_F=$(frame_of "$FULL_W")
sleep 0.4
if [ -n "$FULL_F" ]; then pass "fullscreen window has a frame"; else fail "fullscreen window has no frame"; fi
keys f
state_has "$FULL_W" _NET_WM_STATE_FULLSCREEN && pass "fullscreen state before randr" || fail "fullscreen state missing before randr"
check_eq "fullscreen frame before randr" "$(geom_of "$FULL_F")" "1024x600+0+0"
check_eq "fullscreen client before randr" "$(geom_at "$FULL_W")" "0,0,1024,600"

if ! xrandr --output "$OUT" --mode 800x600 2>/dev/null; then
  echo "BLOCKED: failed to switch RandR output $OUT to 800x600"
  common_finish
fi

if ! wait_wa "0,0,800,600"; then
  if ! xrandr --query 2>/dev/null | grep -Fq "800x600"; then
    echo "BLOCKED: RandR mode 800x600 did not take effect"
    common_finish
  fi
  fail "workarea did not update after RandR mode change: got '$(wa4)' want '0,0,800,600'"
fi
check_eq "display dimensions after RandR" "$(xdpyinfo 2>/dev/null | awk '/dimensions:/{print $2}')" "800x600"
check_eq "workarea after RandR" "$(wa4)" "0,0,800,600"
check_eq "after RandR maximized frame" "$(geom_of "$MAXED_F")" "800x600+0+0"
check_eq "after RandR maximized client" "$(geom_at "$MAXED_W")" "0,20,800,580"
check_eq "after RandR fullscreen frame" "$(geom_of "$FULL_F")" "800x600+0+0"
check_eq "after RandR fullscreen client" "$(geom_at "$FULL_W")" "0,0,800,600"
check_eq "normal client rescued after RandR" "$(geom_of "$NORMAL_F")" "300x180+500+420"
check_eq "normal client geometry rescued after RandR" "$(geom_at "$NORMAL_W")" "500,440,300,160"
kill -0 "$WPID" 2>/dev/null && pass "wm alive after RandR change" || fail "wm exited after RandR change"
check_contains "randr change logged" "$(cat "$WM_LOG" 2>/dev/null)" "randr screen change"

if ! xrandr --output "$OUT" --mode 1024x600 2>/dev/null; then
  fail "failed to restore RandR mode 1024x600"
else
  if ! wait_wa "0,0,1024,600"; then
    fail "workarea did not restore after RandR mode change: got '$(wa4)' want '0,0,1024,600'"
  fi
  check_eq "display dimensions restored" "$(xdpyinfo 2>/dev/null | awk '/dimensions:/{print $2}')" "1024x600"
  check_eq "workarea restored" "$(wa4)" "0,0,1024,600"
  check_eq "maximized frame restored" "$(geom_of "$MAXED_F")" "1024x600+0+0"
  check_eq "maximized client restored" "$(geom_at "$MAXED_W")" "0,20,1024,580"
  check_eq "fullscreen frame restored" "$(geom_of "$FULL_F")" "1024x600+0+0"
  check_eq "fullscreen client restored" "$(geom_at "$FULL_W")" "0,0,1024,600"
fi

common_finish
