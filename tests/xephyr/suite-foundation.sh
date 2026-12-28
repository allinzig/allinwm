#!/usr/bin/env bash
set -u

SUITE=foundation
source "$(dirname "$0")/common.sh"

start_wm "$BASE/allinwm.log"

prop_val() { xprop -root -notype "$1" 2>/dev/null | sed -n 's/.*= //p' | head -1; }
prop_missing() { xprop -id "$1" -notype "$2" 2>&1 | grep -Fq 'not found' && echo yes || echo no; }
wm_state_of() { xprop -id "$1" -notype WM_STATE 2>/dev/null | tr '\n' ' '; }
frame_extents() { xprop -id "$1" -notype _NET_FRAME_EXTENTS 2>/dev/null | sed -n 's/.*= //p' | head -1; }
client_count() { xprop -root -notype _NET_CLIENT_LIST 2>/dev/null | head -1; }

# EWMH advertised surface: every implemented atom must be listed.
SUPPORTED=$(xprop -root -notype _NET_SUPPORTED 2>/dev/null)
for atom in \
  _NET_SUPPORTED _NET_SUPPORTING_WM_CHECK _NET_WM_NAME _NET_WM_WINDOW_TYPE _NET_WORKAREA \
  _NET_WM_STATE _NET_WM_STATE_MAXIMIZED_VERT _NET_WM_STATE_MAXIMIZED_HORZ _NET_WM_STATE_FULLSCREEN \
  _NET_WM_STATE_HIDDEN _NET_WM_STATE_ABOVE _NET_NUMBER_OF_DESKTOPS _NET_CURRENT_DESKTOP \
  _NET_WM_DESKTOP _NET_CLIENT_LIST _NET_CLIENT_LIST_STACKING _NET_ACTIVE_WINDOW _NET_CLOSE_WINDOW \
  _NET_WM_MOVERESIZE _NET_WM_SYNC_REQUEST _NET_WM_STATE_BELOW _NET_WM_STATE_MODAL \
  _NET_WM_STATE_STICKY _NET_WM_STATE_SKIP_TASKBAR _NET_WM_STATE_SKIP_PAGER \
  _NET_WM_STATE_SHADED _NET_WM_STATE_DEMANDS_ATTENTION _NET_WM_WINDOW_TYPE_TOOLBAR \
  _NET_WM_WINDOW_TYPE_MENU _NET_WM_WINDOW_TYPE_UTILITY _NET_WM_WINDOW_TYPE_DROPDOWN_MENU \
  _NET_WM_WINDOW_TYPE_TOOLTIP; do
  check_contains "_NET_SUPPORTED advertises $atom" "$SUPPORTED" "$atom"
done

# Supporting WM check and naming.
SUP=$(xprop -root -notype _NET_SUPPORTING_WM_CHECK 2>/dev/null | grep -o '0x[0-9a-fA-F]*' | head -1)
if [ -n "$SUP" ]; then pass "supporting wm check exists"; else fail "supporting wm check missing"; fi
CHECK_NAME=$(xprop -id "$SUP" -notype _NET_WM_NAME 2>/dev/null)
check_contains "supporting wm check name" "$CHECK_NAME" "AllinWM"
CHECK_SELF=$(xprop -id "$SUP" -notype _NET_SUPPORTING_WM_CHECK 2>/dev/null | grep -o '0x[0-9a-fA-F]*' | head -1)
check_eq "supporting wm check self reference" "$CHECK_SELF" "$SUP"

# Work area has one rectangle per desktop and starts at the full screen.
WA=$(workarea)
check_eq "workarea desktop count entries" "$(printf '%s' "$WA" | awk -F, '{print NF}')" "16"
check_contains "workarea initial origin" "$WA" "0, 0, 1024, 600"
check_eq "current desktop" "$(current_desktop)" "0"
check_eq "desktop count" "$(num_desktops)" "4"

# Normal managed client exposes WM_STATE, desktop, state, frame extents, lists.
start_client F_W1 100 100
W1=$LAST_WIN
sleep 0.5
F1=$(frame_of "$W1")
check_eq "W1 framed" "$([ -n "$F1" ] && echo yes || echo no)" "yes"
check_eq "W1 active" "$(active_window)" "$W1"
check_contains "W1 WM_STATE normal" "$(wm_state_of "$W1")" "Normal"
check_eq "W1 desktop" "$(win_desktop "$W1")" "0"
check_eq "W1 frame extents" "$(frame_extents "$W1")" "0, 0, 20, 0"
check_not_contains "W1 initial state empty" "$(xprop -id "$W1" -notype _NET_WM_STATE 2>/dev/null)" "_NET_WM_STATE_"
check_contains "W1 in client list" "$(client_count)" "$W1"

