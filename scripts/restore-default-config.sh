#!/usr/bin/env bash
set -euo pipefail
CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
FILE="$CONFIG_HOME/allinwm/allinwm.toml"
LEGACY="$CONFIG_HOME/allinwm/config"
if [ ! -e "$FILE" ] && [ ! -e "$LEGACY" ]; then
  echo "No config file to remove: $FILE"
  exit 0
fi
if [ -e "$FILE" ]; then
  bak="$FILE.bak.$(date +%Y%m%d%H%M%S)"
  cp "$FILE" "$bak"
  rm -f "$FILE"
  echo "Removed $FILE"
  echo "Backup: $bak"
fi
if [ -e "$LEGACY" ]; then
  bak="$LEGACY.bak.$(date +%Y%m%d%H%M%S)"
  cp "$LEGACY" "$bak"
  rm -f "$LEGACY"
  echo "Removed legacy $LEGACY"
  echo "Backup: $bak"
fi
echo "Defaults will be used next start/reload (Mod4+Shift+C)."
