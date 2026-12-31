#!/usr/bin/env bash
set -u

SUITE=shutdown
source "$(dirname "$0")/common.sh"

cat >"$XDG_CONFIG_HOME/allinwm/allinwm.toml" <<'CFG'
[general]
default_layout = "floating"
CFG

prop_missing() { xprop -root -notype "$1" 2>&1 | grep -Fq 'not found' && echo yes || echo no; }
win_prop_missing() { xprop -id "$1" -notype "$2" 2>&1 | grep -Fq 'not found' && echo yes || echo no; }

start_wm "$BASE/wm1.log"

start_client SHUT 200 150
W1=$LAST_WIN
sleep 0.5
FW1=$(frame_of "$W1")
if [ -n "$FW1" ]; then pass "W1 framed"; else fail "W1 has no frame"; fi
check_eq "W1 initial frame geometry" "$(geom_of "$FW1")" "300x180+200+150"
check_eq "W1 initial client geometry" "$(geom_at "$W1")" "200,170,300,160"
check_eq "W1 initial active" "$(active_window)" "$W1"

SUP=$(xprop -root -notype _NET_SUPPORTING_WM_CHECK 2>/dev/null | grep -o '0x[0-9a-fA-F]*' | head -1)
check_eq "supporting wm check present before quit" "$([ -n "$SUP" ] && echo yes || echo no)" "yes"
if [ -n "$SUP" ]; then
  CHECK_ATTR=$("$BASE/bin/xcb_winattr" "$SUP" 2>/dev/null)
  check_eq "supporting wm check window exists before quit" "$([ -n "$CHECK_ATTR" ] && echo yes || echo no)" "yes"
fi

# Clean quit releases ownership and leaves clients intact for the next WM.
keys_shift q
if wait_pid_exit "$WPID" 50; then pass "wm exited on clean quit"; else fail "wm did not exit on clean quit"; kill "$WPID" 2>/dev/null || true; fi
sleep 0.3
check_eq "client survives clean quit mapped" "$(map_of "$W1")" "2"
check_eq "client geometry preserved on root after clean quit" "$(geom_at "$W1")" "200,170,300,160"
check_eq "frame removed after clean quit" "$(tree_line "$FW1")" ""
check_eq "client direct root child after clean quit" "$(frame_of "$W1")" ""
check_eq "WM_STATE cleared on clean quit" "$(win_prop_missing "$W1" WM_STATE)" "yes"
check_eq "_NET_WM_DESKTOP cleared on clean quit" "$(win_prop_missing "$W1" _NET_WM_DESKTOP)" "yes"
check_eq "_NET_WM_STATE cleared on clean quit" "$(win_prop_missing "$W1" _NET_WM_STATE)" "yes"
check_eq "_NET_FRAME_EXTENTS cleared on clean quit" "$(win_prop_missing "$W1" _NET_FRAME_EXTENTS)" "yes"
check_eq "client list cleared after clean quit" "$(prop_missing _NET_CLIENT_LIST)" "yes"
check_eq "supporting wm check cleared after clean quit" "$(prop_missing _NET_SUPPORTING_WM_CHECK)" "yes"
check_eq "active window cleared after clean quit" "$(active_window)" "0x0"
if [ -n "$SUP" ]; then
  OLD_CHECK_ATTR=$("$BASE/bin/xcb_winattr" "$SUP" 2>/dev/null)
  check_eq "old wm check window destroyed" "$OLD_CHECK_ATTR" ""
else
  fail "no supporting wm check window captured before quit"
fi
check_eq "desktop count preserved after clean quit" "$(num_desktops)" "4"

# Restart adopts the visible client and restores framing/focus.
start_wm "$BASE/wm2.log"
sleep 0.5
FW1=$(frame_of "$W1")
if [ -n "$FW1" ]; then pass "W1 re-framed after restart"; else fail "W1 not re-framed after restart"; fi
check_eq "W1 restarted frame geometry" "$(geom_of "$FW1")" "300x180+200+150"
check_eq "W1 restarted client geometry" "$(geom_at "$W1")" "200,170,300,160"
check_eq "W1 active after restart" "$(active_window)" "$W1"

# Off-desktop and minimized clients survive quit/restart with their state.
start_client MOVE 600 100
W2=$LAST_WIN
sleep 0.5
FW2=$(frame_of "$W2")
if [ -n "$FW2" ]; then pass "W2 framed"; else fail "W2 has no frame"; fi
check_eq "W2 initial frame geometry" "$(geom_of "$FW2")" "300x180+600+100"
keys_shift 2
sleep 0.4
check_eq "W2 moved desktop" "$(win_desktop "$W2")" "1"
check_eq "W2 off-desktop map state" "$(map_of "$W2")" "0"
check_eq "W2 off-desktop frame map state" "$(map_of "$FW2")" "0"
check_eq "W2 move focus falls back to W1" "$(active_window)" "$W1"

