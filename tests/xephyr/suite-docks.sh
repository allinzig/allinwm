#!/usr/bin/env bash
set -u

SUITE=docks
source "$(dirname "$0")/common.sh"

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

common_finish
