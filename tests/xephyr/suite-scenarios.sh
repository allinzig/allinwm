#!/usr/bin/env bash
set -u

# Explicit named smoke scenarios requested by roadmap 6:
# startup, common shortcuts, multiple windows, workspace changes, reload, clean exit.
SUITE=scenarios
source "$(dirname "$0")/common.sh"

cat >"$XDG_CONFIG_HOME/allinwm/allinwm.toml" <<'CFG'
# explicit scenario config: keep legacy manual/floating placement assumptions stable
[general]
default_layout = "floating"
CFG

# --- Scenario: startup ---
start_wm "$BASE/wm.log"
start_client SCEN_A 200 150
WA=$LAST_WIN
sleep 0.5
FA=$(frame_of "$WA")
if [ -n "$FA" ]; then pass "startup: first client framed"; else fail "startup: first client not framed"; fi
check_eq "startup: managed frame geometry" "$(geom_of "$FA")" "300x180+200+150"
check_eq "startup: active window" "$(active_window)" "$WA"
check_eq "startup: WM owns supporting check" "$([ -n "$(xprop -root -notype _NET_SUPPORTING_WM_CHECK 2>/dev/null | grep -o '0x[0-9a-fA-F]*' | head -1)" ] && echo yes || echo no)" "yes"

# --- Scenario: multiple windows ---
start_client SCEN_B 500 100
WB=$LAST_WIN
sleep 0.5
FB=$(frame_of "$WB")
if [ -n "$FB" ]; then pass "multiple windows: second client framed"; else fail "multiple windows: second client not framed"; fi
check_eq "multiple windows: second frame geometry" "$(geom_of "$FB")" "300x180+500+100"
check_eq "multiple windows: second window active" "$(active_window)" "$WB"
check_eq "multiple windows: first window still mapped" "$(map_of "$WA")" "2"
check_eq "multiple windows: second window still mapped" "$(map_of "$WB")" "2"

# --- Scenario: CSD vs SSD consistency ---
start_client SCEN_CSD 120 360 csd
WCSD=$LAST_WIN
sleep 0.5
check_eq "csd/ssd: CSD client has no frame" "$(frame_of "$WCSD")" ""
check_eq "csd/ssd: CSD client mapped" "$(map_of "$WCSD")" "2"
check_eq "csd/ssd: CSD client active" "$(active_window)" "$WCSD"
check_eq "csd/ssd: SSD client still framed" "$(frame_of "$WB")" "$FB"
keys q
sleep 0.4
check_eq "csd/ssd: closing CSD restores SSD focus" "$(active_window)" "$WB"

# --- Scenario: common shortcuts (minimize/restore via Super+m) ---
keys m
sleep 0.45
check_eq "common shortcut minimize: hidden state" "$(state_present "$WB" _NET_WM_STATE_HIDDEN)" "yes"
check_eq "common shortcut minimize: frame unmapped" "$(map_of "$FB")" "0"
xdotool windowactivate --sync "$WB"
sleep 0.5
check_eq "common shortcut restore: frame mapped" "$(map_of "$FB")" "2"
check_eq "common shortcut restore: active window" "$(active_window)" "$WB"

# --- Scenario: workspace changes (switch/move via keyboard shortcuts) ---
# Super+2 switches to ws_2 (0-based desktop 1); Super+1 switches back to ws_1 (desktop 0).
keys 2
sleep 0.45
check_eq "workspace change: switched to desktop 1" "$(current_desktop)" "1"
keys 1
sleep 0.45
check_eq "workspace change: switched back to desktop 0" "$(current_desktop)" "0"
check_eq "workspace change: active window on desktop 0" "$(active_window)" "$WB"

# Super+Shift+2 moves focused window to ws_2 (desktop 1); focus falls back to WA on desktop 0.
keys_shift 2
sleep 0.45
check_eq "workspace change: moved window desktop" "$(win_desktop "$WB")" "1"
check_eq "workspace change: moved window unmapped on source desktop" "$(map_of "$WB")" "0"
check_eq "workspace change: focus fell back after move" "$(active_window)" "$WA"

keys 2
sleep 0.45
check_eq "workspace change: switched to moved window desktop" "$(current_desktop)" "1"
check_eq "workspace change: moved window visible/active on target desktop" "$(active_window)" "$WB"

# --- Scenario: reload (Super+Shift+c applies config) ---
cat >"$XDG_CONFIG_HOME/allinwm/allinwm.toml" <<'CFG'
# explicit scenario reload config
[general]
desktops = 5
border_width = 2
focus_color = "0xabcdef"
normal_color = "0x123456"
terminal = "true"
CFG
reload
check_eq "reload: desktop count updated" "$(num_desktops)" "5"
check_contains "reload: summary logged" "$(cat "$WM_LOG")" "config reloaded (terminal=true, desktops=5, gap=0, status=ok: config loaded)"
check_eq "reload: active window preserved" "$(active_window)" "$WB"

# --- Scenario: clean exit (Super+Shift+q) ---
keys_shift q
if wait_pid_exit "$WPID" 50; then pass "clean exit: wm exited on quit shortcut"; else fail "clean exit: wm did not exit on quit shortcut"; kill "$WPID" 2>/dev/null || true; fi
sleep 0.3
check_eq "clean exit: client remains mapped" "$(map_of "$WB")" "2"
check_eq "clean exit: frame removed" "$(tree_line "$FB")" ""
check_eq "clean exit: _NET_CLIENT_LIST cleared" "$(xprop -root -notype _NET_CLIENT_LIST 2>&1 | grep -Fq 'not found' && echo yes || echo no)" "yes"

common_finish
