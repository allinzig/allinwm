#!/usr/bin/env bash
set -u

SUITE=startup
source "$(dirname "$0")/common.sh"

cat >"$XDG_CONFIG_HOME/allinwm/allinwm.toml" <<'CFG'
[general]
default_layout = "floating"
CFG

start_wm "$BASE/wm1.log"

start_client STARTUP 200 150
CLIENT_W=$LAST_WIN
sleep 0.5
CLIENT_F=$(frame_of "$CLIENT_W")
if [ -n "$CLIENT_F" ]; then pass "startup client framed"; else fail "startup client has no frame"; fi
check_eq "startup client initial frame" "$(geom_of "$CLIENT_F")" "300x180+200+150"
check_eq "startup client initial geometry" "$(geom_at "$CLIENT_W")" "200,170,300,160"
check_eq "startup client initial active" "$(active_window)" "$CLIENT_W"

# Starting a second WM without --replace fails clearly and leaves the first intact.
"$BIN" >"$BASE/duplicate.log" 2>&1 &
DUP_PID=$!
PIDS+=("$DUP_PID")
if wait_pid_exit "$DUP_PID" 50; then pass "duplicate startup exited"; else fail "duplicate startup did not exit"; kill "$DUP_PID" 2>/dev/null || true; fi
if wait "$DUP_PID" 2>/dev/null; then DUP_RC=0; else DUP_RC=$?; fi
check_eq "duplicate startup exit code" "$DUP_RC" "1"
DUP_LOG=$(cat "$BASE/duplicate.log")
check_contains "duplicate startup reports existing owner" "$DUP_LOG" "another WM owns WM_S0; stop it or pass --replace"
check_contains "duplicate startup reports exit hint" "$DUP_LOG" "wm exiting: WmAlreadyRunning: another window manager owns the screen; stop it or pass --replace"
if kill -0 "$WPID" 2>/dev/null; then pass "first wm alive after duplicate startup"; else fail "first wm died after duplicate startup"; fi
check_eq "duplicate startup preserves active client" "$(active_window)" "$CLIENT_W"
check_eq "duplicate startup preserves client frame" "$(geom_of "$CLIENT_F")" "300x180+200+150"

# Clean quit leaves the client mapped on the root for the next WM.
keys_shift q
if wait_pid_exit "$WPID" 50; then pass "first wm exited on clean quit"; else fail "first wm did not exit on clean quit"; kill "$WPID" 2>/dev/null || true; fi
sleep 0.3
check_eq "client survives clean quit mapped" "$(map_of "$CLIENT_W")" "2"
check_eq "client root geometry before dummy" "$(geom_at "$CLIENT_W")" "200,170,300,160"
check_eq "client unframed before dummy" "$(frame_of "$CLIENT_W")" ""

# A competing WM that owns WM_S0 and SubstructureRedirect blocks --replace.
"$BASE/bin/xcb_wm_dummy" dummy "$BASE/dummy.log" WM_S0 >/dev/null 2>&1 &
DUMMY_PID=$!
PIDS+=("$DUMMY_PID")
for i in $(seq 1 50); do
  if [ -s "$BASE/dummy.log" ]; then break; fi
  sleep 0.05
done
DUMMY_W=$(grep -o 'window=0x[0-9a-fA-F]*' "$BASE/dummy.log" | head -1 | cut -d= -f2)
if [ -n "$DUMMY_W" ]; then pass "dummy wm ready"; else fail "dummy wm did not report ready"; fi
check_eq "dummy owns WM_S0" "$("$BASE/bin/xcb_wm_dummy" owner WM_S0 2>/dev/null)" "owner=$DUMMY_W"

"$BIN" --replace >"$BASE/replace-fail.log" 2>&1 &
REPL_PID=$!
PIDS+=("$REPL_PID")
if wait_pid_exit "$REPL_PID" 100; then pass "failed replace exited"; else fail "failed replace did not exit"; kill "$REPL_PID" 2>/dev/null || true; fi
if wait "$REPL_PID" 2>/dev/null; then REPL_RC=0; else REPL_RC=$?; fi
check_eq "failed replace exit code" "$REPL_RC" "1"
REPL_LOG=$(cat "$BASE/replace-fail.log")
check_contains "failed replace reports substructure denial" "$REPL_LOG" "SubstructureRedirect denied on screen 0; another WM owns the screen. Stop it or pass --replace"
check_contains "failed replace reports exit hint" "$REPL_LOG" "wm exiting: WmAlreadyRunning: another window manager owns the screen; stop it or pass --replace"
# X11 cannot transfer selection ownership back to another client; the failed replacer releases it.
check_eq "failed replace leaves WM_S0 unowned" "$("$BASE/bin/xcb_wm_dummy" owner WM_S0 2>/dev/null)" "owner=0x0"
if kill -0 "$DUMMY_PID" 2>/dev/null; then pass "dummy wm alive after failed replace"; else fail "dummy wm died after failed replace"; fi
DUMMY_LOG=$(cat "$BASE/dummy.log")
check_contains "dummy observed selection clear" "$DUMMY_LOG" "selection-clear"
check_eq "client survives failed replace mapped" "$(map_of "$CLIENT_W")" "2"
check_eq "client geometry survives failed replace" "$(geom_at "$CLIENT_W")" "200,170,300,160"
check_eq "client remains unframed after failed replace" "$(frame_of "$CLIENT_W")" ""

# Once the competing WM exits, a normal start recovers and adopts the client.
kill "$DUMMY_PID" 2>/dev/null || true
wait "$DUMMY_PID" 2>/dev/null || true
sleep 0.3
check_eq "dummy released WM_S0 on exit" "$("$BASE/bin/xcb_wm_dummy" owner WM_S0 2>/dev/null)" "owner=0x0"
start_wm "$BASE/wm-after-dummy.log"
sleep 0.5
CLIENT_F=$(frame_of "$CLIENT_W")
if [ -n "$CLIENT_F" ]; then pass "client re-framed after dummy exit"; else fail "client not re-framed after dummy exit"; fi
check_eq "recovered frame geometry" "$(geom_of "$CLIENT_F")" "300x180+200+150"
check_eq "recovered client geometry" "$(geom_at "$CLIENT_W")" "200,170,300,160"
check_eq "recovered client active" "$(active_window)" "$CLIENT_W"

# Losing the X server reports the connection loss and exits without cleanup.
LOSS_WPID=$WPID
kill "$XEPHYR_PID" 2>/dev/null || true
if wait_pid_exit "$LOSS_WPID" 100; then pass "wm exited on X connection loss"; else fail "wm did not exit on X connection loss"; kill "$LOSS_WPID" 2>/dev/null || true; fi
if wait "$LOSS_WPID" 2>/dev/null; then LOSS_RC=0; else LOSS_RC=$?; fi
check_eq "connection loss exit code" "$LOSS_RC" "1"
LOSS_LOG=$(cat "$BASE/wm-after-dummy.log")
check_contains "connection loss is logged" "$LOSS_LOG" "X connection lost (error"
check_contains "connection loss skips cleanup" "$LOSS_LOG" "skipping cleanup: X connection is gone; start a new X session and rerun allinwm"
check_contains "connection loss reports exit hint" "$LOSS_LOG" "wm exiting: ConnectionLost: the X connection was lost; check the X server and rerun allinwm"

common_finish
