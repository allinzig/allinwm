#!/usr/bin/env bash
set -u

SUITE=focus
source "$(dirname "$0")/common.sh"

cat >"$XDG_CONFIG_HOME/allinwm/allinwm.toml" <<'CFG'
[general]
default_layout = "floating"
CFG

input_focus() { "$BASE/bin/xcb_input_focus" 2>/dev/null; }

start_wm "$BASE/focus.log"

start_client F_W1 100 100
W1=$LAST_WIN
start_client F_W2 500 100
W2=$LAST_WIN
sleep 0.5
F1=$(frame_of "$W1")
F2=$(frame_of "$W2")
check_eq "W1 frame geometry" "$(geom_of "$F1")" "300x180+100+100"
check_eq "W2 frame geometry" "$(geom_of "$F2")" "300x180+500+100"

"$BASE/bin/xcb_activate" "$W1" 2 0
sleep 0.4
check_eq "pager activation focuses W1" "$(active_window)" "$W1"
check_eq "W1 focus title color" "$(pixel_at 105 105)" "4a90d9"
check_eq "W2 normal title color" "$(pixel_at 505 105)" "2d2d2d"
check_eq "W1 X input focus" "$(input_focus)" "$W1"

# Focus-stealing denial: source 1 with timestamp 0 while another client is focused.
"$BASE/bin/xcb_activate" "$W2" 1 0
sleep 0.4
check_eq "steal attempt leaves W1 active" "$(active_window)" "$W1"
check_eq "steal attempt sets demands-attention" "$(state_present "$W2" _NET_WM_STATE_DEMANDS_ATTENTION)" "yes"
check_eq "steal attempt marks W2 urgent color" "$(pixel_at 505 105)" "e0a000"
check_eq "W1 remains focused color" "$(pixel_at 105 105)" "4a90d9"

# Source 2 (pager) is allowed and clears urgency.
"$BASE/bin/xcb_activate" "$W2" 2 0
sleep 0.4
check_eq "pager activation focuses W2" "$(active_window)" "$W2"
check_eq "pager activation clears demands-attention" "$(state_present "$W2" _NET_WM_STATE_DEMANDS_ATTENTION)" "no"
check_eq "W2 focus title color after activation" "$(pixel_at 505 105)" "4a90d9"
check_eq "W2 X input focus after activation" "$(input_focus)" "$W2"

# Source 1 with an arbitrary stale timestamp is denied (focus-stealing prevention).
"$BASE/bin/xcb_activate" "$W1" 2 0
sleep 0.3
"$BASE/bin/xcb_activate" "$W2" 1 12345
sleep 0.4
check_eq "stale-timestamp source 1 activation denied" "$(active_window)" "$W1"
check_eq "stale-timestamp activation sets demands-attention" "$(state_present "$W2" _NET_WM_STATE_DEMANDS_ATTENTION)" "yes"

# Explicit modal transient blocks activation of its parent.
"$BASE/bin/xcb_activate" "$W1" 2 0
sleep 0.3
start_dialog F_MOD "$W1" 10 10 200 120 modal
MOD=$LAST_WIN
sleep 0.5
check_eq "modal dialog active on map" "$(active_window)" "$MOD"
check_eq "modal dialog X input focus" "$(input_focus)" "$MOD"
"$BASE/bin/xcb_activate" "$W1" 2 0
sleep 0.4
check_eq "modal blocks explicit parent activation" "$(active_window)" "$MOD"
check_eq "modal keeps X input focus" "$(input_focus)" "$MOD"
check_eq "blocked parent title color stays normal" "$(pixel_at 105 105)" "2d2d2d"
keys q
sleep 0.4
check_eq "modal frame removed after close" "$(frame_of "$MOD")" ""
check_eq "focus returns to parent after modal close" "$(active_window)" "$W1"
check_eq "parent focus title color restored" "$(pixel_at 105 105)" "4a90d9"

# Non-modal transient does not block explicit parent activation.
start_dialog F_T "$W1" 10 10 200 120
TR=$LAST_WIN
sleep 0.5
check_eq "nonmodal transient active on map" "$(active_window)" "$TR"
"$BASE/bin/xcb_activate" "$W1" 2 0
sleep 0.4
check_eq "nonmodal transient permits parent activation" "$(active_window)" "$W1"
"$BASE/bin/xcb_activate" "$TR" 2 0
sleep 0.4
keys q
sleep 0.4
check_eq "nonmodal transient closed" "$(frame_of "$TR")" ""
check_eq "focus returns to parent after transient close" "$(active_window)" "$W1"

