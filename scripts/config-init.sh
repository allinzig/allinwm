#!/usr/bin/env bash
set -euo pipefail

CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
DIR="$CONFIG_HOME/allinwm"
FILE="$DIR/allinwm.toml"

mkdir -p "$DIR"
if [ -e "$FILE" ]; then
  echo "FAIL: config already exists: $FILE"
  echo "Refusing to overwrite. Edit it manually or remove it first."
  exit 1
fi

default_terminal="xterm -fa Monospace -fs 10"
read -r -p "Terminal command [$default_terminal]: " term
term="${term:-$default_terminal}"

cat > "$FILE" <<CFG
# AllinWM config (TOML)
# Location: \$XDG_CONFIG_HOME/allinwm/allinwm.toml  (or ~/.config/allinwm/allinwm.toml)

[general]
terminal = "$term"
# desktops = 4
# border_width = 0
# gap = 0
# focus_follows_mouse = false
# default_layout = "dwindle"

# [layout.dwindle]
# ratio = 0.5
# smart_split = true

# [layout.monocle]
# gaps = true
# borders = true

# [[rule]]
# class = "Firefox"
# desktop = 2
CFG

echo "PASS: wrote $FILE"
echo "Next: ./scripts/preflight.sh   (optional checks)"
echo "Start: allinwm --replace"
