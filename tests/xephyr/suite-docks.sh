#!/usr/bin/env bash
set -u

SUITE=docks
source "$(dirname "$0")/common.sh"

cat >"$XDG_CONFIG_HOME/allinwm/allinwm.toml" <<'CFG'
[general]
default_layout = "floating"
CFG

start_wm "$BASE/allinwm.log"

wa4() { workarea | cut -d, -f1-4 | tr -d ' '; }
stacking_last() {
  xprop -root -notype _NET_CLIENT_LIST_STACKING 2>/dev/null |
    sed 's/.*# //' | tr ',' '\n' | tail -1 | tr -d ' '
}
start_tracked_dock() {
  local title=$1 px=$2 py=$3 w=$4 h=$5 strut=$6 spec=${7:-} log
  log="$BASE/$title.log"
  rm -f "$log"
  "$BASE/bin/xcb_dock_client" "$title" "$log" "$px" "$py" "$w" "$h" "$strut" "$spec" >/dev/null 2>&1 &
  DOCK_LAST_PID=$!
  PIDS+=("$DOCK_LAST_PID")
  wait_log_window "$log"
  DOCK_LAST_WIN=$LAST_WIN
}
stop_dock() {
  local pid=$1
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  sleep 0.5
}

check_eq "initial workarea" "$(wa4)" "0,0,1024,600"

start_client CLIENT 100 100
CLIENT_W=$LAST_WIN
sleep 0.4
CLIENT_F=$(frame_of "$CLIENT_W")
if [ -n "$CLIENT_F" ]; then pass "normal client has a frame"; else fail "normal client has no frame"; fi
check_eq "normal client initial frame" "$(geom_of "$CLIENT_F")" "300x180+100+100"
check_eq "normal client initially active" "$(active_window)" "$CLIENT_W"

# A full-width bottom dock reserves a work area strip and stacks above clients.
start_tracked_dock DOCK_BOTTOM 0 550 1024 50 50
BOTTOM_PID=$DOCK_LAST_PID
BOTTOM_W=$DOCK_LAST_WIN
sleep 0.5
check_eq "bottom dock reserves workarea" "$(wa4)" "0,0,1024,550"
check_eq "dock is sticky" "$(win_desktop "$BOTTOM_W")" "4294967295"
check_eq "dock is mapped" "$(map_of "$BOTTOM_W")" "2"
check_eq "dock is unframed" "$(frame_of "$BOTTOM_W")" ""
check_eq "dock does not steal focus" "$(active_window)" "$CLIENT_W"
check_eq "dock stacks above clients" "$(stacking_last)" "$BOTTOM_W"
# A sticky dock must not be selected as the active window on workspace switches.
keys 2
check_eq "desktop switched away with dock present" "$(current_desktop)" "1"
check_eq "dock not focused on empty desktop" "$(active_window)" "0x0"
keys 1
check_eq "desktop switched back with dock present" "$(current_desktop)" "0"
check_eq "client active after switch back with dock" "$(active_window)" "$CLIENT_W"

# Changing the partial strut property at runtime updates the work area.
xprop -id "$BOTTOM_W" -f _NET_WM_STRUT_PARTIAL 32c -set _NET_WM_STRUT_PARTIAL "0, 0, 0, 80, 0, 0, 0, 0, 0, 0, 0, 1023"
sleep 0.5
check_eq "runtime strut update reserves workarea" "$(wa4)" "0,0,1024,520"
xdotool windowmove "$CLIENT_W" 100 450
sleep 0.4
check_eq "client move clamps to dock workarea" "$(geom_of "$CLIENT_F")" "300x180+100+340"
check_eq "client move clamps to dock workarea client" "$(geom_at "$CLIENT_W")" "100,360,300,160"

