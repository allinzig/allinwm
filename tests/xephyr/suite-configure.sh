#!/usr/bin/env bash
set -u

SUITE=configure
source "$(dirname "$0")/common.sh"

cat >"$XDG_CONFIG_HOME/allinwm/allinwm.toml" <<'CFG'
[general]
default_layout = "floating"
CFG

start_wm "$BASE/allinwm.log"

# Unframed minimum size hint.
start_dialog MIN_UN 0 100 100 300 160 "typed csd min"
MIN_UN_W=$LAST_WIN
sleep 0.4
check_eq "unframed min initial geometry" "$(geom_at "$MIN_UN_W")" "362,220,300,180"
xdotool windowsize "$MIN_UN_W" 100 100
sleep 0.4
check_eq "unframed min hint clamps resize" "$(geom_at "$MIN_UN_W")" "362,220,250,180"

# Unframed maximum size hint.
start_dialog MAX_UN 0 100 100 300 160 "typed csd max"
MAX_UN_W=$LAST_WIN
sleep 0.4
check_eq "unframed max initial geometry" "$(geom_at "$MAX_UN_W")" "362,220,300,160"
xdotool windowsize "$MAX_UN_W" 600 500
sleep 0.4
check_eq "unframed max hint clamps resize" "$(geom_at "$MAX_UN_W")" "362,220,400,300"

# Unframed resize increments around the base size.
start_dialog INC_UN 0 100 100 300 200 "typed csd inc"
INC_UN_W=$LAST_WIN
sleep 0.4
check_eq "unframed inc initial geometry" "$(geom_at "$INC_UN_W")" "362,200,260,180"
xdotool windowsize "$INC_UN_W" 300 200
sleep 0.4
check_eq "unframed inc rounds to base+increment" "$(geom_at "$INC_UN_W")" "362,200,260,180"
xdotool windowsize "$INC_UN_W" 123 185
sleep 0.4
check_eq "unframed inc rounds smaller request" "$(geom_at "$INC_UN_W")" "362,200,110,180"

# Unframed aspect ratio constraint in both directions.
start_dialog ASP_UN 0 100 100 300 300 "typed csd aspect"
ASP_UN_W=$LAST_WIN
sleep 0.4
check_eq "unframed aspect initial geometry" "$(geom_at "$ASP_UN_W")" "362,150,400,300"
xdotool windowsize "$ASP_UN_W" 300 300
sleep 0.4
check_eq "unframed aspect min widens constraint" "$(geom_at "$ASP_UN_W")" "362,150,400,300"
xdotool windowsize "$ASP_UN_W" 500 300
sleep 0.4
check_eq "unframed aspect max narrows constraint" "$(geom_at "$ASP_UN_W")" "362,150,400,300"

# Framed minimum size hint accounts for the titlebar.
start_dialog MIN_FR 0 100 100 300 160 "typed min"
MIN_FR_W=$LAST_WIN
sleep 0.4
MIN_FR_F=$(frame_of "$MIN_FR_W")
if [ -n "$MIN_FR_F" ]; then pass "framed min window has a frame"; else fail "framed min window has no frame"; fi
check_eq "framed min initial frame" "$(geom_of "$MIN_FR_F")" "300x200+362+210"
check_eq "framed min initial client" "$(geom_at "$MIN_FR_W")" "362,230,300,180"
xdotool windowsize "$MIN_FR_W" 100 100
sleep 0.4
check_eq "framed min frame clamps request" "$(geom_of "$MIN_FR_F")" "250x200+362+210"
check_eq "framed min client clamps request" "$(geom_at "$MIN_FR_W")" "362,230,250,180"

# NorthEast gravity keeps the right edge fixed on width change and top fixed.
start_dialog GRAV_NE 0 100 100 300 160 "typed grav3"
GRAV_W=$LAST_WIN
sleep 0.4
GRAV_F=$(frame_of "$GRAV_W")
if [ -n "$GRAV_F" ]; then pass "gravity window has a frame"; else fail "gravity window has no frame"; fi
check_eq "gravity initial frame" "$(geom_of "$GRAV_F")" "300x180+362+210"
xdotool windowsize "$GRAV_W" 400 260
sleep 0.4
check_eq "gravity NE anchors right edge" "$(geom_of "$GRAV_F")" "400x280+262+210"
check_eq "gravity NE client geometry" "$(geom_at "$GRAV_W")" "262,230,400,260"

