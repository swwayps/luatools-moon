#!/usr/bin/env bash
# Unit test for plugin/backend/scripts/restart_steam.sh delegation to Lumen's
# single canonical restart helper (lua/restart_steam.sh).
#
# Run: bash scripts/test-restart-steam.sh

set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RESTART_SH="$SCRIPT_DIR/../plugin/backend/scripts/restart_steam.sh"

failures=0
check() { # $1 desc  $2 actual  $3 expected
	if [ "$2" = "$3" ]; then printf 'ok:   %s\n' "$1"
	else printf 'FAIL: %s (got "%s", want "%s")\n' "$1" "$2" "$3"; failures=$((failures+1)); fi
}

TESTDIR="$(mktemp -d)"
trap 'rm -rf "$TESTDIR"' EXIT

# --- 1. Delegates to $HOME/.local/share/Lumen/lua/restart_steam.sh ----------
mkdir -p "$TESTDIR/home/.local/share/Lumen/lua"
cat > "$TESTDIR/home/.local/share/Lumen/lua/restart_steam.sh" <<'FAKE'
#!/usr/bin/env bash
printf 'lumen-default:%s\n' "$*"
FAKE
chmod +x "$TESTDIR/home/.local/share/Lumen/lua/restart_steam.sh"

out="$(HOME="$TESTDIR/home" env -u LUMEN_LUA_DIR bash "$RESTART_SH" --check)"
check "delegates to default Lumen helper and forwards args" "$out" "lumen-default:--check"

# --- 2. Respects LUMEN_LUA_DIR override -------------------------------------
mkdir -p "$TESTDIR/custom_lua"
cat > "$TESTDIR/custom_lua/restart_steam.sh" <<'FAKE'
#!/usr/bin/env bash
printf 'lumen-custom:%s\n' "$*"
FAKE
chmod +x "$TESTDIR/custom_lua/restart_steam.sh"

out="$(HOME="$TESTDIR/home" LUMEN_LUA_DIR="$TESTDIR/custom_lua" bash "$RESTART_SH" --dry)"
check "respects LUMEN_LUA_DIR override" "$out" "lumen-custom:--dry"

# --- 3. Fails cleanly with diagnostic when Lumen helper is missing ----------
if HOME="$TESTDIR/empty_home" env -u LUMEN_LUA_DIR bash "$RESTART_SH" 2>/dev/null; then
	printf 'FAIL: shim succeeded when Lumen helper was missing\n'
	failures=$((failures+1))
else
	printf 'ok:   shim fails cleanly when Lumen helper is missing\n'
fi

# --- 4. auto_update.lua delegates to Lumen steamrestart ---------------------
AUTO_UPDATE="$SCRIPT_DIR/../plugin/backend/auto_update.lua"
if grep -q 'pcall(require, "steamrestart")' "$AUTO_UPDATE"; then
	printf 'ok:   auto_update.lua delegates to Lumen steamrestart module\n'
else
	printf 'FAIL: auto_update.lua does not delegate to Lumen steamrestart\n'
	failures=$((failures+1))
fi

# --- 5. Packaged bundle carries the same shim as source ---------------------
BUNDLE="$SCRIPT_DIR/../dist/luatools-linux.zip"
if [ ! -f "$BUNDLE" ] || ! unzip -p "$BUNDLE" backend/scripts/restart_steam.sh \
		| cmp -s - "$RESTART_SH"; then
	printf 'FAIL: packaged LuaTools restart shim differs from the source\n'
	failures=$((failures+1))
else
	printf 'ok:   packaged LuaTools restart shim matches the source\n'
fi

if [ "$failures" -eq 0 ]; then
	printf '\nALL PASS\n'
	exit 0
fi
printf '\n%d CHECK(S) FAILED\n' "$failures"
exit 1
