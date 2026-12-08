#!/usr/bin/env bash
# Unit tests for write_versions_stamp() and CloudRedirect version tracking in install.sh.
#
# Run: bash scripts/test-versions-stamp.sh

set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INSTALL_SH="$SCRIPT_DIR/../install.sh"

SANDBOX="$(mktemp -d)"
trap 'rm -rf "$SANDBOX"' EXIT
HOME="$SANDBOX"
export HOME

failures=0
check() {
	if [ "$2" -eq 0 ]; then printf 'ok:   %s\n' "$1"
	else printf 'FAIL: %s\n' "$1"; failures=$((failures+1)); fi
}

export SLSPLUGIN_LIB_ONLY=1
# shellcheck disable=SC1090
source "$INSTALL_SH" >/dev/null 2>&1

SLS_SAMPLE='{"tag":"v2.5-lumen","asset_at":"2026-06-01T00:00:00Z","size":1000,"id":101,"channel":"stable","source":"github"}'
LUMEN_SAMPLE='{"tag":"v1.4.0","asset_at":"2026-06-02T00:00:00Z","size":2000,"id":202,"channel":"stable","source":"github"}'
PLUGIN_SAMPLE='{"tag":"v3.1.0","asset_at":"2026-06-03T00:00:00Z","size":3000,"id":303,"channel":"stable","source":"github"}'
CR_SAMPLE='{"tag":"v2.6.5","asset_at":"2026-06-04T00:00:00Z","size":4000,"id":404,"name":"cloud_redirect.so","channel":"stable","source":"github"}'

reset_sandbox() {
	rm -rf "$LUMEN_DIR" "$CR_DIR"
	OPT_NOPLUGIN=0
	SLS_INFO="$SLS_SAMPLE"
	LUMEN_INFO="$LUMEN_SAMPLE"
	PLUGIN_INFO="$PLUGIN_SAMPLE"
	CLOUDREDIRECT_INFO=""
}

deploy_cr() {
	mkdir -p "$CR_DIR"
	printf 'fake-elf\n' > "$CR_SO_PATH"
}

# --- 1. Standard install without CloudRedirect ------------------------------
reset_sandbox
write_versions_stamp
f="$LUMEN_DIR/versions.json"
jq -e 'has("slsteam_moon") and has("lumen") and has("plugin") and (has("cloudredirect") | not)' "$f" >/dev/null 2>&1
check "without CloudRedirect: omits cloudredirect key" $?
[ "$(jq -r '.slsteam_moon.tag + "," + .lumen.tag + "," + .plugin.tag' "$f")" = "v2.5-lumen,v1.4.0,v3.1.0" ]
check "without CloudRedirect: preserves other component tags" $?

# --- 2. --noplugin install without CloudRedirect ----------------------------
reset_sandbox
OPT_NOPLUGIN=1
write_versions_stamp
jq -e 'has("slsteam_moon") and has("lumen") and (has("plugin") | not) and (has("cloudredirect") | not)' "$f" >/dev/null 2>&1
check "--noplugin without CloudRedirect: omits plugin and cloudredirect" $?

# --- 3. Standard install with CloudRedirect ---------------------------------
reset_sandbox
deploy_cr
CLOUDREDIRECT_INFO="$CR_SAMPLE"
write_versions_stamp
jq -e 'has("slsteam_moon") and has("lumen") and has("plugin") and has("cloudredirect")' "$f" >/dev/null 2>&1
check "with CloudRedirect: includes cloudredirect key" $?
{ [ "$(jq -r '.cloudredirect.tag' "$f")" = "v2.6.5" ] &&
  [ "$(jq -r '.cloudredirect.id' "$f")" = "404" ] &&
  [ "$(jq -r '.cloudredirect.size' "$f")" = "4000" ] &&
  [ "$(jq -r '.cloudredirect.channel' "$f")" = "stable" ] &&
  [ "$(jq -r '.cloudredirect.source' "$f")" = "github" ]; }
check "with CloudRedirect: matches component JSON structure" $?

# --- 4. --noplugin install with CloudRedirect -------------------------------
reset_sandbox
OPT_NOPLUGIN=1
deploy_cr
CLOUDREDIRECT_INFO="$CR_SAMPLE"
write_versions_stamp
jq -e 'has("slsteam_moon") and has("lumen") and (has("plugin") | not) and has("cloudredirect") and .cloudredirect.tag == "v2.6.5"' "$f" >/dev/null 2>&1
check "--noplugin with CloudRedirect: includes cloudredirect and omits plugin" $?

# --- 5. Preserves existing cloudredirect stamp when CLOUDREDIRECT_INFO empty -
CLOUDREDIRECT_INFO=""
OPT_NOPLUGIN=0
write_versions_stamp
jq -e '.cloudredirect.tag == "v2.6.5" and .cloudredirect.id == 404' "$f" >/dev/null 2>&1
check "with CloudRedirect and empty CLOUDREDIRECT_INFO: preserves existing stamp" $?

