#!/usr/bin/env bash
set -u

SUITE=lifecycle
source "$(dirname "$0")/common.sh"

cat >"$XDG_CONFIG_HOME/allinwm/allinwm.toml" <<'CFG'
[general]
default_layout = "floating"
CFG

start_wm "$BASE/allinwm.log"

# Framed window: placement, maximize/restore, fullscreen/restore, unmap cleanup.
start_client LIFE_W1 200 150
W1=$LAST_WIN
sleep 0.5
F1=$(frame_of "$W1")
if [ -n "$F1" ]; then pass "W1 framed"; else fail "W1 has no frame"; fi
check_eq "W1 frame geometry" "$(geom_of "$F1")" "300x180+200+150"
check_eq "W1 client geometry" "$(geom_at "$W1")" "200,170,300,160"
check_eq "W1 active" "$(active_window)" "$W1"

keys_shift m
sleep 0.4
check_eq "W1 maximized frame" "$(geom_of "$F1")" "1024x600+0+0"
check_eq "W1 maximized client" "$(geom_at "$W1")" "0,20,1024,580"
state_has "$W1" _NET_WM_STATE_MAXIMIZED_VERT && pass "W1 max vert state" || fail "W1 missing max vert"
state_has "$W1" _NET_WM_STATE_MAXIMIZED_HORZ && pass "W1 max horz state" || fail "W1 missing max horz"

keys_shift m
sleep 0.4
check_eq "W1 restored frame" "$(geom_of "$F1")" "300x180+200+150"
check_eq "W1 restored client" "$(geom_at "$W1")" "200,170,300,160"
state_has "$W1" _NET_WM_STATE_MAXIMIZED_VERT && fail "W1 retained max vert" || pass "W1 max vert cleared"
state_has "$W1" _NET_WM_STATE_MAXIMIZED_HORZ && fail "W1 retained max horz" || pass "W1 max horz cleared"

keys f
sleep 0.4
check_eq "W1 fullscreen frame" "$(geom_of "$F1")" "1024x600+0+0"
check_eq "W1 fullscreen client" "$(geom_at "$W1")" "0,0,1024,600"
state_has "$W1" _NET_WM_STATE_FULLSCREEN && pass "W1 fullscreen state" || fail "W1 missing fullscreen state"

keys f
sleep 0.4
check_eq "W1 fullscreen restored frame" "$(geom_of "$F1")" "300x180+200+150"
check_eq "W1 fullscreen restored client" "$(geom_at "$W1")" "200,170,300,160"
state_has "$W1" _NET_WM_STATE_FULLSCREEN && fail "W1 retained fullscreen state" || pass "W1 fullscreen state cleared"

keys f
sleep 0.4
xdotool windowunmap "$W1"
sleep 0.5
check_eq "W1 externally unmapped map state" "$(map_of "$W1")" "0"
check_eq "W1 externally unmapped geometry restored" "$(geom_at "$W1")" "200,170,300,160"
check_eq "W1 externally unmapped frame" "$(frame_of "$W1")" ""
check_eq "W1 externally unmapped active" "$(active_window)" "0x0"

# CSD window: unframed tiled transitions return to the original geometry.
start_client LIFE_W2 500 300 csd
W2=$LAST_WIN
sleep 0.5
check_eq "W2 CSD no frame" "$(frame_of "$W2")" ""
check_eq "W2 CSD geometry" "$(geom_at "$W2")" "500,300,300,160"
check_eq "W2 active" "$(active_window)" "$W2"

keys_shift m
sleep 0.4
check_eq "W2 maximized" "$(geom_at "$W2")" "0,0,1024,600"
keys_shift m
sleep 0.4
check_eq "W2 maximized restored" "$(geom_at "$W2")" "500,300,300,160"

keys f
sleep 0.4
check_eq "W2 fullscreen" "$(geom_at "$W2")" "0,0,1024,600"
keys f
sleep 0.4
check_eq "W2 fullscreen restored" "$(geom_at "$W2")" "500,300,300,160"

# Framed minimize via keyboard and activation restore.
start_client LIFE_W3 80 80
W3=$LAST_WIN
sleep 0.5
F3=$(frame_of "$W3")
check_eq "W3 frame geometry" "$(geom_of "$F3")" "300x180+80+80"
check_eq "W3 client geometry" "$(geom_at "$W3")" "80,100,300,160"
check_eq "W3 active" "$(active_window)" "$W3"

