#!/usr/bin/env bash
set -u

SUITE=config
source "$(dirname "$0")/common.sh"

CONFIG="$XDG_CONFIG_HOME/allinwm/config"

cat >"$CONFIG" <<'CFG'
desktops=4
focus_color=112233
normal_color=445566
border_width=3
focus_follows_mouse=false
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

# Valid reload: shrink desktops and update colors/borders.
cat >"$CONFIG" <<'CFG'
desktops=2
focus_color=abcdef
normal_color=123456
border_width=2
focus_follows_mouse=false
CFG
reload
check_eq "valid reload desktop count" "$(num_desktops)" "2"
check_eq "valid reload current desktop" "$(current_desktop)" "1"
check_eq "valid reload window desktop" "$(win_desktop "$W")" "1"
check_eq "valid reload window mapped" "$(map_of "$W")" "2"
check_eq "valid reload active window" "$(active_window)" "$W"
check_eq "valid reload frame border width" "$(border_bw "$FRAME")" "2"
check_eq "valid reload client border width" "$(border_bw "$W")" "0"
check_contains "valid reload summary" "$(cat "$BASE/allinwm.log")" \
  "config reloaded (terminal=xterm -fa Monospace -fs 10, desktops=2, gap=0, status=ok: config loaded)"
FX=$(win_geom_part "$FRAME" 3)
FY=$(win_geom_part "$FRAME" 4)
check_eq "valid reload focus frame color" "$(pixel_at $((FX + 5)) $((FY + 5)))" "abcdef"

# Duplicate invalid values reset to built-in defaults.
cat >"$CONFIG" <<'CFG'
terminal=foo
terminal=
focus_color=ff0000
focus_color=bad
normal_color=00ff00
normal_color=zzzzzz
desktops=6
desktops=99
border_width=5
border_width=99
focus_follows_mouse=true
focus_follows_mouse=maybe
CFG
reload
check_eq "malformed reload desktop count" "$(num_desktops)" "4"
check_eq "malformed reload frame border width" "$(border_bw "$FRAME")" "0"
check_eq "malformed reload client border width" "$(border_bw "$W")" "0"
check_eq "malformed reload window desktop" "$(win_desktop "$W")" "1"
check_eq "malformed reload current desktop" "$(current_desktop)" "1"
LOG=$(cat "$BASE/allinwm.log")
check_contains "malformed reload summary" "$LOG" \
  "config reloaded (terminal=xterm -fa Monospace -fs 10, desktops=4, gap=0, status=ok: config loaded)"
check_contains "malformed terminal warning" "$LOG" "terminal is empty, using default"
check_contains "malformed focus_color warning" "$LOG" "focus_color must be hex"
check_contains "malformed normal_color warning" "$LOG" "normal_color must be hex"
check_contains "malformed desktops warning" "$LOG" "desktops must be 1-9"
check_contains "malformed border_width warning" "$LOG" "border_width must be 0-32"
check_contains "malformed focus_follows warning" "$LOG" "focus_follows_mouse must be 0/1/true/false"
FX=$(win_geom_part "$FRAME" 3)
FY=$(win_geom_part "$FRAME" 4)
check_eq "malformed reload focus frame color" "$(pixel_at $((FX + 5)) $((FY + 5)))" "4a90d9"

# Oversized config is truncated after 1024 bytes and logs a warning.
{
  printf 'desktops=3\n'
  printf 'focus_color=112233\n'
  printf 'normal_color=445566\n'
  printf 'border_width=1\n'
  printf 'focus_follows_mouse=false\n'
  printf '#'
  printf '%1200s' '' | tr ' ' x
  printf '\n'
} >"$CONFIG"
reload
LOG=$(cat "$BASE/allinwm.log")
check_contains "oversized config warning" "$LOG" "exceeds 1024 bytes; truncating"
check_eq "oversized config desktop count" "$(num_desktops)" "3"
check_eq "oversized config current desktop" "$(current_desktop)" "1"
check_eq "oversized config window desktop" "$(win_desktop "$W")" "1"
check_eq "oversized config frame border width" "$(border_bw "$FRAME")" "1"
check_eq "oversized config client border width" "$(border_bw "$W")" "0"
check_contains "oversized config summary" "$LOG" \
  "config reloaded (terminal=xterm -fa Monospace -fs 10, desktops=3, gap=0, status=ok: config loaded)"
FX=$(win_geom_part "$FRAME" 3)
FY=$(win_geom_part "$FRAME" 4)
check_eq "oversized config focus frame color" "$(pixel_at $((FX + 5)) $((FY + 5)))" "112233"


# Bindings: invalid/unknown/conflicting bind warnings do not break reload/apply.
cat >"$CONFIG" <<'CFG'
desktops=2
focus_color=abcdef
normal_color=123456
border_width=2
focus_follows_mouse=false
bind_minimize=Mod4+Shift+n
bind_bogus=Mod4+z
bind_close=not-a-binding
bind_terminal=Mod4+NoSuchKey
bind_quit=Mod4+Shift+n
CFG
reload
LOG=$(cat "$BASE/allinwm.log")
check_contains "bind unknown action warning" "$LOG" "unknown bind action 'bogus'"
check_contains "bind invalid spec warning" "$LOG" "invalid binding spec for 'close'"
check_contains "bind unknown key warning" "$LOG" "unknown key name 'NoSuchKey' in binding for 'terminal'"
check_contains "bind conflict warning" "$LOG" "duplicate binding 'Mod4+Shift+n' conflicts with action 'minimize'; keeping previous binding for 'quit'"
check_contains "rebind reload summary" "$LOG" "config reloaded (terminal=xterm -fa Monospace -fs 10, desktops=2, gap=0, status=ok: config loaded)"
check_eq "rebind reload desktop count" "$(num_desktops)" "2"
check_eq "rebind reload current desktop" "$(current_desktop)" "1"
check_eq "rebind reload window desktop" "$(win_desktop "$W")" "1"
check_eq "rebind reload active window" "$(active_window)" "$W"

# Rebound key works after reload; old key does not.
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

# A subsequent reload with defaults restores the original minimize binding.
cat >"$CONFIG" <<'CFG'
desktops=2
focus_color=abcdef
normal_color=123456
border_width=2
focus_follows_mouse=false
CFG
reload
check_contains "default-restore reload summary" "$(cat "$BASE/allinwm.log")" \
  "config reloaded (terminal=xterm -fa Monospace -fs 10, desktops=2, gap=0, status=ok: config loaded)"
keys m
sleep 0.45
state_has "$W" _NET_WM_STATE_HIDDEN && pass "default minimize binding restored after reload" || fail "default minimize binding not restored after reload"
xdotool windowactivate --sync "$W"
sleep 0.5

common_finish
