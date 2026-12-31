#!/usr/bin/env bash
set -u

SUITE=dialogs
source "$(dirname "$0")/common.sh"

cat >"$XDG_CONFIG_HOME/allinwm/allinwm.toml" <<'CFG'
[general]
default_layout = "floating"
CFG

start_wm "$BASE/allinwm.log"

start_client D_PARENT 200 150
W1=$LAST_WIN
start_client D_SIBLING 600 100
W2=$LAST_WIN
sleep 0.5
F1=$(frame_of "$W1")
F2=$(frame_of "$W2")
check_eq "parent frame initial" "$(geom_of "$F1")" "300x180+200+150"
check_eq "sibling frame initial" "$(geom_of "$F2")" "300x180+600+100"

xdotool windowactivate --sync "$W1"
sleep 0.4
check_eq "parent active before dialog" "$(active_window)" "$W1"
check_eq "parent focus color before dialog" "$(pixel_at 205 155)" "4a90d9"
check_eq "sibling normal color before dialog" "$(pixel_at 605 105)" "2d2d2d"

# Framed transient centers over the parent outer frame and takes focus.
start_dialog D_CHILD "$W1" 10 10 200 120
D1=$LAST_WIN
sleep 0.5
FD1=$(frame_of "$D1")
check_eq "framed dialog outer centered" "$(geom_of "$FD1")" "200x140+250+170"
check_eq "framed dialog client centered" "$(geom_at "$D1")" "250,190,200,120"
check_eq "framed dialog active" "$(active_window)" "$D1"
check_eq "framed dialog titlebar focus color" "$(pixel_at 255 175)" "4a90d9"
check_eq "parent reverted to normal color" "$(pixel_at 205 155)" "2d2d2d"
check_eq "sibling remains normal color" "$(pixel_at 605 105)" "2d2d2d"

keys q
sleep 0.4
check_eq "closed dialog frame gone" "$(frame_of "$D1")" ""
check_eq "focus restored to parent after close" "$(active_window)" "$W1"
check_eq "parent focus color restored" "$(pixel_at 205 155)" "4a90d9"

# Unparented typed dialog centers in the focused work area.
start_dialog D_TYPED 0 10 10 200 120 typed
D2=$LAST_WIN
sleep 0.5
FD2=$(frame_of "$D2")
check_eq "typed dialog outer centered" "$(geom_of "$FD2")" "200x140+412+230"
check_eq "typed dialog client centered" "$(geom_at "$D2")" "412,250,200,120"
check_eq "typed dialog active" "$(active_window)" "$D2"
keys q
sleep 0.4
check_eq "typed dialog closed focus restored" "$(active_window)" "$W1"

# CSD transient is not framed and centers using client height.
start_dialog D_CSD "$W1" 10 10 200 120 csd
DCSD=$LAST_WIN
sleep 0.5
check_eq "CSD dialog has no frame" "$(frame_of "$DCSD")" ""
check_eq "CSD dialog client centered" "$(geom_at "$DCSD")" "250,180,200,120"
check_eq "CSD dialog mapped" "$(map_of "$DCSD")" "2"
check_eq "CSD dialog active" "$(active_window)" "$DCSD"
keys q
sleep 0.4
check_eq "CSD dialog closed focus restored" "$(active_window)" "$W1"

# Parent near an edge clamps the dialog inside monitor bounds.
start_client D_EDGE 750 500
W3=$LAST_WIN
sleep 0.5
F3=$(frame_of "$W3")
check_eq "edge parent frame" "$(geom_of "$F3")" "300x180+724+420"
check_eq "edge parent active" "$(active_window)" "$W3"

start_dialog D_CLAMP "$W3" 20 20 300 160
D3=$LAST_WIN
sleep 0.5
FD3=$(frame_of "$D3")
check_eq "edge dialog outer clamped" "$(geom_of "$FD3")" "300x180+724+420"
check_eq "edge dialog client clamped" "$(geom_at "$D3")" "724,440,300,160"
keys q
sleep 0.4

# Bottom dock strut shrinks the work area used for clamping.
start_dock D_DOCK 0 500 1024 100 100
DOCK=$LAST_WIN
sleep 0.5
start_dialog D_STRUT "$W3" 20 20 300 160
D4=$LAST_WIN
sleep 0.5
FD4=$(frame_of "$D4")
check_eq "strut dialog outer clamped" "$(geom_of "$FD4")" "300x180+724+320"
check_eq "strut dialog client clamped" "$(geom_at "$D4")" "724,340,300,160"

# Clean quit releases framing but preserves visible geometry; restart adopts it.
keys_shift q
sleep 0.6
check_eq "dialog survives clean quit mapped" "$(map_of "$D4")" "2"
check_eq "dialog client geometry preserved after quit" "$(geom_at "$D4")" "724,340,300,160"
check_eq "dialog frame removed after quit" "$(frame_of "$D4")" ""

start_wm "$BASE/allinwm.log"
sleep 0.5
FD4B=$(frame_of "$D4")
if [ -n "$FD4B" ]; then pass "adopted dialog framed"; else fail "adopted dialog missing frame"; fi
check_eq "adopted dialog geometry not recentered" "$(geom_of "$FD4B")" "300x180+724+320"
check_eq "adopted dialog client geometry" "$(geom_at "$D4")" "724,340,300,160"

common_finish
