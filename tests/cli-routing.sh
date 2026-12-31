#!/usr/bin/env bash
set -eu
BIN="${1:-./zig-out/bin/allinwm}"
pass(){ echo "PASS: $1"; }
fail(){ echo "FAIL: $1"; FAILS=$(( ${FAILS:-0} + 1 )); }
FAILS=0

out=$(DISPLAY= "$BIN" ctl version 2>&1 || true)
if echo "$out" | grep -q "ctl:"; then pass "ctl version routes to ctl"; else fail "ctl version did not route to ctl: $out"; fi
if echo "$out" | grep -qE "^AllinWM [0-9]"; then fail "ctl version leaked top-level version: $out"; else pass "ctl version did not leak top-level version"; fi

out=$(DISPLAY= "$BIN" shell 2>&1 || true)
if echo "$out" | grep -q "shell exiting"; then pass "shell routes to shell mode"; else fail "shell did not route to shell mode: $out"; fi

out=$("$BIN" --version 2>&1 || true)
if echo "$out" | grep -q "AllinWM "; then pass "top-level --version works"; else fail "top-level --version broken: $out"; fi

echo "FAILS=$FAILS"
exit "$FAILS"
