#!/usr/bin/env bash
set -u

SUITE=compositor
source "$(dirname "$0")/common.sh"

# A depth-32 ARGB client launched after the compositor exists must be drawn
# sharp, not skipped or smeared through the blurred background path.
start_wm "$BASE/comp.log" comp --replace
COMP_PID=$WPID
for i in $(seq 1 60); do
  if grep -q "entering GL loop" "$BASE/comp.log" 2>/dev/null; then break; fi
  sleep 0.05
done
if grep -q "entering GL loop" "$BASE/comp.log" 2>/dev/null; then
  pass "compositor GL loop started"
else
  fail "compositor did not start GL loop"
fi

LOG="$BASE/argb.log"
rm -f "$LOG"
"$BASE/bin/xcb_argb_client" ARGB "$LOG" 200 150 >/dev/null 2>&1 &
PIDS+=("$!")
wait_log_window "$LOG"
sleep 0.8

# Sample the composited root output rather than raw child-window contents.
SHOT="$BASE/compositor-root.png"
import -window root "$SHOT" 2>/dev/null || true
shot_pixel() {
  convert "$SHOT" -crop 1x1+"$1"+"$2" -depth 8 txt:- 2>/dev/null |
    sed -n 's/.*#\([0-9A-Fa-f]\{6\}\).*/\1/p' | tr 'A-F' 'a-f' | head -1
}

check_eq "ARGB window maps after compositor start" "$(map_of "$LAST_WIN")" "2"
check_eq "ARGB window background is opaque red" "$(shot_pixel 300 230)" "ff0000"
check_eq "ARGB window 1px stripe is drawn sharp" "$(shot_pixel 350 230)" "ffffff"

if kill -0 "$COMP_PID" 2>/dev/null; then
  pass "compositor alive after ARGB window"
else
  fail "compositor exited after ARGB window"
fi

common_finish
