#!/usr/bin/env bash
set -u

SUITE=compositor
source "$(dirname "$0")/common.sh"

# A depth-32 ARGB client launched after the compositor exists must be drawn
# sharp, not skipped or smeared through the blurred background path.
start_wm "$BASE/comp.log" comp --replace
COMP_PID=$WPID
for i in $(seq 1 60); do
  if grep -q "entering GL loop" "$BASE/comp.log" 2>/dev/null; then break; fi
  sleep 0.05
done
if grep -q "entering GL loop" "$BASE/comp.log" 2>/dev/null; then
  pass "compositor GL loop started"
else
  fail "compositor did not start GL loop"
fi

LOG="$BASE/argb.log"
rm -f "$LOG"
"$BASE/bin/xcb_argb_client" ARGB "$LOG" 200 150 >/dev/null 2>&1 &
PIDS+=("$!")
wait_log_window "$LOG"
sleep 0.8

# Sample the composited root output rather than raw child-window contents.
SHOT="$BASE/compositor-root.png"
import -window root "$SHOT" 2>/dev/null || true
shot_pixel() {
  convert "$SHOT" -crop 1x1+"$1"+"$2" -depth 8 txt:- 2>/dev/null |
    sed -n 's/.*#\([0-9A-Fa-f]\{6\}\).*/\1/p' | tr 'A-F' 'a-f' | head -1
}

check_eq "ARGB window maps after compositor start" "$(map_of "$LAST_WIN")" "2"
check_eq "ARGB window background is opaque red" "$(shot_pixel 300 230)" "ff0000"
check_eq "ARGB window 1px stripe is drawn sharp" "$(shot_pixel 350 230)" "ffffff"

if kill -0 "$COMP_PID" 2>/dev/null; then
  pass "compositor alive after ARGB window"
else
  fail "compositor exited after ARGB window"
fi

# Reduced-effects mode: disables blur/shadows/animations/rounded corners but keeps
# unredirect available (unless explicitly disabled). Must still start and composite.
kill "$COMP_PID" 2>/dev/null || true
wait_pid_exit "$COMP_PID" 20 || true
sleep 0.2

start_wm "$BASE/comp-reduced.log" comp --replace --reduced-effects
COMP2_PID=$WPID
for i in $(seq 1 60); do
  if grep -q "entering GL loop" "$BASE/comp-reduced.log" 2>/dev/null; then break; fi
  sleep 0.05
done
if grep -q "entering GL loop" "$BASE/comp-reduced.log" 2>/dev/null; then
  pass "reduced-effects compositor GL loop started"
else
  fail "reduced-effects compositor did not start GL loop"
fi

LOG="$BASE/plain.log"
rm -f "$LOG"
"$BASE/bin/xcb_click_client" PLAIN "$LOG" 450 150 >/dev/null 2>&1 &
PIDS+=("$!")
wait_log_window "$LOG"
sleep 0.8
check_eq "reduced-effects plain window maps" "$(map_of "$LAST_WIN")" "2"
if kill -0 "$COMP2_PID" 2>/dev/null; then
  pass "reduced-effects compositor alive after window"
else
  fail "reduced-effects compositor exited after window"
fi

# Individual disable flags remain independent (same effect set as reduced-effects, but explicit).
kill "$COMP2_PID" 2>/dev/null || true
wait_pid_exit "$COMP2_PID" 20 || true
sleep 0.2

start_wm "$BASE/comp-individual.log" comp --replace --no-blur --no-shadow --no-animations --no-round-corners
COMP3_PID=$WPID
for i in $(seq 1 60); do
  if grep -q "entering GL loop" "$BASE/comp-individual.log" 2>/dev/null; then break; fi
  sleep 0.05
done
if grep -q "entering GL loop" "$BASE/comp-individual.log" 2>/dev/null; then
  pass "individual effect-disable flags compositor GL loop started"
else
  fail "individual effect-disable flags compositor did not start GL loop"
fi