STACK_LIST=$(xprop -root -notype _NET_CLIENT_LIST_STACKING 2>/dev/null)
check_contains "W1 in stacking list" "$STACK_LIST" "$W1"

# Minimize => Iconic WM_STATE and hidden state.
keys m
sleep 0.45
state_has "$W1" _NET_WM_STATE_HIDDEN && pass "W1 hidden state after minimize" || fail "W1 missing hidden state after minimize"
check_contains "W1 WM_STATE iconic" "$(wm_state_of "$W1")" "Iconic"
"$BASE/bin/xcb_activate" "$W1" 2 0
sleep 0.4
check_contains "W1 WM_STATE normal after restore" "$(wm_state_of "$W1")" "Normal"
check_eq "W1 active after restore" "$(active_window)" "$W1"

# Fullscreen state and frame extents.
keys f
sleep 0.4
state_has "$W1" _NET_WM_STATE_FULLSCREEN && pass "W1 fullscreen state" || fail "W1 missing fullscreen state"
check_eq "W1 fullscreen extents" "$(frame_extents "$W1")" "0, 0, 0, 0"
check_eq "W1 fullscreen geometry" "$(geom_at "$W1")" "0,0,1024,600"
keys f
sleep 0.4
check_eq "W1 restored extents" "$(frame_extents "$W1")" "0, 0, 20, 0"

# Initial fullscreen client state from _NET_WM_STATE.
start_dialog F_FS "$W1" 100 100 300 200 fullscreen
FS=$LAST_WIN
sleep 0.5
state_has "$FS" _NET_WM_STATE_FULLSCREEN && pass "FS initial fullscreen state" || fail "FS missing initial fullscreen state"
check_eq "FS initial fullscreen geometry" "$(geom_at "$FS")" "0,0,1024,600"
check_eq "FS initial fullscreen extents" "$(frame_extents "$FS")" "0, 0, 0, 0"
keys q
sleep 0.35

# Initial sticky client state and desktop.
start_dialog F_ST "$W1" 10 10 200 120 sticky
ST=$LAST_WIN
sleep 0.5
state_has "$ST" _NET_WM_STATE_STICKY && pass "ST sticky state" || fail "ST missing sticky state"
check_eq "ST desktop sticky" "$(win_desktop "$ST")" "4294967295"
keys q
sleep 0.35

# Initial hidden + urgent client stays hidden and demands attention until activated.
start_dialog F_HU "$W1" 10 10 200 120 "hidden urgent"
HU=$LAST_WIN
sleep 0.5
check_eq "HU hidden map state" "$(map_of "$HU")" "0"
state_has "$HU" _NET_WM_STATE_HIDDEN && pass "HU hidden state" || fail "HU missing hidden state"
state_has "$HU" _NET_WM_STATE_DEMANDS_ATTENTION && pass "HU demands attention" || fail "HU missing demands attention"
check_eq "HU WM_STATE iconic" "$(wm_state_of "$HU" | grep -q Iconic && echo yes || echo no)" "yes"
"$BASE/bin/xcb_activate" "$HU" 2 0
sleep 0.5
check_eq "HU mapped after activation" "$(map_of "$HU")" "2"
state_has "$HU" _NET_WM_STATE_HIDDEN && fail "HU hidden retained after activation" || pass "HU hidden cleared"
state_has "$HU" _NET_WM_STATE_DEMANDS_ATTENTION && fail "HU attention retained after activation" || pass "HU attention cleared"
keys q
sleep 0.35

# External unmap withdraws cleanly and clears per-client EWMH props when last.
xdotool windowunmap "$W1"
sleep 0.5
check_eq "W1 external unmap map state" "$(map_of "$W1")" "0"
check_eq "W1 external unmap frame removed" "$(frame_of "$W1")" ""
check_eq "W1 external unmap WM_STATE withdrawn" "$(wm_state_of "$W1" | grep -q Withdrawn && echo yes || echo no)" "yes"
check_eq "W1 external unmap desktop removed" "$(prop_missing "$W1" _NET_WM_DESKTOP)" "yes"
check_eq "W1 external unmap state removed" "$(prop_missing "$W1" _NET_WM_STATE)" "yes"
check_eq "W1 external unmap extents removed" "$(prop_missing "$W1" _NET_FRAME_EXTENTS)" "yes"
check_eq "W1 external unmap removed from client list" "$(client_count | grep -Fq "$W1" && echo yes || echo no)" "no"
check_eq "W1 external unmap active cleared" "$(active_window)" "0x0"

# Close request handling via _NET_CLOSE_WINDOW / xdotool windowclose.
start_client F_W2 200 150
W2=$LAST_WIN
sleep 0.5
check_eq "W2 active" "$(active_window)" "$W2"
xdotool windowclose "$W2"
sleep 0.45
check_eq "W2 closed removed" "$(tree_line "$W2")" ""

common_finish