# Partial struts apply only when their edge span intersects the monitor.
start_tracked_dock DOCK_TOP_OVER 0 0 1024 30 30 "top,512,1023"
TOP_OVER_PID=$DOCK_LAST_PID
TOP_OVER_W=$DOCK_LAST_WIN
sleep 0.5
check_eq "overlapping top partial strut applies" "$(wa4)" "0,30,1024,490"
check_eq "top dock stays at top edge" "$(geom_of "$TOP_OVER_W")" "1024x30+0+0"
xprop -id "$TOP_OVER_W" -f _NET_WM_STRUT_PARTIAL 32c -set _NET_WM_STRUT_PARTIAL "0, 0, 30, 0, 0, 0, 0, 0, 512, 1023, 0, 0"
sleep 0.4
check_eq "top dock not clamped by strut update" "$(geom_of "$TOP_OVER_W")" "1024x30+0+0"
xdotool windowmove "$TOP_OVER_W" 0 0
sleep 0.4
check_eq "top dock configure request not clamped" "$(geom_of "$TOP_OVER_W")" "1024x30+0+0"

start_tracked_dock DOCK_TOP_NONE 0 0 1024 40 40 "top,2000,3000"
TOP_NONE_PID=$DOCK_LAST_PID
sleep 0.5
check_eq "non-overlapping top partial strut ignored" "$(wa4)" "0,30,1024,490"

start_tracked_dock DOCK_LEFT_NONE 0 0 20 600 20 "left,2000,3000"
LEFT_NONE_PID=$DOCK_LAST_PID
sleep 0.5
check_eq "non-overlapping left partial strut ignored" "$(wa4)" "0,30,1024,490"

start_tracked_dock DOCK_LEFT_OVER 0 0 20 600 20 "left,0,599"
LEFT_OVER_PID=$DOCK_LAST_PID
sleep 0.5
check_eq "overlapping left partial strut applies" "$(wa4)" "20,30,1004,490"

# Plain _NET_WM_STRUT ignores partial spans and always reserves its edge.
start_tracked_dock DOCK_RIGHT_PLAIN 999 0 25 600 25 "right,2000,3000,plain"
RIGHT_PLAIN_PID=$DOCK_LAST_PID
sleep 0.5
check_eq "plain strut applies regardless of span" "$(wa4)" "20,30,979,490"

# Removing docks updates the work area again.
stop_dock "$BOTTOM_PID"
check_eq "removing bottom dock updates workarea" "$(wa4)" "20,30,979,570"
for p in "$TOP_OVER_PID" "$TOP_NONE_PID" "$LEFT_NONE_PID" "$LEFT_OVER_PID" "$RIGHT_PLAIN_PID"; do
  stop_dock "$p"
done
check_eq "removing all docks restores workarea" "$(wa4)" "0,0,1024,600"
check_eq "client remains active after dock removal" "$(active_window)" "$CLIENT_W"

# A normal-mapped window that becomes a dock later must be promoted in place.
LATE_LOG="$BASE/LATE_DOCK.log"
rm -f "$LATE_LOG"
"$BASE/bin/xcb_late_dock_client" LATE_DOCK "$LATE_LOG" 0 560 1024 40 40 200 >/dev/null 2>&1 &
LATE_PID=$!
PIDS+=("$LATE_PID")
wait_log_window "$LATE_LOG"
LATE_W=$LAST_WIN
sleep 0.8
check_eq "late dock becomes sticky" "$(win_desktop "$LATE_W")" "4294967295"
check_eq "late dock is unframed" "$(frame_of "$LATE_W")" ""
check_eq "late dock is mapped" "$(map_of "$LATE_W")" "2"
check_eq "late dock reserves workarea" "$(wa4)" "0,0,1024,560"
check_eq "late dock does not steal focus" "$(active_window)" "$CLIENT_W"
keys 2
sleep 0.4
check_eq "desktop switched with late dock present" "$(current_desktop)" "1"
check_eq "late dock remains mapped after desktop switch" "$(map_of "$LATE_W")" "2"
check_eq "late dock still sticky after desktop switch" "$(win_desktop "$LATE_W")" "4294967295"
check_eq "normal client hidden on other desktop" "$(map_of "$CLIENT_F")" "0"
keys 1
sleep 0.4
check_eq "desktop switched back with late dock present" "$(current_desktop)" "0"
check_eq "late dock still mapped after switch back" "$(map_of "$LATE_W")" "2"
check_eq "normal client restored after switch back" "$(map_of "$CLIENT_F")" "2"
stop_dock "$LATE_PID"
check_eq "removing late dock restores workarea" "$(wa4)" "0,0,1024,600"