# Config file + SIGHUP reload smoke: compositor reads compositor.conf and reloads on SIGHUP.
kill "$COMP3_PID" 2>/dev/null || true
wait_pid_exit "$COMP3_PID" 20 || true
sleep 0.2

CFG_HOME="$BASE/xdg-config"
mkdir -p "$CFG_HOME/allinwm"
cat >"$CFG_HOME/allinwm/compositor.conf" <<'CFG'
# compositor config smoke
blur=0
shadow=false
animations=off
round_corners=no
unredirect=1
corner_radius=12
CFG

XDG_CONFIG_HOME="$CFG_HOME" "$BIN" comp --replace >>"$BASE/comp-config.log" 2>&1 &
COMP4_PID=$!
PIDS+=("$COMP4_PID")
for i in $(seq 1 60); do
  if grep -q "entering GL loop" "$BASE/comp-config.log" 2>/dev/null; then break; fi
  sleep 0.05
done
if grep -q "entering GL loop" "$BASE/comp-config.log" 2>/dev/null; then
  pass "config-file compositor GL loop started"
else
  fail "config-file compositor did not start GL loop"
fi

if grep -q "compositor config loaded" "$BASE/comp-config.log" 2>/dev/null; then
  pass "compositor config loaded from config file"
else
  fail "compositor config load log missing"
fi
if grep -q "blur=0 shadow=0 animations=0 round_corners=0 unredirect=1 corner_radius=12.00" "$BASE/comp-config.log" 2>/dev/null; then
  pass "compositor config file values applied"
else
  fail "compositor config file values not applied"
fi

# Change config and SIGHUP reload.
cat >"$CFG_HOME/allinwm/compositor.conf" <<'CFG'
blur=1
shadow=1
animations=1
round_corners=1
unredirect=0
corner_radius=6
CFG
kill -HUP "$COMP4_PID" 2>/dev/null || true
for i in $(seq 1 60); do
  if grep -q "compositor config reloaded (SIGHUP" "$BASE/comp-config.log" 2>/dev/null; then break; fi
  sleep 0.05
done
if grep -q "compositor config reloaded (SIGHUP" "$BASE/comp-config.log" 2>/dev/null; then
  pass "compositor SIGHUP reload logged"
else
  fail "compositor SIGHUP reload log missing"
fi
if grep -q "blur=1 shadow=1 animations=1 round_corners=1 unredirect=0 corner_radius=6.00" "$BASE/comp-config.log" 2>/dev/null; then
  pass "compositor SIGHUP reload applied updated values"
else
  fail "compositor SIGHUP reload did not apply updated values"
fi
if kill -0 "$COMP4_PID" 2>/dev/null; then
  pass "compositor alive after SIGHUP reload"
else
  fail "compositor exited after SIGHUP reload"
fi

# WM config-status property must NOT trigger compositor reload (decoupled).
RELOAD_BEFORE=$(grep -c "compositor config reloaded (" "$BASE/comp-config.log" 2>/dev/null || true)
cat >"$CFG_HOME/allinwm/compositor.conf" <<'CFG'
blur=0
shadow=0
animations=0
round_corners=1
unredirect=1
corner_radius=9
CFG
xprop -root -f _ALLINWM_CONFIG_STATUS 8s -set _ALLINWM_CONFIG_STATUS "ok: reload smoke" >/dev/null 2>&1 || true
sleep 0.3
RELOAD_AFTER=$(grep -c "compositor config reloaded (" "$BASE/comp-config.log" 2>/dev/null || true)
if [ "$RELOAD_AFTER" = "$RELOAD_BEFORE" ]; then
  pass "WM config-status property does not reload compositor"
else
  fail "WM config-status property unexpectedly reloaded compositor"
fi

# SIGHUP reload still applies updated config after decoupling.
kill -HUP "$COMP4_PID" 2>/dev/null || true
for i in $(seq 1 60); do
  if grep -q "blur=0 shadow=0 animations=0 round_corners=1 unredirect=1 corner_radius=9.00" "$BASE/comp-config.log" 2>/dev/null; then break; fi
  sleep 0.05