# Focus falls back to another visible client when the focused client is minimized.
"$BASE/bin/xcb_activate" "$W1" 2 0
sleep 0.3
keys m
sleep 0.4
check_eq "minimized W1 hidden state" "$(state_present "$W1" _NET_WM_STATE_HIDDEN)" "yes"
check_eq "minimized W1 map state" "$(map_of "$F1")" "0"
check_eq "minimize falls back to visible W2" "$(active_window)" "$W2"
"$BASE/bin/xcb_activate" "$W1" 2 0
sleep 0.4
check_eq "activation restores W1 hidden state" "$(state_present "$W1" _NET_WM_STATE_HIDDEN)" "no"
check_eq "activation restores W1 map state" "$(map_of "$F1")" "2"
check_eq "activation restores W1 active" "$(active_window)" "$W1"

# Moving the focused window off-desktop transfers focus to the visible one.
"$BASE/bin/xcb_activate" "$W2" 2 0
sleep 0.3
keys_shift 2
sleep 0.4
check_eq "W2 moved to desktop 2" "$(win_desktop "$W2")" "1"
check_eq "W2 off-desktop map state" "$(map_of "$W2")" "0"
check_eq "off-desktop move falls back to W1" "$(active_window)" "$W1"

keys 2
sleep 0.4
check_eq "desktop 2 selected" "$(current_desktop)" "1"
check_eq "W2 active after desktop switch" "$(active_window)" "$W2"
check_eq "W2 mapped after desktop switch" "$(map_of "$W2")" "2"

# Minimizing the only visible client on a desktop clears active focus.
keys m
sleep 0.4
check_eq "minimizing sole client clears active window" "$(active_window)" "0x0"
keys 1
sleep 0.4
check_eq "desktop 1 selected" "$(current_desktop)" "0"
check_eq "desktop 1 restores W1 active" "$(active_window)" "$W1"

# InputHint false without WM_TAKE_FOCUS sets X input focus to None.
"$BASE/bin/xcb_activate" "$W1" 2 0
sleep 0.3
check_eq "precondition W1 input focus before no-input client" "$(input_focus)" "$W1"
start_dialog F_NF 0 100 100 200 120 "typed csd nofocus"
NF=$LAST_WIN
sleep 0.5
check_eq "no-input dialog active" "$(active_window)" "$NF"
check_eq "no-input dialog sets X input focus None" "$(input_focus)" "0x0"
keys q
sleep 0.4

# InputHint false with WM_TAKE_FOCUS sends the message without stealing X focus.
"$BASE/bin/xcb_activate" "$W1" 2 0
sleep 0.4
check_eq "precondition W1 input focus before take-focus client" "$(input_focus)" "$W1"
start_dialog F_TF 0 100 100 200 120 "typed csd nofocus takefocus"
TF=$LAST_WIN
sleep 0.5
check_eq "take-focus dialog active" "$(active_window)" "$TF"
check_eq "take-focus dialog preserves previous X input focus" "$(input_focus)" "$W1"
TF_LINE=$(grep -o 'take-focus timestamp=[0-9]*' "$BASE/F_TF.log" 2>/dev/null | head -1 || true)
TF_TS=${TF_LINE#*=}
if [ -n "$TF_TS" ] && [ "$TF_TS" != "0" ]; then
  echo "PASS: take-focus timestamp is real ($TF_TS)"
else
  echo "FAIL: take-focus timestamp is real (${TF_TS:-missing})"
  FAILS=$((FAILS+1))
fi
keys q
sleep 0.4
check_eq "take-focus dialog closed" "$(frame_of "$TF")" ""

# Releasing modifiers during a grabbed shortcut must not leave stale Mod4/Shift state.
xdotool key super+shift+1
sleep 0.35
xdotool key super+2
sleep 0.35
check_eq "Shift does not stay stale after shifted chord" "$(current_desktop)" "1"
check_eq "shifted chord leaves W1 on desktop 1" "$(win_desktop "$W1")" "0"
xdotool key 1
sleep 0.35
check_eq "plain digit after chord does not switch desktop" "$(current_desktop)" "1"
xdotool key super+1
sleep 0.35
check_eq "chord returns to desktop 1" "$(current_desktop)" "0"

# ctl ws-next/ws-prev must reliably deliver ClientMessages and wrap desktops.
for i in 1 2 3 4; do
  "$BIN" ctl ws-next
  sleep 0.2
  check_eq "ctl ws-next step $i" "$(current_desktop)" "$(( i % 4 ))"
done
"$BIN" ctl ws-prev
sleep 0.2
check_eq "ctl ws-prev wraps back" "$(current_desktop)" "3"

common_finish