# Off-screen moves and oversized resizes are rescued into the work area.
start_dialog RESCUE 0 100 100 300 160 "typed"
RESCUE_W=$LAST_WIN
sleep 0.4
RESCUE_F=$(frame_of "$RESCUE_W")
if [ -n "$RESCUE_F" ]; then pass "rescue window has a frame"; else fail "rescue window has no frame"; fi
xdotool windowmove "$RESCUE_W" 1500 1200
sleep 0.4
check_eq "off-screen move rescued frame" "$(geom_of "$RESCUE_F")" "300x180+724+420"
check_eq "off-screen move rescued client" "$(geom_at "$RESCUE_W")" "724,440,300,160"
xdotool windowsize "$RESCUE_W" 2000 1200
sleep 0.4
check_eq "oversized resize rescued frame" "$(geom_of "$RESCUE_F")" "1024x600+0+0"
check_eq "oversized resize rescued client" "$(geom_at "$RESCUE_W")" "0,20,1024,580"

# Tiled clients ignore geometry and border requests.
start_client TILED 100 100
TILED_W=$LAST_WIN
sleep 0.4
TILED_F=$(frame_of "$TILED_W")
if [ -n "$TILED_F" ]; then pass "tiled window has a frame"; else fail "tiled window has no frame"; fi
check_eq "tiled initial frame" "$(geom_of "$TILED_F")" "300x180+100+100"
keys_shift m
state_has "$TILED_W" _NET_WM_STATE_MAXIMIZED_HORZ && pass "tiled maximized horz state" || fail "tiled missing maximized_horz state"
state_has "$TILED_W" _NET_WM_STATE_MAXIMIZED_VERT && pass "tiled maximized vert state" || fail "tiled missing maximized_vert state"
check_eq "maximized frame geometry" "$(geom_of "$TILED_F")" "1024x600+0+0"
check_eq "maximized client geometry" "$(geom_at "$TILED_W")" "0,20,1024,580"
TILED_FRAME_BEFORE=$(geom_of "$TILED_F")
TILED_CLIENT_BEFORE=$(geom_at "$TILED_W")
xdotool windowsize "$TILED_W" 200 100
sleep 0.4
xdotool windowmove "$TILED_W" 50 50
sleep 0.4
check_eq "tiled configure ignores resize frame" "$(geom_of "$TILED_F")" "$TILED_FRAME_BEFORE"
check_eq "tiled configure ignores move client" "$(geom_at "$TILED_W")" "$TILED_CLIENT_BEFORE"
state_has "$TILED_W" _NET_WM_STATE_MAXIMIZED_HORZ && pass "tiled state survives configure" || fail "tiled state lost after configure"

# Long title / state-marker updates keep window managed and layout intact.
start_client LONGTTL 100 100
LONG_W=$LAST_WIN
sleep 0.4
LONG_F=$(frame_of "$LONG_W")
if [ -n "$LONG_F" ]; then pass "long-title window has a frame"; else fail "long-title window has no frame"; fi
check_eq "long-title initial frame" "$(geom_of "$LONG_F")" "300x180+100+100"
check_eq "long-title initial client" "$(geom_at "$LONG_W")" "100,120,300,160"
LONG_TITLE="LONGTITLE-$(printf 'A%.0s' $(seq 1 220))-END"
xdotool set_window --name "$LONG_TITLE" "$LONG_W"
sleep 0.3
if [ -n "$(frame_of "$LONG_W")" ]; then pass "long-title retitle keeps frame"; else fail "long-title retitle lost frame"; fi
check_eq "long-title retitle keeps frame geometry" "$(geom_of "$LONG_F")" "300x180+100+100"
check_eq "long-title retitle keeps client geometry" "$(geom_at "$LONG_W")" "100,120,300,160"
xdotool windowactivate --sync "$LONG_W" >/dev/null 2>&1 || true
sleep 0.2
keys_shift m
state_has "$LONG_W" _NET_WM_STATE_MAXIMIZED_VERT && pass "long-title maximize state after retitle" || fail "long-title maximize missing state after retitle"
check_eq "long-title maximized frame after retitle" "$(geom_of "$LONG_F")" "1024x600+0+0"
check_eq "long-title maximized client after retitle" "$(geom_at "$LONG_W")" "0,20,1024,580"
keys_shift m
state_has "$LONG_W" _NET_WM_STATE_MAXIMIZED_VERT && fail "long-title restore still maximized" || pass "long-title restore cleared maximize state"
check_eq "long-title restored frame after title/state changes" "$(geom_of "$LONG_F")" "300x180+100+100"
check_eq "long-title restored client after title/state changes" "$(geom_at "$LONG_W")" "100,120,300,160"

common_finish