done
if grep -q "blur=0 shadow=0 animations=0 round_corners=1 unredirect=1 corner_radius=9.00" "$BASE/comp-config.log" 2>/dev/null; then
  pass "compositor SIGHUP reload after decoupling applied updated values"
else
  fail "compositor SIGHUP reload after decoupling did not apply updated values"
fi
if kill -0 "$COMP4_PID" 2>/dev/null; then
  pass "compositor alive after SIGHUP reload (decoupled)"
else
  fail "compositor exited after SIGHUP reload (decoupled)"
fi

# SIGUSR1 metrics snapshot smoke: emits structured numeric metrics without behavior change.
kill -USR1 "$COMP4_PID" 2>/dev/null || true
for i in $(seq 1 60); do
  if grep -q "comp metrics (SIGUSR1 snapshot):" "$BASE/comp-config.log" 2>/dev/null; then break; fi
  sleep 0.05
done
if grep -q "comp metrics (SIGUSR1 snapshot):" "$BASE/comp-config.log" 2>/dev/null; then
  pass "compositor SIGUSR1 metrics snapshot logged"
else
  fail "compositor SIGUSR1 metrics snapshot log missing"
fi
if grep -Eq "comp metrics \\(SIGUSR1 snapshot\\): frames=[0-9]+ .*frame_ms min=[0-9]+\\.[0-9]+ avg=[0-9]+\\.[0-9]+ max=[0-9]+\\.[0-9]+ .*paint_ms min=[0-9]+\\.[0-9]+ avg=[0-9]+\\.[0-9]+ max=[0-9]+\\.[0-9]+ .*latency_ms min=[0-9]+\\.[0-9]+ avg=[0-9]+\\.[0-9]+ max=[0-9]+\\.[0-9]+ samples=[0-9]+ .*anim_frames=[0-9]+ idle_no_paint_wakes=[0-9]+ cpu_pct=[0-9]+\\.[0-9]+ .*gpu_ms min=[0-9]+\\.[0-9]+ avg=[0-9]+\\.[0-9]+ max=[0-9]+\\.[0-9]+ gpu_frames=[0-9]+ gpu_supported=[01] interval_ms=[0-9]+\\.[0-9]+" "$BASE/comp-config.log" 2>/dev/null; then
  pass "compositor metrics snapshot has numeric fields"
else
  fail "compositor metrics snapshot missing expected numeric fields"
fi
if kill -0 "$COMP4_PID" 2>/dev/null; then
  pass "compositor alive after SIGUSR1 metrics snapshot"
else
  fail "compositor exited after SIGUSR1 metrics snapshot"
fi

# Rapid-update smoke: a client that damages its window repeatedly must not crash the compositor.
RAPID_SRC="$BASE/xcb_rapid_damage.c"
cat >"$RAPID_SRC" <<'C'
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <xcb/xcb.h>