keys m
sleep 0.45
state_has "$W3" _NET_WM_STATE_HIDDEN && pass "W3 hidden state" || fail "W3 missing hidden state"
check_eq "W3 minimized frame map" "$(map_of "$F3")" "0"
check_eq "W3 minimized focus falls back" "$(active_window)" "$W2"

xdotool windowactivate --sync "$W3"
sleep 0.5
check_eq "W3 restored frame map" "$(map_of "$F3")" "2"
check_eq "W3 restored active" "$(active_window)" "$W3"
state_has "$W3" _NET_WM_STATE_HIDDEN && fail "W3 retained hidden state" || pass "W3 hidden state cleared"

# Minimize button click.
FX=$(win_geom_part "$F3" 3)
FY=$(win_geom_part "$F3" 4)
FW=$(win_geom_part "$F3" 1)
xdotool mousemove --sync $((FX + FW - 60)) $((FY + 10)) click 1
sleep 0.45
state_has "$W3" _NET_WM_STATE_HIDDEN && pass "W3 minimize button hidden state" || fail "W3 minimize button did not hide"
check_eq "W3 minimize button frame map" "$(map_of "$F3")" "0"
xdotool windowactivate --sync "$W3"
sleep 0.5
check_eq "W3 minimize button restored map" "$(map_of "$F3")" "2"

# Maximize button click and restore via the same button.
FX=$(win_geom_part "$F3" 3)
FY=$(win_geom_part "$F3" 4)
FW=$(win_geom_part "$F3" 1)
xdotool mousemove --sync $((FX + FW - 36)) $((FY + 10)) click 1
sleep 0.45
check_eq "W3 max button frame" "$(geom_of "$F3")" "1024x600+0+0"
check_eq "W3 max button client" "$(geom_at "$W3")" "0,20,1024,580"
state_has "$W3" _NET_WM_STATE_MAXIMIZED_HORZ && pass "W3 max button max horz" || fail "W3 max button missing max horz"
state_has "$W3" _NET_WM_STATE_MAXIMIZED_VERT && pass "W3 max button max vert" || fail "W3 max button missing max vert"

FX=$(win_geom_part "$F3" 3)
FY=$(win_geom_part "$F3" 4)
FW=$(win_geom_part "$F3" 1)
xdotool mousemove --sync $((FX + FW - 36)) $((FY + 10)) click 1
sleep 0.45
check_eq "W3 max button restored frame" "$(geom_of "$F3")" "300x180+80+80"
check_eq "W3 max button restored client" "$(geom_at "$W3")" "80,100,300,160"
state_has "$W3" _NET_WM_STATE_MAXIMIZED_HORZ && fail "W3 retained max horz" || pass "W3 max horz cleared"
state_has "$W3" _NET_WM_STATE_MAXIMIZED_VERT && fail "W3 retained max vert" || pass "W3 max vert cleared"

# Close a CSD client.
xdotool windowclose "$W2"
sleep 0.5
check_eq "W2 closed tree line" "$(tree_line "$W2")" ""

# Last visible framed client minimizes to clear active window.
keys m
sleep 0.45
state_has "$W3" _NET_WM_STATE_HIDDEN && pass "W3 last hidden state" || fail "W3 last missing hidden state"
check_eq "W3 last minimized frame map" "$(map_of "$F3")" "0"
check_eq "W3 last minimized active" "$(active_window)" "0x0"
xdotool windowactivate --sync "$W3"
sleep 0.5
check_eq "W3 last restored frame map" "$(map_of "$F3")" "2"
check_eq "W3 last restored active" "$(active_window)" "$W3"

# Close button click removes client and frame.
FX=$(win_geom_part "$F3" 3)
FY=$(win_geom_part "$F3" 4)
FW=$(win_geom_part "$F3" 1)
xdotool mousemove --sync $((FX + FW - 12)) $((FY + 10)) click 1
sleep 0.5
check_eq "W3 close button client gone" "$(tree_line "$W3")" ""
check_eq "W3 close button frame gone" "$(tree_line "$F3")" ""

# Mod4 + left-drag moves a framed client from client content; plain clicks still focus and replay.
start_client LIFE_D1 100 100
D1=$LAST_WIN
start_client LIFE_D2 500 100
D2=$LAST_WIN
sleep 0.5
FD1=$(frame_of "$D1")
FD2=$(frame_of "$D2")
check_eq "D1 initial frame" "$(geom_of "$FD1")" "300x180+100+100"
check_eq "D2 initial frame" "$(geom_of "$FD2")" "300x180+500+100"
check_eq "D2 initial active" "$(active_window)" "$D2"

