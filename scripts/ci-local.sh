#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"

echo "== zig build =="
zig build

echo "== zig build test =="
zig build test

echo "== xephyr suites =="
bash tests/xephyr/run.sh

echo "CI-LOCAL: PASS"
