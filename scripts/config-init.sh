#!/usr/bin/env bash
set -euo pipefail

CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
DIR="$CONFIG_HOME/allinwm"
FILE="$DIR/config"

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
# AllinWM config
# Generated: $(date -Iseconds 2>/dev/null || date)

# Command used by Mod4+Return (runs via: <terminal> &)
terminal=$term
CFG

echo "PASS: wrote $FILE"
echo "Next: ./scripts/preflight.sh   (optional checks)"
echo "Start: allinwm --replace"
