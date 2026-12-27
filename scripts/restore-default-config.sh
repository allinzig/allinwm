#!/usr/bin/env bash
set -euo pipefail
CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
FILE="$CONFIG_HOME/allinwm/config"
if [ ! -e "$FILE" ]; then
  echo "No config file to remove: $FILE"
  exit 0
fi
bak="$FILE.bak.$(date +%Y%m%d%H%M%S)"
cp "$FILE" "$bak"
rm -f "$FILE"
echo "Removed $FILE"
echo "Backup: $bak"
echo "Defaults will be used next start/reload (Mod4+Shift+C)."
