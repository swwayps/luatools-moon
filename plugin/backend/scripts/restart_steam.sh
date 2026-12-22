#!/usr/bin/env bash
# restart_steam.sh — thin shim delegating to Lumen's canonical restart helper.
# All Steam shutdown/relaunch logic lives in Lumen's lua/restart_steam.sh so
# Lumen Settings ("Save and restart") and LuaTools ("Restart Steam") never diverge.
set -u

LUMEN_LUA="${LUMEN_LUA_DIR:-$HOME/.local/share/Lumen/lua}"
HELPER="$LUMEN_LUA/restart_steam.sh"

if [ ! -f "$HELPER" ]; then
  printf '%s [restart_steam] Lumen restart helper not found: %s\n' \
    "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$HELPER" \
    >> "$HOME/.lumen.log" 2>/dev/null || true
  exit 1
fi

exec bash "$HELPER" "$@"