start_client MINIMIZED 350 300
W3=$LAST_WIN
sleep 0.5
FW3=$(frame_of "$W3")
if [ -n "$FW3" ]; then pass "W3 framed"; else fail "W3 has no frame"; fi
check_eq "W3 initial frame geometry" "$(geom_of "$FW3")" "300x180+350+300"
keys m
sleep 0.4
check_eq "W3 hidden state" "$(state_present "$W3" _NET_WM_STATE_HIDDEN)" "yes"
check_eq "W3 minimized map state" "$(map_of "$W3")" "0"
check_eq "W3 minimized frame map state" "$(map_of "$FW3")" "0"
check_eq "W3 minimize focus falls back to W1" "$(active_window)" "$W1"

keys_shift q
if wait_pid_exit "$WPID" 50; then pass "wm exited on extended clean quit"; else fail "wm did not exit on extended clean quit"; kill "$WPID" 2>/dev/null || true; fi
sleep 0.3
check_eq "W1 survives extended clean quit mapped" "$(map_of "$W1")" "2"
check_eq "W1 geometry preserved after extended clean quit" "$(geom_at "$W1")" "200,170,300,160"
check_eq "W1 frame removed after extended clean quit" "$(tree_line "$FW1")" ""
check_eq "W2 frame removed after extended clean quit" "$(tree_line "$FW2")" ""
check_eq "W3 frame removed after extended clean quit" "$(tree_line "$FW3")" ""
check_eq "W2 survives extended clean quit unmapped" "$(map_of "$W2")" "0"
check_eq "W2 root geometry preserved" "$(geom_of "$W2")" "300x160+600+120"
check_eq "W2 direct root child after extended clean quit" "$(frame_of "$W2")" ""
check_eq "W3 survives extended clean quit unmapped" "$(map_of "$W3")" "0"
check_eq "W3 root geometry preserved" "$(geom_of "$W3")" "300x160+350+320"
check_eq "W3 direct root child after extended clean quit" "$(frame_of "$W3")" ""

# Restart adopts visible, off-desktop, and hidden clients with geometry/state.
start_wm "$BASE/wm3.log"
sleep 0.5
FW1=$(frame_of "$W1")
FW2=$(frame_of "$W2")
FW3=$(frame_of "$W3")
if [ -n "$FW1" ] && [ -n "$FW2" ] && [ -n "$FW3" ]; then pass "all clients re-framed after extended restart"; else fail "missing frame after extended restart (W1='$FW1' W2='$FW2' W3='$FW3')"; fi
check_eq "W1 adopted frame geometry" "$(geom_of "$FW1")" "300x180+200+150"
check_eq "W1 adopted client geometry" "$(geom_at "$W1")" "200,170,300,160"
check_eq "W1 adopted map state" "$(map_of "$W1")" "2"
check_eq "W1 active after extended restart" "$(active_window)" "$W1"
check_eq "W2 adopted frame geometry" "$(geom_of "$FW2")" "300x180+600+100"
check_eq "W2 adopted desktop" "$(win_desktop "$W2")" "1"
check_eq "W2 adopted map state" "$(map_of "$W2")" "0"
check_eq "W2 adopted frame map state" "$(map_of "$FW2")" "0"
check_eq "W3 adopted frame geometry" "$(geom_of "$FW3")" "300x180+350+300"
check_eq "W3 adopted desktop" "$(win_desktop "$W3")" "0"
check_eq "W3 adopted map state" "$(map_of "$W3")" "0"
check_eq "W3 adopted frame map state" "$(map_of "$FW3")" "0"
check_eq "W3 adopted hidden state" "$(state_present "$W3" _NET_WM_STATE_HIDDEN)" "yes"

# Activation restores a hidden adopted client without losing its geometry.
xdotool windowactivate --sync "$W3"
sleep 0.5
check_eq "W3 restored map state" "$(map_of "$W3")" "2"
check_eq "W3 restored frame map state" "$(map_of "$FW3")" "2"
check_eq "W3 hidden state cleared" "$(state_present "$W3" _NET_WM_STATE_HIDDEN)" "no"
check_eq "W3 restored active" "$(active_window)" "$W3"
check_eq "W3 restored frame geometry" "$(geom_of "$FW3")" "300x180+350+300"
check_eq "W3 restored client geometry" "$(geom_at "$W3")" "350,320,300,160"

xdotool windowactivate --sync "$W1"
sleep 0.4
check_eq "W1 active after activating W3" "$(active_window)" "$W1"

