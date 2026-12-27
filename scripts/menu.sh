#!/usr/bin/env bash
set -euo pipefail

# Simple text menu for common actions (works without GUI).

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN="$ROOT/zig-out/bin/allinwm"

action="${1:-}"
if [ -z "$action" ]; then
  cat <<'MENU'
AllinWM actions:
  1) build                 - zig build
  2) test                  - zig build test
  3) preflight             - check dependencies
  4) try-xephyr            - safe test session
  5) config-init           - create config
  6) restore-default-config- backup+remove config
  7) show-shortcuts        - print shortcut cheat sheet
  8) help                  - show CLI help
MENU
  read -r -p "Choose [1-8]: " choice
  action="$choice"
fi

case "$action" in
  1|build) cd "$ROOT" && zig build ;;
  2|test) cd "$ROOT" && zig build test ;;
  3|preflight) "$ROOT/scripts/preflight.sh" ;;
  4|try-xephyr) "$ROOT/scripts/try-xephyr.sh" ;;
  5|config-init) "$ROOT/scripts/config-init.sh" ;;
  6|restore-default-config) "$ROOT/scripts/restore-default-config.sh" ;;
  7|show-shortcuts) cat <<'KEYS'
AllinWM shortcuts (Mod4 = Super)

Mod4+Return      Open terminal
Mod4+Q           Close focused window
Mod4+M           Minimize focused window
Mod4+Tab         Cycle windows (MRU)
Mod4+1..4        Switch workspace 1..4
Mod4+Shift+Q     Quit window manager
Mod4+F1          Show shortcuts in log
Mod4+Shift+C     Reload config

Mouse: drag titlebar = move
       titlebar buttons = minimize / maximize / close
KEYS
    ;;
  8|help) "$BIN" --help 2>/dev/null || echo "Build first: zig build" ;;
  *) echo "Unknown action: $action" >&2; exit 1 ;;
esac