# --- 6. Omits cloudredirect once cloud_redirect.so is removed ---------------
rm -f "$CR_SO_PATH"
CLOUDREDIRECT_INFO="$CR_SAMPLE"
write_versions_stamp
jq -e 'has("cloudredirect") | not' "$f" >/dev/null 2>&1
check "after CloudRedirect removed: omits stale cloudredirect entry" $?

# --- 7. cloudredirect_release_info() resolution paths -----------------------
reset_sandbox
api_get() {
	case "$1" in
		*"/releases/latest")
			printf '{"tag_name":"v2.6.5","published_at":"2026-06-04T00:00:00Z","assets":[{"name":"cloud_redirect.so","id":555,"size":6917568,"created_at":"2026-06-04T01:00:00Z","updated_at":"2026-06-04T02:00:00Z"}]}'
			;;
		*) return 1 ;;
	esac
}
info="$(cloudredirect_release_info)"
{ [ "$(printf '%s' "$info" | jq -r '.tag')" = "v2.6.5" ] &&
  [ "$(printf '%s' "$info" | jq -r '.id')" = "555" ] &&
  [ "$(printf '%s' "$info" | jq -r '.size')" = "6917568" ] &&
  [ "$(printf '%s' "$info" | jq -r '.channel')" = "stable" ] &&
  [ "$(printf '%s' "$info" | jq -r '.source')" = "github" ]; }
check "cloudredirect_release_info: uses attached release asset when present" $?

api_get() {
	case "$1" in
		*"/releases/latest")
			printf '{"tag_name":"v2.6.5","published_at":"2026-06-04T00:00:00Z","assets":[]}'
			;;
		*"/contents/cloud_redirect.so?ref=master")
			printf '{"sha":"deadbeef12345678","size":6917568}'
			;;
		*) return 1 ;;
	esac
}
info="$(cloudredirect_release_info)"
{ [ "$(printf '%s' "$info" | jq -r '.tag')" = "v2.6.5" ] &&
  [ "$(printf '%s' "$info" | jq -r '.id')" = "deadbeef12345678" ] &&
  [ "$(printf '%s' "$info" | jq -r '.size')" = "6917568" ] &&
  [ "$(printf '%s' "$info" | jq -r '.asset_at')" = "2026-06-04T00:00:00Z" ]; }
check "cloudredirect_release_info: enriches tag with master blob sha when release has no .so asset" $?

api_get() {
	case "$1" in
		*"/contents/cloud_redirect.so?ref=master")
			printf '{"sha":"cafebabe87654321","size":6917568}'
			;;
		*) return 1 ;;
	esac
}
info="$(cloudredirect_release_info)"
{ [ "$(printf '%s' "$info" | jq -r '.id')" = "cafebabe87654321" ] &&
  [ "$(printf '%s' "$info" | jq -r '.size')" = "6917568" ]; }
check "cloudredirect_release_info: falls back to master blob sha when no release exists" $?

api_get() { return 1; }
deploy_cr
printf 'W/"etag-999"\n' > "$CR_SO_STAMP"
info="$(cloudredirect_release_info)"
[ "$(printf '%s' "$info" | jq -r '.id')" = "etag-999" ]
check "cloudredirect_release_info: falls back to unquoted ETag stamp when offline" $?

# --- 8. install_cloudredirect preserves stamp when already current ----------
reset_sandbox
deploy_cr
CLOUDREDIRECT_INFO="$CR_SAMPLE"
write_versions_stamp
CLOUDREDIRECT_INFO=""
API_CALLED=0
cloudredirect_release_info() { API_CALLED=1; printf '{"tag":"v9.9.9","id":999}'; }
cr_hook_is_current() { return 0; }
log_info() { :; }
sync_cloud_config_with_hook() { :; }
ensure_cloudredirect_config() { :; }
install_cloudredirect >/dev/null 2>&1
{ [ "$API_CALLED" -eq 0 ] &&
  [ "$(printf '%s' "$CLOUDREDIRECT_INFO" | jq -r '.tag')" = "v2.6.5" ]; }
check "install_cloudredirect: reuses existing versions.json stamp when hook is current" $?

# --- 9. main() runs write_versions_stamp after install_cloudredirect --------
main_body="$(awk '/^main\(\)/,/^}/' "$INSTALL_SH")"
cr_line="$(printf '%s\n' "$main_body" | grep -n 'install_cloudredirect' | head -n1 | cut -d: -f1)"
ws_line="$(printf '%s\n' "$main_body" | grep -n 'write_versions_stamp' | head -n1 | cut -d: -f1)"
{ [ -n "$cr_line" ] && [ -n "$ws_line" ] && [ "$ws_line" -gt "$cr_line" ]; }
check "main(): invokes write_versions_stamp after install_cloudredirect" $?

echo ""
if [ "$failures" -eq 0 ]; then echo "ALL PASS"; exit 0; fi
echo "$failures CHECK(S) FAILED"; exit 1