# Regression: top dock must stay at monitor top (y=0), keep top strut, and remain
# above normal/maximized windows in X11 stacking after focus/raise/maximize cycles.
start_tracked_dock DOCK_TOP 0 0 1024 24 24 "top,0,1023"
TOP_PID=$DOCK_LAST_PID
TOP_W=$DOCK_LAST_WIN
sleep 0.4
check_eq "top dock at monitor top edge" "$(geom_of "$TOP_W")" "1024x24+0+0"
check_eq "top dock reserves top workarea" "$(wa4)" "0,24,1024,576"

start_client RAISE_ME 100 100
RAISE_W=$LAST_WIN
RAISE_F=$(frame_of "$RAISE_W")
sleep 0.4
check_eq "raise target initial frame" "$(geom_of "$RAISE_F")" "300x180+100+100"
xdotool windowactivate --sync "$RAISE_W"
sleep 0.3
STACK=$(xprop -root -notype _NET_CLIENT_LIST_STACKING 2>/dev/null | sed 's/.*# //')
DOCK_POS=$(echo "$STACK" | tr ',' '\n' | sed 's/^ *//' | grep -n "$TOP_W" | head -1 | cut -d: -f1)
RAISE_POS=$(echo "$STACK" | tr ',' '\n' | sed 's/^ *//' | grep -n "$RAISE_W" | head -1 | cut -d: -f1)
if [ -n "$DOCK_POS" ] && [ -n "$RAISE_POS" ] && [ "$DOCK_POS" -gt "$RAISE_POS" ]; then
  pass "dock stacks above focused normal window"
else
  fail "dock not above focused normal window (dock_pos=$DOCK_POS raise_pos=$RAISE_POS stack=$STACK)"
fi
check_eq "top dock still at top edge after focus/raise" "$(geom_of "$TOP_W")" "1024x24+0+0"

# Maximize: window fills workarea below dock and stays below dock in stacking.
keys_shift m
sleep 0.4
state_has "$RAISE_W" _NET_WM_STATE_MAXIMIZED_HORZ && pass "raised window maximized horz" || fail "raised window not maximized horz"
state_has "$RAISE_W" _NET_WM_STATE_MAXIMIZED_VERT && pass "raised window maximized vert" || fail "raised window not maximized vert"
check_eq "maximized frame below dock strut" "$(geom_of "$RAISE_F")" "1024x576+0+24"
check_eq "maximized client below dock strut" "$(geom_at "$RAISE_W")" "0,44,1024,556"
STACK2=$(xprop -root -notype _NET_CLIENT_LIST_STACKING 2>/dev/null | sed 's/.*# //')
DOCK_POS2=$(echo "$STACK2" | tr ',' '\n' | sed 's/^ *//' | grep -n "$TOP_W" | head -1 | cut -d: -f1)
RAISE_POS2=$(echo "$STACK2" | tr ',' '\n' | sed 's/^ *//' | grep -n "$RAISE_W" | head -1 | cut -d: -f1)
if [ -n "$DOCK_POS2" ] && [ -n "$RAISE_POS2" ] && [ "$DOCK_POS2" -gt "$RAISE_POS2" ]; then
  pass "dock stacks above maximized window"
else
  fail "dock not above maximized window (dock_pos=$DOCK_POS2 raise_pos=$RAISE_POS2 stack=$STACK2)"
fi

# Unmaximize: dock still on top.
keys_shift m
sleep 0.4
STACK3=$(xprop -root -notype _NET_CLIENT_LIST_STACKING 2>/dev/null | sed 's/.*# //')
DOCK_POS3=$(echo "$STACK3" | tr ',' '\n' | sed 's/^ *//' | grep -n "$TOP_W" | head -1 | cut -d: -f1)
RAISE_POS3=$(echo "$STACK3" | tr ',' '\n' | sed 's/^ *//' | grep -n "$RAISE_W" | head -1 | cut -d: -f1)
if [ -n "$DOCK_POS3" ] && [ -n "$RAISE_POS3" ] && [ "$DOCK_POS3" -gt "$RAISE_POS3" ]; then
  pass "dock stacks above unmaximized window"
else
  fail "dock not above unmaximized window (dock_pos=$DOCK_POS3 raise_pos=$RAISE_POS3 stack=$STACK3)"
fi
check_eq "top dock still at top edge after maximize cycle" "$(geom_of "$TOP_W")" "1024x24+0+0"

common_finish