keys 2
sleep 0.4
check_eq "desktop switched to 1" "$(current_desktop)" "1"
check_eq "W2 mapped on its desktop" "$(map_of "$W2")" "2"
check_eq "W2 frame mapped on its desktop" "$(map_of "$FW2")" "2"
check_eq "W2 active on its desktop" "$(active_window)" "$W2"
keys 1
sleep 0.4
check_eq "desktop switched back to 0" "$(current_desktop)" "0"
check_eq "W1 mapped back on desktop 0" "$(map_of "$W1")" "2"
check_eq "W1 active back on desktop 0" "$(active_window)" "$W1"
check_eq "W2 unmapped after leaving its desktop" "$(map_of "$W2")" "0"

# Re-hide W3 so replacement preserves both hidden and off-desktop clients.
xdotool windowactivate --sync "$W3"
sleep 0.4
keys m
sleep 0.4
check_eq "W3 re-hidden before replace" "$(state_present "$W3" _NET_WM_STATE_HIDDEN)" "yes"
check_eq "W3 re-hidden map state before replace" "$(map_of "$W3")" "0"
check_eq "focus returns to W1 before replace" "$(active_window)" "$W1"

# --replace hands over sessions without losing geometry/state.
OLD_WPID=$WPID
start_wm "$BASE/wm4.log" --replace
if wait_pid_exit "$OLD_WPID" 60; then pass "old wm exited on replace"; else fail "old wm did not exit on replace"; kill "$OLD_WPID" 2>/dev/null || true; fi
if kill -0 "$WPID" 2>/dev/null; then pass "replacement wm alive"; else fail "replacement wm not alive"; fi
sleep 0.5
FW1=$(frame_of "$W1")
FW2=$(frame_of "$W2")
FW3=$(frame_of "$W3")
if [ -n "$FW1" ] && [ -n "$FW2" ] && [ -n "$FW3" ]; then pass "all clients re-framed after replace"; else fail "missing frame after replace (W1='$FW1' W2='$FW2' W3='$FW3')"; fi
check_eq "W1 replace frame geometry" "$(geom_of "$FW1")" "300x180+200+150"
check_eq "W1 replace client geometry" "$(geom_at "$W1")" "200,170,300,160"
check_eq "W1 replace map state" "$(map_of "$W1")" "2"
check_eq "W1 active after replace" "$(active_window)" "$W1"
check_eq "W2 replace frame geometry" "$(geom_of "$FW2")" "300x180+600+100"
check_eq "W2 replace desktop" "$(win_desktop "$W2")" "1"
check_eq "W2 replace map state" "$(map_of "$W2")" "0"
check_eq "W2 replace frame map state" "$(map_of "$FW2")" "0"
check_eq "W3 replace frame geometry" "$(geom_of "$FW3")" "300x180+350+300"
check_eq "W3 replace map state" "$(map_of "$W3")" "0"
check_eq "W3 replace frame map state" "$(map_of "$FW3")" "0"
check_eq "W3 replace hidden state" "$(state_present "$W3" _NET_WM_STATE_HIDDEN)" "yes"

keys 2
sleep 0.4
check_eq "replace desktop 1 current" "$(current_desktop)" "1"
check_eq "W2 mapped after replace desktop switch" "$(map_of "$W2")" "2"
check_eq "W2 frame mapped after replace desktop switch" "$(map_of "$FW2")" "2"
check_eq "W2 active after replace desktop switch" "$(active_window)" "$W2"
keys 1
sleep 0.4
check_eq "replace desktop 0 current" "$(current_desktop)" "0"
check_eq "W1 mapped after replace desktop return" "$(map_of "$W1")" "2"
check_eq "W1 active after replace desktop return" "$(active_window)" "$W1"
check_eq "W2 unmapped after replace desktop return" "$(map_of "$W2")" "0"

# Closing clients still works with the replacement WM.
xdotool windowactivate --sync "$W3"
sleep 0.4
keys q
sleep 0.4
check_eq "W3 closed after replace" "$(tree_line "$W3")" ""
check_eq "W3 frame closed after replace" "$(tree_line "$FW3")" ""
check_eq "focus falls back to W1 after closing W3" "$(active_window)" "$W1"

keys q
sleep 0.4
check_eq "W1 closed after replace" "$(tree_line "$W1")" ""
check_eq "W1 frame closed after replace" "$(tree_line "$FW1")" ""

keys 2
sleep 0.4
check_eq "W2 mapped on desktop 1 after closing W1" "$(map_of "$W2")" "2"
check_eq "W2 active on desktop 1 after closing W1" "$(active_window)" "$W2"
keys q
sleep 0.4
check_eq "W2 closed after replace" "$(tree_line "$W2")" ""
check_eq "W2 frame closed after replace" "$(tree_line "$FW2")" ""

keys_shift q
if wait_pid_exit "$WPID" 50; then pass "replacement wm exited on clean quit"; else fail "replacement wm did not exit on clean quit"; kill "$WPID" 2>/dev/null || true; fi

common_finish