int main(int argc, char **argv) {
    int iters = argc > 1 ? atoi(argv[1]) : 300;
    xcb_connection_t *c = xcb_connect(NULL, NULL);
    if (!c || xcb_connection_has_error(c)) return 2;
    const xcb_setup_t *setup = xcb_get_setup(c);
    xcb_screen_iterator_t it = xcb_setup_roots_iterator(setup);
    xcb_screen_t *s = it.data;
    xcb_window_t w = xcb_generate_id(c);
    uint32_t mask = XCB_CW_BACK_PIXEL | XCB_CW_EVENT_MASK;
    uint32_t vals[2] = {s->black_pixel, XCB_EVENT_MASK_EXPOSURE};
    xcb_create_window(c, XCB_COPY_FROM_PARENT, w, s->root, 40, 40, 220, 140, 0,
                      XCB_WINDOW_CLASS_INPUT_OUTPUT, s->root_visual, mask, vals);
    xcb_change_property(c, XCB_PROP_MODE_REPLACE, w, XCB_ATOM_WM_NAME, XCB_ATOM_STRING, 8, 5, "RAPID");
    xcb_map_window(c, w);
    xcb_gcontext_t gc = xcb_generate_id(c);
    uint32_t gmask = XCB_GC_FOREGROUND | XCB_GC_GRAPHICS_EXPOSURES;
    uint32_t gvals[2] = {s->white_pixel, 0};
    xcb_create_gc(c, gc, w, gmask, gvals);
    xcb_flush(c);
    for (int i = 0; i < iters; i++) {
        uint32_t color = (uint32_t)(0xFF000000u | (uint32_t)(i * 37) | ((uint32_t)(i * 13) << 8) | ((uint32_t)(255 - i) << 16));
        uint32_t v = color;
        xcb_change_gc(c, gc, XCB_GC_FOREGROUND, &v);
        xcb_rectangle_t r = {(int16_t)(i % 180), (int16_t)(i % 100), 40, 40};
        xcb_poly_fill_rectangle(c, w, gc, 1, &r);
        if ((i % 20) == 0) {
            char name[64];
            snprintf(name, sizeof(name), "RAPID-%d", i);
            xcb_change_property(c, XCB_PROP_MODE_REPLACE, w, XCB_ATOM_WM_NAME, XCB_ATOM_STRING, 8, (uint8_t)strlen(name), name);
        }
        xcb_flush(c);
        usleep(5000);
    }
    usleep(100000);
    xcb_disconnect(c);
    return 0;
}
C
cc -O2 -o "$BASE/bin/xcb_rapid_damage" "$RAPID_SRC" -lxcb || {
  fail "failed to compile xcb_rapid_damage helper"
  common_finish
  exit 0
}
"$BASE/bin/xcb_rapid_damage" 300 >/dev/null 2>&1
RAPID_RC=$?
if [ "$RAPID_RC" -eq 0 ]; then
  pass "rapid-damage client completed"
else
  fail "rapid-damage client exited with rc=$RAPID_RC"
fi
if kill -0 "$COMP4_PID" 2>/dev/null; then
  pass "compositor alive after rapid-damage updates"
else
  fail "compositor exited during rapid-damage updates"
fi
kill -USR1 "$COMP4_PID" 2>/dev/null || true
for i in $(seq 1 60); do
  SNAP_NOW=$(grep -c "comp metrics (SIGUSR1 snapshot):" "$BASE/comp-config.log" 2>/dev/null || true)
  if [ "${SNAP_NOW:-0}" -ge 2 ]; then break; fi
  sleep 0.05
done
SNAP_COUNT=$(grep -c "comp metrics (SIGUSR1 snapshot):" "$BASE/comp-config.log" 2>/dev/null || true)
if [ "${SNAP_COUNT:-0}" -ge 2 ]; then
  pass "compositor metrics snapshot available after rapid-damage updates"
else
  fail "compositor metrics snapshot missing after rapid-damage updates (count=$SNAP_COUNT)"
fi

# Stacking/unredirect smoke: bottom-restack (above_sibling==0 path) and fullscreen + overlay must not crash compositor.
STACK_SRC="$BASE/xcb_stack_smoke.c"
cat >"$STACK_SRC" <<'C'
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <xcb/xcb.h>

static void map_win(xcb_connection_t *c, xcb_screen_t *s, xcb_window_t w, int16_t x, int16_t y, uint16_t ww, uint16_t wh, uint32_t color, const char *name, int override_redirect) {
    uint32_t mask = XCB_CW_BACK_PIXEL | XCB_CW_OVERRIDE_REDIRECT | XCB_CW_EVENT_MASK;
    uint32_t vals[3] = {color, (uint32_t)(override_redirect ? 1 : 0), XCB_EVENT_MASK_EXPOSURE | XCB_EVENT_MASK_PROPERTY_CHANGE};
    xcb_create_window(c, XCB_COPY_FROM_PARENT, w, s->root, x, y, ww, wh, 0,
                      XCB_WINDOW_CLASS_INPUT_OUTPUT, s->root_visual, mask, vals);
    xcb_change_property(c, XCB_PROP_MODE_REPLACE, w, XCB_ATOM_WM_NAME, XCB_ATOM_STRING, 8, (uint8_t)strlen(name), name);
    xcb_map_window(c, w);
}

