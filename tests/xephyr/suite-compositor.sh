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

# Reduced-effects mode: disables blur/shadows/animations/rounded corners but keeps
# unredirect available (unless explicitly disabled). Must still start and composite.
kill "$COMP_PID" 2>/dev/null || true
wait_pid_exit "$COMP_PID" 20 || true
sleep 0.2

start_wm "$BASE/comp-reduced.log" comp --replace --reduced-effects
COMP2_PID=$WPID
for i in $(seq 1 60); do
  if grep -q "entering GL loop" "$BASE/comp-reduced.log" 2>/dev/null; then break; fi
  sleep 0.05
done
if grep -q "entering GL loop" "$BASE/comp-reduced.log" 2>/dev/null; then
  pass "reduced-effects compositor GL loop started"
else
  fail "reduced-effects compositor did not start GL loop"
fi

LOG="$BASE/plain.log"
rm -f "$LOG"
"$BASE/bin/xcb_click_client" PLAIN "$LOG" 450 150 >/dev/null 2>&1 &
PIDS+=("$!")
wait_log_window "$LOG"
sleep 0.8
check_eq "reduced-effects plain window maps" "$(map_of "$LAST_WIN")" "2"
if kill -0 "$COMP2_PID" 2>/dev/null; then
  pass "reduced-effects compositor alive after window"
else
  fail "reduced-effects compositor exited after window"
fi

# Individual disable flags remain independent (same effect set as reduced-effects, but explicit).
kill "$COMP2_PID" 2>/dev/null || true
wait_pid_exit "$COMP2_PID" 20 || true
sleep 0.2

start_wm "$BASE/comp-individual.log" comp --replace --no-blur --no-shadow --no-animations --no-round-corners
COMP3_PID=$WPID
for i in $(seq 1 60); do
  if grep -q "entering GL loop" "$BASE/comp-individual.log" 2>/dev/null; then break; fi
  sleep 0.05
done
if grep -q "entering GL loop" "$BASE/comp-individual.log" 2>/dev/null; then
  pass "individual effect-disable flags compositor GL loop started"
else
  fail "individual effect-disable flags compositor did not start GL loop"
fi

# Config file + SIGHUP reload smoke: compositor reads compositor.conf and reloads on SIGHUP.
kill "$COMP3_PID" 2>/dev/null || true
wait_pid_exit "$COMP3_PID" 20 || true
sleep 0.2

CFG_HOME="$BASE/xdg-config"
mkdir -p "$CFG_HOME/allinwm"
cat >"$CFG_HOME/allinwm/compositor.conf" <<'CFG'
# compositor config smoke
blur=0
shadow=false
animations=off
round_corners=no
unredirect=1
corner_radius=12
CFG

XDG_CONFIG_HOME="$CFG_HOME" "$BIN" comp --replace >>"$BASE/comp-config.log" 2>&1 &
COMP4_PID=$!
PIDS+=("$COMP4_PID")
for i in $(seq 1 60); do
  if grep -q "entering GL loop" "$BASE/comp-config.log" 2>/dev/null; then break; fi
  sleep 0.05
done
if grep -q "entering GL loop" "$BASE/comp-config.log" 2>/dev/null; then
  pass "config-file compositor GL loop started"
else
  fail "config-file compositor did not start GL loop"
fi

if grep -q "compositor config loaded" "$BASE/comp-config.log" 2>/dev/null; then
  pass "compositor config loaded from config file"
else
  fail "compositor config load log missing"
fi
if grep -q "blur=0 shadow=0 animations=0 round_corners=0 unredirect=1 corner_radius=0.00" "$BASE/comp-config.log" 2>/dev/null; then
  pass "compositor config file values applied"
else
  fail "compositor config file values not applied"
fi

# Change config and SIGHUP reload.
cat >"$CFG_HOME/allinwm/compositor.conf" <<'CFG'
blur=1
shadow=1
animations=1
round_corners=1
unredirect=0
corner_radius=6
CFG
kill -HUP "$COMP4_PID" 2>/dev/null || true
for i in $(seq 1 60); do
  if grep -q "compositor config reloaded (SIGHUP" "$BASE/comp-config.log" 2>/dev/null; then break; fi
  sleep 0.05
done
if grep -q "compositor config reloaded (SIGHUP" "$BASE/comp-config.log" 2>/dev/null; then
  pass "compositor SIGHUP reload logged"
else
  fail "compositor SIGHUP reload log missing"
fi
if grep -q "blur=1 shadow=1 animations=1 round_corners=1 unredirect=0 corner_radius=6.00" "$BASE/comp-config.log" 2>/dev/null; then
  pass "compositor SIGHUP reload applied updated values"
else
  fail "compositor SIGHUP reload did not apply updated values"
fi
if kill -0 "$COMP4_PID" 2>/dev/null; then
  pass "compositor alive after SIGHUP reload"
else
  fail "compositor exited after SIGHUP reload"
fi

# Property-notify reload smoke: root _ALLINWM_CONFIG_STATUS NEW_VALUE triggers reload.
cat >"$CFG_HOME/allinwm/compositor.conf" <<'CFG'
blur=0
shadow=0
animations=0
round_corners=1
unredirect=1
corner_radius=9
CFG
xprop -root -f _ALLINWM_CONFIG_STATUS 8s -set _ALLINWM_CONFIG_STATUS "ok: reload smoke" >/dev/null 2>&1 || true
for i in $(seq 1 60); do
  if grep -q "compositor config reloaded (root _ALLINWM_CONFIG_STATUS" "$BASE/comp-config.log" 2>/dev/null; then break; fi
  sleep 0.05
done
if grep -q "compositor config reloaded (root _ALLINWM_CONFIG_STATUS" "$BASE/comp-config.log" 2>/dev/null; then
  pass "compositor root config-status property reload logged"
else
  fail "compositor root config-status property reload log missing"
fi
if grep -q "blur=0 shadow=0 animations=0 round_corners=1 unredirect=1 corner_radius=9.00" "$BASE/comp-config.log" 2>/dev/null; then
  pass "compositor property-notify reload applied updated values"
else
  fail "compositor property-notify reload did not apply updated values"
fi
if kill -0 "$COMP4_PID" 2>/dev/null; then
  pass "compositor alive after property-notify reload"
else
  fail "compositor exited after property-notify reload"
fi

common_finish
