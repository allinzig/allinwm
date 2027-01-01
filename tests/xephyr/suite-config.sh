#!/usr/bin/env bash
set -u

SUITE=config
source "$(dirname "$0")/common.sh"

CONFIG="$XDG_CONFIG_HOME/allinwm/allinwm.toml"

cat >"$CONFIG" <<'CFG'
[general]
desktops = 4
focus_color = "0x112233"
normal_color = "0x445566"
border_width = 3
focus_follows_mouse = false
CFG

start_wm "$BASE/allinwm.log"
check_eq "initial desktop count" "$(num_desktops)" "4"

start_client CFG_WIN 200 150
W=$LAST_WIN
sleep 0.5
FRAME=$(frame_of "$W")
if [ -n "$FRAME" ]; then pass "config window framed"; else fail "config window has no frame"; fi
check_eq "initial frame border width" "$(border_bw "$FRAME")" "3"
check_eq "initial client border width" "$(border_bw "$W")" "0"
check_eq "initial active window" "$(active_window)" "$W"
FX=$(win_geom_part "$FRAME" 3)
FY=$(win_geom_part "$FRAME" 4)
check_eq "initial focus frame color" "$(pixel_at $((FX + 5)) $((FY + 5)))" "112233"

keys_shift 4
keys 4
sleep 0.4
check_eq "moved window current desktop" "$(current_desktop)" "3"
check_eq "moved window desktop" "$(win_desktop "$W")" "3"
check_eq "moved window mapped" "$(map_of "$W")" "2"

log_start() { LOG_START_LINE=$(wc -l < "$BASE/allinwm.log"); }
log_since() { tail -n "+$((LOG_START_LINE + 1))" "$BASE/allinwm.log"; }

# Valid reload: shrink desktops and update colors/borders.
cat >"$CONFIG" <<'CFG'
[general]
desktops = 2
focus_color = "0xabcdef"
normal_color = "0x123456"
border_width = 2
focus_follows_mouse = false
CFG
log_start
reload
check_eq "valid reload desktop count" "$(num_desktops)" "2"
check_eq "valid reload current desktop" "$(current_desktop)" "1"
check_eq "valid reload window desktop" "$(win_desktop "$W")" "1"
check_eq "valid reload window mapped" "$(map_of "$W")" "2"
check_eq "valid reload active window" "$(active_window)" "$W"
check_eq "valid reload frame border width" "$(border_bw "$FRAME")" "2"
check_eq "valid reload client border width" "$(border_bw "$W")" "0"
check_contains "valid reload summary" "$(log_since)" \
  "config reloaded (terminal=xterm -fa Monospace -fs 10, desktops=2, gap=0, status=ok: config loaded)"
FX=$(win_geom_part "$FRAME" 3)
FY=$(win_geom_part "$FRAME" 4)
check_eq "valid reload focus frame color" "$(pixel_at $((FX + 5)) $((FY + 5)))" "abcdef"

# Invalid reload: bad TOML value must keep previous config (atomic).
cat >"$CONFIG" <<'CFG'
[general]
desktops = 99
focus_color = "not-a-color"
CFG
log_start
reload
LOG=$(log_since)
check_contains "invalid reload rejected" "$LOG" "config reload failed; keeping previous config"
check_eq "invalid reload desktop count unchanged" "$(num_desktops)" "2"
check_eq "invalid reload current desktop unchanged" "$(current_desktop)" "1"
check_eq "invalid reload window desktop unchanged" "$(win_desktop "$W")" "1"
check_eq "invalid reload frame border width unchanged" "$(border_bw "$FRAME")" "2"
FX=$(win_geom_part "$FRAME" 3)
FY=$(win_geom_part "$FRAME" 4)
check_eq "invalid reload focus frame color unchanged" "$(pixel_at $((FX + 5)) $((FY + 5)))" "abcdef"

# Invalid bind reload: duplicate/conflicting bind must keep previous bindings.
cat >"$CONFIG" <<'CFG'
[general]
desktops = 2
focus_color = "0xabcdef"
normal_color = "0x123456"
border_width = 2
focus_follows_mouse = false