int main(void) {
    xcb_connection_t *c = xcb_connect(NULL, NULL);
    if (!c || xcb_connection_has_error(c)) return 2;
    const xcb_setup_t *setup = xcb_get_setup(c);
    xcb_screen_iterator_t it = xcb_setup_roots_iterator(setup);
    xcb_screen_t *s = it.data;

    xcb_window_t a = xcb_generate_id(c);
    xcb_window_t b = xcb_generate_id(c);
    map_win(c, s, a, 20, 20, 300, 200, s->white_pixel, "STACK-A", 0);
    map_win(c, s, b, 60, 60, 300, 200, s->black_pixel, "STACK-B", 0);
    xcb_flush(c);
    usleep(100000);

    /* Restack A to bottom (sibling=None / above_sibling==0 path in compositor). */
    uint32_t values[2] = {0, XCB_STACK_MODE_BELOW};
    xcb_configure_window(c, a, XCB_CONFIG_WINDOW_SIBLING | XCB_CONFIG_WINDOW_STACK_MODE, values);
    xcb_flush(c);
    usleep(100000);

    /* Fullscreen-sized window plus override-redirect overlay above it. */
    xcb_window_t fs = xcb_generate_id(c);
    xcb_window_t ov = xcb_generate_id(c);
    map_win(c, s, fs, 0, 0, s->width_in_pixels, s->height_in_pixels, 0xFF203040u, "STACK-FS", 0);
    xcb_intern_atom_reply_t *state_r = xcb_intern_atom_reply(c, xcb_intern_atom(c, 0, 13, "_NET_WM_STATE"), NULL);
    xcb_intern_atom_reply_t *fs_r = xcb_intern_atom_reply(c, xcb_intern_atom(c, 0, 24, "_NET_WM_STATE_FULLSCREEN"), NULL);
    if (state_r && fs_r) {
        xcb_atom_t net_state = state_r->atom;
        xcb_atom_t net_fs = fs_r->atom;
        xcb_change_property(c, XCB_PROP_MODE_REPLACE, fs, net_state, XCB_ATOM_ATOM, 32, 1, &net_fs);
    }
    free(state_r);
    free(fs_r);
    map_win(c, s, ov, 10, 10, 120, 80, 0xFFFF0000u, "STACK-OV", 1);
    uint32_t above_vals[2] = {fs, XCB_STACK_MODE_ABOVE};
    xcb_configure_window(c, ov, XCB_CONFIG_WINDOW_SIBLING | XCB_CONFIG_WINDOW_STACK_MODE, above_vals);
    xcb_flush(c);
    usleep(200000);

    /* Circulate bottom/top smoke. */
    xcb_circulate_window(c, XCB_CIRCULATE_LOWER_HIGHEST, s->root);
    xcb_circulate_window(c, XCB_CIRCULATE_RAISE_LOWEST, s->root);
    xcb_flush(c);
    usleep(100000);

    xcb_disconnect(c);
    return 0;
}
C
cc -O2 -o "$BASE/bin/xcb_stack_smoke" "$STACK_SRC" -lxcb || {
  fail "failed to compile xcb_stack_smoke helper"
  common_finish
  exit 0
}
"$BASE/bin/xcb_stack_smoke" >/dev/null 2>&1
STACK_RC=$?
if [ "$STACK_RC" -eq 0 ]; then
  pass "stacking/unredirect smoke client completed"
else
  fail "stacking/unredirect smoke client exited with rc=$STACK_RC"
fi
if kill -0 "$COMP4_PID" 2>/dev/null; then
  pass "compositor alive after stacking/unredirect smoke"
else
  fail "compositor exited after stacking/unredirect smoke"
fi

# Clean exit on SIGTERM.
kill -TERM "$COMP4_PID" 2>/dev/null || true
if wait_pid_exit "$COMP4_PID" 30; then
  pass "compositor exits cleanly on SIGTERM"
else
  fail "compositor did not exit on SIGTERM"
  kill -9 "$COMP4_PID" 2>/dev/null || true
fi

common_finish