xdotool mousemove --sync 150 200 click 1
sleep 0.4
check_eq "D1 click active" "$(active_window)" "$D1"
check_eq "D1 click frame unchanged" "$(geom_of "$FD1")" "300x180+100+100"
check_contains "D1 click press replayed" "$(cat "$BASE/LIFE_D1.log")" "press event="

xdotool keydown Super_L
xdotool mousemove --sync 550 200
xdotool mousedown 1
xdotool mousemove 610 240
xdotool mouseup 1
xdotool keyup Super_L
sleep 0.5
check_eq "D2 Mod4 drag frame moved" "$(geom_of "$FD2")" "300x180+560+140"
check_eq "D2 Mod4 drag client moved" "$(geom_at "$D2")" "560,160,300,160"
check_eq "D2 Mod4 drag active" "$(active_window)" "$D2"
check_not_contains "D2 Mod4 drag press not replayed" "$(cat "$BASE/LIFE_D2.log")" "press event="

xdotool mousemove --sync 150 200 click 1
sleep 0.4
check_eq "D1 click after drag active" "$(active_window)" "$D1"
check_eq "D1 click after drag frame unchanged" "$(geom_of "$FD1")" "300x180+100+100"

# Mod4 + left-drag moves an unframed client (client-side/no-decorations) directly.
start_client LIFE_D3 150 350 motif
D3=$LAST_WIN
sleep 0.5
check_eq "D3 unframed no frame" "$(frame_of "$D3")" ""
check_eq "D3 unframed initial geometry" "$(geom_at "$D3")" "150,350,300,160"

xdotool keydown Super_L
xdotool mousemove --sync 200 400
xdotool mousedown 1
xdotool mousemove 260 440
xdotool mouseup 1
xdotool keyup Super_L
sleep 0.5
check_eq "D3 unframed Mod4 drag moved" "$(geom_at "$D3")" "210,390,300,160"
check_eq "D3 unframed Mod4 drag active" "$(active_window)" "$D3"
check_not_contains "D3 unframed Mod4 drag press not replayed" "$(cat "$BASE/LIFE_D3.log")" "press event="

# Mod4 + right-drag resizes a framed client from its bottom-right, keeping top-left fixed.
xdotool keydown Super_L
xdotool mousemove --sync 650 250
xdotool mousedown 3
xdotool mousemove 710 290
xdotool mouseup 3
xdotool keyup Super_L
sleep 0.5
check_eq "D2 Mod4 right-drag resized frame" "$(geom_of "$FD2")" "360x220+560+140"
check_eq "D2 Mod4 right-drag resized client" "$(geom_at "$D2")" "560,160,360,200"
check_not_contains "D2 Mod4 right-drag press not replayed" "$(cat "$BASE/LIFE_D2.log")" "press event="

# Mod4 + right-drag on the titlebar resizes the same way.
xdotool keydown Super_L
xdotool mousemove --sync 650 150
xdotool mousedown 3
xdotool mousemove 690 180
xdotool mouseup 3
xdotool keyup Super_L
sleep 0.5
check_eq "D2 titlebar Mod4 right-drag frame" "$(geom_of "$FD2")" "400x250+560+140"
check_eq "D2 titlebar Mod4 right-drag client" "$(geom_at "$D2")" "560,160,400,230"

# Right-drag without Mod4 does not resize.
xdotool mousemove --sync 650 250
xdotool mousedown 3
xdotool mousemove 690 280
xdotool mouseup 3
sleep 0.5
check_eq "D2 plain right-drag unchanged" "$(geom_of "$FD2")" "400x250+560+140"

# Mod4 + right-drag resizes an unframed client directly.
xdotool keydown Super_L
xdotool mousemove --sync 300 450
xdotool mousedown 3
xdotool mousemove 360 490
xdotool mouseup 3
xdotool keyup Super_L
sleep 0.5
check_eq "D3 unframed Mod4 right-drag resized" "$(geom_at "$D3")" "210,390,360,200"
check_not_contains "D3 unframed Mod4 right-drag press not replayed" "$(cat "$BASE/LIFE_D3.log")" "press event="

common_finish