[binds]
minimize = "Mod4+Shift+n"
quit = "Mod4+Shift+n"
CFG
log_start
reload
LOG=$(log_since)
check_contains "invalid bind reload rejected" "$LOG" "config reload failed; keeping previous config"
check_eq "invalid bind reload desktop count unchanged" "$(num_desktops)" "2"
check_eq "invalid bind reload active window unchanged" "$(active_window)" "$W"

# Rebound key works after valid reload.
cat >"$CONFIG" <<'CFG'
[general]
desktops = 2
focus_color = "0xabcdef"
normal_color = "0x123456"
border_width = 2
focus_follows_mouse = false

[binds]
terminal = "Mod4+Return"
close = "Mod4+q"
quit = "Mod4+Shift+q"
minimize = "Mod4+Shift+n"
toggle_maximize = "Mod4+Shift+m"
fullscreen = "Mod4+f"
cycle_next = "Mod4+Tab"
cycle_prev = "Mod4+Shift+Tab"
show_shortcuts = "Mod4+F1"
open_actions = "Mod4+a"
open_switcher = "Mod4+p"
launcher = "Mod4+d"
reload_config = "Mod4+Shift+c"
ws_next = "Mod4+Control+Right"
ws_prev = "Mod4+Control+Left"
move_to_ws_next = "Mod4+Control+Shift+Right"
move_to_ws_prev = "Mod4+Control+Shift+Left"
ws_1 = "Mod4+1"
ws_2 = "Mod4+2"
ws_3 = "Mod4+3"
ws_4 = "Mod4+4"
ws_5 = "Mod4+5"
ws_6 = "Mod4+6"
ws_7 = "Mod4+7"
ws_8 = "Mod4+8"
ws_9 = "Mod4+9"
move_to_ws_1 = "Mod4+Shift+1"
move_to_ws_2 = "Mod4+Shift+2"
move_to_ws_3 = "Mod4+Shift+3"
move_to_ws_4 = "Mod4+Shift+4"
move_to_ws_5 = "Mod4+Shift+5"
move_to_ws_6 = "Mod4+Shift+6"
move_to_ws_7 = "Mod4+Shift+7"
move_to_ws_8 = "Mod4+Shift+8"
move_to_ws_9 = "Mod4+Shift+9"
CFG
log_start
reload
check_contains "rebind reload summary" "$(log_since)" \
  "config reloaded (terminal=xterm -fa Monospace -fs 10, desktops=2, gap=0, status=ok: config loaded)"

keys m
sleep 0.45
state_has "$W" _NET_WM_STATE_HIDDEN && fail "old minimize binding still active after rebind" || pass "old minimize binding inactive after rebind"
check_eq "old minimize binding did not unmap frame" "$(map_of "$FRAME")" "2"

xdotool keydown Super_L
xdotool keydown Shift_L
xdotool key n
xdotool keyup Shift_L
xdotool keyup Super_L
sleep 0.45
state_has "$W" _NET_WM_STATE_HIDDEN && pass "rebound minimize binding minimized window" || fail "rebound minimize binding did not minimize"
check_eq "rebound minimize binding unmapped frame" "$(map_of "$FRAME")" "0"
xdotool windowactivate --sync "$W"
sleep 0.5
check_eq "rebound minimize binding restored frame" "$(map_of "$FRAME")" "2"
state_has "$W" _NET_WM_STATE_HIDDEN && fail "rebound minimize restore left hidden state" || pass "rebound minimize restore cleared hidden state"

# A subsequent reload with defaults (no binds section) restores the original minimize binding.
cat >"$CONFIG" <<'CFG'
[general]
desktops = 2
focus_color = "0xabcdef"
normal_color = "0x123456"
border_width = 2
focus_follows_mouse = false
CFG
log_start
reload
check_contains "default-restore reload summary" "$(log_since)" \
  "config reloaded (terminal=xterm -fa Monospace -fs 10, desktops=2, gap=0, status=ok: config loaded)"
keys m
sleep 0.45
state_has "$W" _NET_WM_STATE_HIDDEN && pass "default minimize binding restored after reload" || fail "default minimize binding not restored after reload"
xdotool windowactivate --sync "$W"
sleep 0.5

common_finish
