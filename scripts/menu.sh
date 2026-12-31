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

Mod4+Return           Open terminal
Mod4+D                Open launcher
Mod4+A                Actions / discoverability overlay
Mod4+P                Window switcher / overview
Mod4+F1               Shortcut help overlay
Mod4+Q                Close focused window
Mod4+M                Minimize focused window
Mod4+Shift+M          Maximize toggle
Mod4+F                Fullscreen toggle
Mod4+Tab              Cycle windows (MRU)
Mod4+Shift+Tab        Cycle windows backward (MRU)
Mod4+1..9             Switch workspace 1..9
Mod4+Shift+1..9       Move window to workspace
Mod4+Ctrl+Left/Right  Switch workspace (prev/next)
Mod4+Ctrl+Shift+Left/Right Move window to workspace (prev/next)
Mod4+Shift+C          Reload config
Mod4+Shift+Q          Quit window manager

Bindings are configurable in ~/.config/allinwm/allinwm.toml (see [general]/[binds]).

Mouse: drag titlebar = move
       titlebar buttons = minimize / maximize / close
       Super+drag = move/resize floating windows
KEYS
    ;;
  8|help) "$BIN" --help 2>/dev/null || echo "Build first: zig build" ;;
  *) echo "Unknown action: $action" >&2; exit 1 ;;
esac
