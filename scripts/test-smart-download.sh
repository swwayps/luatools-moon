#!/usr/bin/env bash
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$ROOT/plugin/backend/scripts/smart_download.sh"
# The worker requires https unless the caller states that a plaintext source is
# expected, so every run here passes ALLOW_HTTP=1: the fixtures are served by a
# loopback http server started below.
TMP="$(mktemp -d)"
PASS=0; FAIL=0; SRV_PID=""
trap '[[ -n "$SRV_PID" ]] && kill "$SRV_PID" 2>/dev/null; rm -rf "$TMP"' EXIT

check() {
  local name="$1"
  if eval "$2"; then echo "ok   - $name"; PASS=$((PASS + 1))
  else echo "FAIL - $name"; FAIL=$((FAIL + 1)); fi
}
state_field() {
  python3 - "$1" "$2" <<'PY'
import json,sys
with open(sys.argv[1], encoding="utf-8") as f: data=json.load(f)
print(data.get(sys.argv[2], ""))
PY
}
write_candidate() {
  printf '%s\0%s\0%s\0%s\0%s\0' "$2" "$3" "$4" "$5" "${6:-}" >> "$1"
}
make_zip() {
  local zipfile="$1" manifest="${2:-}"
  local dir="$(mktemp -d "$TMP/zip.XXXX")"
  printf 'addappid(1134710)\naddappid(1134710,1,"%064d")\n' 0 > "$dir/1134710.lua"
  if [[ -n "$manifest" ]]; then
    printf '\320\027\366\161' > "$dir/$manifest"
  fi
  ( cd "$dir" && zip -qr "$zipfile" . )
  rm -rf "$dir"
}
make_invalid_zip() {
  local zipfile="$1" manifest="$2" dir
  dir="$(mktemp -d "$TMP/invalid.XXXX")"
  printf 'addappid(1134710)\naddappid(1134710,1,"%064d")\n' 0 > "$dir/1134710.lua"
  printf 'not-a-steam-manifest' > "$dir/$manifest"
  ( cd "$dir" && zip -qr "$zipfile" . )
  rm -rf "$dir"
}

make_zip "$TMP/fast.zip" "1134711_9001.manifest"
make_zip "$TMP/other.zip" "1134712_9002.manifest"
make_zip "$TMP/othercovered.zip" "1134711_9001.manifest"
make_invalid_zip "$TMP/invalid.zip" "1134711_9001.manifest"
KEYLESS_DIR="$(mktemp -d "$TMP/keyless.XXXX")"
printf 'addappid(1134710)\n' > "$KEYLESS_DIR/1134710.lua"
( cd "$KEYLESS_DIR" && zip -qr "$TMP/keyless.zip" . )
rm -rf "$KEYLESS_DIR"
printf 'ORIGINAL\n' > "$TMP/symlink-victim"
printf 'addappid(1134710)\naddappid(1134710,1,"%064d")\n' 0 > "$TMP/luie.lua"
python3 - "$TMP/symlink.zip" "$TMP/symlink-victim" <<'PY'
import stat, sys, zipfile
archive, victim = sys.argv[1:]
with zipfile.ZipFile(archive, "w") as z:
    z.writestr("1134710.lua", "addappid(1134710)\naddappid(1134710,1,\"" + "a" * 64 + "\")\n")
    entry = zipfile.ZipInfo(".source-name")
    entry.create_system = 3
    entry.external_attr = (stat.S_IFLNK | 0o777) << 16
    z.writestr(entry, victim)
PY
LARGE_DIR="$(mktemp -d "$TMP/large.XXXX")"
printf 'addappid(1134710)\naddappid(1134712,1,"%064d")\n' 0 > "$LARGE_DIR/1134710.lua"
printf '\320\027\366\161' > "$LARGE_DIR/1134712_9002.manifest"
python3 - "$LARGE_DIR/payload.bin" <<'PY'
import os, sys
with open(sys.argv[1], "wb") as f:
    f.write(os.urandom(512 * 1024))
PY
( cd "$LARGE_DIR" && zip -qr "$TMP/large.zip" . )
rm -rf "$LARGE_DIR"
SLOW_DIR="$(mktemp -d "$TMP/slow.XXXX")"
printf 'addappid(1134710)\n' > "$SLOW_DIR/1134710.lua"
python3 - "$SLOW_DIR/payload.bin" <<'PY'
import os, sys
with open(sys.argv[1], "wb") as f:
    f.write(os.urandom(1024))
PY
( cd "$SLOW_DIR" && zip -qr "$TMP/slow.zip" . )
rm -rf "$SLOW_DIR"
cat > "$TMP/server.py" <<'PY'
import http.server, os, socketserver, sys, time
root=sys.argv[1]
class H(http.server.BaseHTTPRequestHandler):
  def log_message(self,*args): pass
  def do_GET(self):
    name=self.path.lstrip('/')
    if name == 'rate-limit.zip':
      data=b'{"error":"Daily limit reached"}\n'; self.send_response(429); self.send_header('Content-Length',str(len(data))); self.end_headers(); self.wfile.write(data); return
    if name == 'daily-limit.zip':
      data=b'{"detail":"Daily limit reached for this account"}\n'; self.send_response(403); self.send_header('Content-Length',str(len(data))); self.end_headers(); self.wfile.write(data); return
    if name == 'daily-fields.zip':
      data=b'{"daily_usage":25,"daily_limit":25}\n'; self.send_response(200); self.send_header('Content-Length',str(len(data))); self.end_headers(); self.wfile.write(data); return
    if name == 'luie.lua' and self.headers.get('Authorization') != 'Bearer test-secret':
      data=b'unauthorized\n'; self.send_response(401); self.send_header('Content-Length',str(len(data))); self.end_headers(); self.wfile.write(data); return
    if name == 'ryuu.zip' and (self.headers.get('X-Auth-Key') != 'ryuu-key-123' or self.headers.get('Cookie') != 'session=ryuu-sess-456'):
      data=b'{"error":"Invalid or expired session, login to generator.ryuu.lol"}\n'; self.send_response(403); self.send_header('Content-Length',str(len(data))); self.end_headers(); self.wfile.write(data); return
    if name == 'ryuu.zip':
      source = 'fast.zip'
      path = os.path.join(root, source)
      data = open(path, 'rb').read()
      self.send_response(200); self.send_header('Content-Length', str(len(data))); self.end_headers(); self.wfile.write(data); return
    if name == 'dead.zip':
      self.send_response(200); self.send_header('Content-Length','999999'); self.end_headers(); time.sleep(10); return
    if name == 'late.zip':
      time.sleep(0.7)
    status=201 if name == 'created.zip' else 200
    paced=name == 'paced.zip'
    unknown_length=name == 'unknown-length.zip'
    slow=name == 'slow.zip'
    if name == 'created.zip' or name == 'late.zip' or unknown_length: source='fast.zip'
    elif paced: source='large.zip'
    elif slow: source='slow.zip'
    else: source=name
    path=os.path.join(root, source)
    if not os.path.isfile(path):
      data=b'404 not found\n'
      self.send_response(404); self.send_header('Content-Length',str(len(data))); self.end_headers()
      self.wfile.write(data); return
    if name == 'other.zip': time.sleep(0.7)
    if name == 'othercovered.zip': time.sleep(2.0)
    data=open(path,'rb').read(); self.send_response(status)
    if not unknown_length: self.send_header('Content-Length',str(len(data)))
    self.end_headers()
    if paced:
      for pos in range(0, len(data), 4096):
        self.wfile.write(data[pos:pos+4096]); self.wfile.flush(); time.sleep(0.005)
    elif slow:
      for pos in range(0, len(data), 64):
        self.wfile.write(data[pos:pos+64]); self.wfile.flush(); time.sleep(0.08)
    else:
      self.wfile.write(data)
server=socketserver.ThreadingTCPServer(('127.0.0.1',0),H); server.daemon_threads=True
print(server.server_address[1],flush=True); server.serve_forever()
PY
python3 "$TMP/server.py" "$TMP" > "$TMP/port" 2>/dev/null & SRV_PID=$!
PORT=""
for _ in $(seq 1 50); do PORT="$(head -1 "$TMP/port" 2>/dev/null)"; [[ -n "$PORT" ]] && break; sleep 0.1; done
[[ -n "$PORT" ]] || { echo "server failed"; exit 1; }
: > "$TMP/no-coverage"

# Luie is an authenticated official source and may return a bare .lua instead
# of a ZIP. The credential must reach curl without becoming part of the URL.
DL="$TMP/dl"; mkdir -p "$DL"; CL="$TMP/cl.bin"; : > "$CL"
write_candidate "$CL" 0 "Luie" "http://127.0.0.1:$PORT/luie.lua" 200 "test-secret"
ALLOW_HTTP=1 "$SCRIPT" 1134710 "$DL/state.json" "$DL" "$CL" "$TMP/no-coverage" >/dev/null 2>&1 || true
check "authenticated bare Lua source is collected" \
  '[[ -f "$DL/extracted_1134710/source_0000/1134710.lua" ]]'
check "bare Lua source never embeds its bearer in the request URL" \
  '! grep -aFq "test-secret" "$DL/state.json"'

# Ryuu authenticates via X-Auth-Key and/or session Cookie passed through the
# private curl header file (never argv or URL).
DRYUU="$TMP/dryuu"; mkdir -p "$DRYUU"; CRYUU="$TMP/cryuu.bin"; : > "$CRYUU"
write_candidate "$CRYUU" 0 "Ryuu" "http://127.0.0.1:$PORT/ryuu.zip" 200 $'X-Auth-Key: ryuu-key-123\nCookie: session=ryuu-sess-456'
ALLOW_HTTP=1 "$SCRIPT" 1134710 "$DRYUU/state.json" "$DRYUU" "$CRYUU" "$TMP/no-coverage" >/dev/null 2>&1 || true
check "Ryuu multi-header auth (X-Auth-Key + Cookie) downloads archive" \
  '[[ -f "$DRYUU/extracted_1134710/source_0000/1134710.lua" ]]'
check "Ryuu credentials never leak into state.json" \
  '! grep -aEq "ryuu-key-123|ryuu-sess-456" "$DRYUU/state.json"'

# Before any source succeeds, the shared fast-path deadline must never turn a
# slow but healthy connection into a total failure.
D0A="$TMP/d0a"; mkdir -p "$D0A"; C0A="$TMP/c0a.bin"; : > "$C0A"
write_candidate "$C0A" 0 "Slow connection" "http://127.0.0.1:$PORT/slow.zip" 200
START=$(date +%s%3N)
COLLECTION_DEADLINE=0.2 SPEED_TIME=1 ALLOW_HTTP=1 "$SCRIPT" 1134710 "$D0A/state.json" "$D0A" "$C0A" "$TMP/no-coverage" >/dev/null 2>&1
ELAPSED=$(( $(date +%s%3N) - START ))
check "sub-kilobyte healthy transfer is accepted" '[[ -f "$D0A/extracted_1134710/source_0000/payload.bin" ]]'
check "slow transfer continues beyond fast-path deadline" '[[ "$ELAPSED" -ge 1000 ]]'

# A source may take longer than the fast-path deadline to produce its first
# byte (slow network, TLS, or on-demand archive generation).
D0B="$TMP/d0b"; mkdir -p "$D0B"; C0B="$TMP/c0b.bin"; : > "$C0B"
write_candidate "$C0B" 0 "Late first byte" "http://127.0.0.1:$PORT/late.zip" 200
COLLECTION_DEADLINE=0.2 SPEED_TIME=2 ALLOW_HTTP=1 "$SCRIPT" 1134710 "$D0B/state.json" "$D0B" "$C0B" "$TMP/no-coverage" >/dev/null 2>&1
check "first source can start after fast-path deadline" '[[ -f "$D0B/extracted_1134710/source_0000/1134710.lua" ]]'

# A package is not a usable fallback merely because it has the right Lua
# filename. A fast keyless response must not cancel a delayed source that has
# a real depot key.
D0D="$TMP/d0d"; mkdir -p "$D0D"; C0D="$TMP/c0d.bin"; : > "$C0D"
write_candidate "$C0D" 0 "Fast keyless" "http://127.0.0.1:$PORT/keyless.zip" 200
write_candidate "$C0D" 1 "Delayed usable" "http://127.0.0.1:$PORT/late.zip" 200
COLLECTION_DEADLINE=0.2 SPEED_TIME=2 ALLOW_HTTP=1 "$SCRIPT" 1134710 "$D0D/state.json" "$D0D" "$C0D" "$TMP/no-coverage" >/dev/null 2>&1
check "keyless package cannot cancel delayed usable source" \
  '[[ -f "$D0D/extracted_1134710/source_0001/1134710.lua" ]]'

# Reserved metadata must never be supplied as a link by the archive. The old
# extractor followed .source-name when writing coordinator metadata.
D0E="$TMP/d0e"; mkdir -p "$D0E"; C0E="$TMP/c0e.bin"; : > "$C0E"
write_candidate "$C0E" 0 "Linked metadata" "http://127.0.0.1:$PORT/symlink.zip" 200
if COLLECTION_DEADLINE=0.2 SPEED_TIME=1 ALLOW_HTTP=1 "$SCRIPT" 1134710 "$D0E/state.json" "$D0E" "$C0E" "$TMP/no-coverage" >/dev/null 2>&1; then
  SYMLINK_RC=0
else
  SYMLINK_RC=$?
fi
check "archive metadata symlink is rejected" \
  '[[ "$SYMLINK_RC" -ne 0 && "$(cat "$TMP/symlink-victim")" == "ORIGINAL" ]]'

# With no successful fallback, a truly stalled source is still bounded by its
# own inactivity guard rather than by the shared fast-path deadline.
D0C="$TMP/d0c"; mkdir -p "$D0C"; C0C="$TMP/c0c.bin"; : > "$C0C"
write_candidate "$C0C" 0 "Stalled" "http://127.0.0.1:$PORT/dead.zip" 200
START=$(date +%s%3N)
if COLLECTION_DEADLINE=0.2 SPEED_TIME=1 ALLOW_HTTP=1 "$SCRIPT" 1134710 "$D0C/state.json" "$D0C" "$C0C" "$TMP/no-coverage" >/dev/null 2>&1; then
  STALLED_RC=0
else
  STALLED_RC=$?
fi
ELAPSED=$(( $(date +%s%3N) - START ))
check "fully stalled source still fails" '[[ "$STALLED_RC" -ne 0 && "$(state_field "$D0C/state.json" status)" == "failed" ]]'
# curl's 1-second inactivity guard should finish well before the fixture's
# 10-second server stall, with room for scheduling delays on CI runners.
check "stalled source uses bounded inactivity timeout" '[[ "$ELAPSED" -ge 800 && "$ELAPSED" -lt 8000 ]]'

# A real 404 means the configured source does not have the app; it is not a
# connection failure or an invalid archive. Keep this machine-readable so the
# frontend can explain the right action.
D0F="$TMP/d0f"; mkdir -p "$D0F"; C0F="$TMP/c0f.bin"; : > "$C0F"
write_candidate "$C0F" 0 "Missing A" "http://127.0.0.1:$PORT/missing-a.zip" 200
write_candidate "$C0F" 1 "Missing B" "http://127.0.0.1:$PORT/missing-b.zip" 200
ALLOW_HTTP=1 "$SCRIPT" 1134710 "$D0F/state.json" "$D0F" "$C0F" "$TMP/no-coverage" >/dev/null 2>&1 || true
check "all-404 response is classified as not found" \
  '[[ "$(state_field "$D0F/state.json" errorCode)" == "not_found" ]]'
check "all-404 response never counts its error bodies as downloaded data" \
  '[[ "$(state_field "$D0F/state.json" bytesRead)" == "0" ]]'
check "all-404 message does not blame the connection" \
  '[[ "$(state_field "$D0F/state.json" error)" == *"not have this app"* ]]'

# HTTP 429 is temporary request throttling even when a misleading body mentions
# a daily limit. A daily limit is reserved for an explicit non-429 response.
D0H="$TMP/d0h"; mkdir -p "$D0H"; C0H="$TMP/c0h.bin"; : > "$C0H"
write_candidate "$C0H" 0 "Custom Burst API" "http://127.0.0.1:$PORT/rate-limit.zip" 200
ALLOW_HTTP=1 "$SCRIPT" 1134710 "$D0H/state.json" "$D0H" "$C0H" "$TMP/no-coverage" >/dev/null 2>&1 || true
check "HTTP 429 is classified as temporary rate limiting" \
  '[[ "$(state_field "$D0H/state.json" errorCode)" == "rate_limited" ]]'
check "rate-limit message identifies the custom source" \
  '[[ "$(state_field "$D0H/state.json" error)" == *"Custom Burst API"* ]]'
check "rate-limit message never claims the daily quota was reached" \
  '[[ "$(state_field "$D0H/state.json" error)" != *"Daily"* ]]'

D0I="$TMP/d0i"; mkdir -p "$D0I"; C0I="$TMP/c0i.bin"; : > "$C0I"
write_candidate "$C0I" 0 "Custom Daily API" "http://127.0.0.1:$PORT/daily-limit.zip" 200
ALLOW_HTTP=1 "$SCRIPT" 1134710 "$D0I/state.json" "$D0I" "$C0I" "$TMP/no-coverage" >/dev/null 2>&1 || true
check "explicit daily response is classified as a daily limit" \
  '[[ "$(state_field "$D0I/state.json" errorCode)" == "daily_limit" ]]'
check "daily-limit message identifies the custom source" \
  '[[ "$(state_field "$D0I/state.json" error)" == *"Custom Daily API"* ]]'

D0K="$TMP/d0k"; mkdir -p "$D0K"; C0K="$TMP/c0k.bin"; : > "$C0K"
write_candidate "$C0K" 0 "Custom Usage API" "http://127.0.0.1:$PORT/daily-fields.zip" 200
ALLOW_HTTP=1 "$SCRIPT" 1134710 "$D0K/state.json" "$D0K" "$C0K" "$TMP/no-coverage" >/dev/null 2>&1 || true
check "daily usage fields detect an exhausted allowance" \
  '[[ "$(state_field "$D0K/state.json" errorCode)" == "daily_limit" ]]'

# A limited source is not terminal when another configured source succeeds.
D0J="$TMP/d0j"; mkdir -p "$D0J"; C0J="$TMP/c0j.bin"; : > "$C0J"
write_candidate "$C0J" 0 "Limited" "http://127.0.0.1:$PORT/daily-limit.zip" 200
write_candidate "$C0J" 1 "Healthy fallback" "http://127.0.0.1:$PORT/fast.zip" 200
ALLOW_HTTP=1 "$SCRIPT" 1134710 "$D0J/state.json" "$D0J" "$C0J" "$TMP/no-coverage" >/dev/null 2>&1
check "a healthy fallback survives another source daily limit" \
  '[[ "$(state_field "$D0J/state.json" status)" == "collected" ]]'

# Cancellation must stop an active transfer rather than only closing the UI.
D0G="$TMP/d0g"; mkdir -p "$D0G"; C0G="$TMP/c0g.bin"; : > "$C0G"
write_candidate "$C0G" 0 "Dead" "http://127.0.0.1:$PORT/dead.zip" 200
START=$(date +%s%3N)
SPEED_TIME=9 ALLOW_HTTP=1 "$SCRIPT" 1134710 "$D0G/state.json" "$D0G" "$C0G" "$TMP/no-coverage" "$D0G/stop" >/dev/null 2>&1 &
CANCEL_PID=$!
sleep 0.2
printf cancel > "$D0G/stop"
wait "$CANCEL_PID" || true
ELAPSED=$(( $(date +%s%3N) - START ))
check "stop marker produces terminal cancelled state" \
  '[[ "$(state_field "$D0G/state.json" status)" == "cancelled" ]]'
check "cancel interrupts active transfer promptly" '[[ "$ELAPSED" -lt 3000 ]]'

# All healthy APIs, including a hostile custom display name, must contribute.
D1="$TMP/d1"; mkdir -p "$D1"; C1="$TMP/c1.bin"; : > "$C1"
CUSTOM_NAME=$'custom/name\tline\nbreak'
write_candidate "$C1" 0 "Fast" "http://127.0.0.1:$PORT/fast.zip" 200
write_candidate "$C1" 1 "$CUSTOM_NAME" "http://127.0.0.1:$PORT/other.zip" 200
COLLECTION_DEADLINE=3 COVERAGE_GRACE=0.2 ALLOW_HTTP=1 "$SCRIPT" 1134710 "$D1/state.json" "$D1" "$C1" "$TMP/no-coverage" >/dev/null 2>&1
check "all healthy sources collected" '[[ "$(state_field "$D1/state.json" status)" == "collected" ]]'
check "first indexed source preserved" '[[ -f "$D1/extracted_1134710/source_0000/1134710.lua" ]]'
check "second indexed source preserved" '[[ -f "$D1/extracted_1134710/source_0001/1134710.lua" ]]'
check "custom display name cannot become a path" '[[ ! -e "$D1/extracted_1134710/custom" ]]'
check "custom display name preserved as metadata" '[[ "$(cat "$D1/extracted_1134710/source_0001/.source-name")" == "$CUSTOM_NAME" ]]'

# Configured non-200 success code must be accepted.
D2="$TMP/d2"; mkdir -p "$D2"; C2="$TMP/c2.bin"; : > "$C2"
write_candidate "$C2" 0 "Created" "http://127.0.0.1:$PORT/created.zip" 201
COLLECTION_DEADLINE=2 ALLOW_HTTP=1 "$SCRIPT" 1134710 "$D2/state.json" "$D2" "$C2" "$TMP/no-coverage" >/dev/null 2>&1
check "configured success code accepted" '[[ -f "$D2/extracted_1134710/source_0000/1134710.lua" ]]'

# Exact cached coverage allows a short grace instead of awaiting a dead peer.
D3="$TMP/d3"; mkdir -p "$D3"; C3="$TMP/c3.bin"; : > "$C3"
write_candidate "$C3" 0 "Covered" "http://127.0.0.1:$PORT/fast.zip" 200
write_candidate "$C3" 1 "Dead" "http://127.0.0.1:$PORT/dead.zip" 200
printf '1134711\t9001\n' > "$TMP/coverage"
START=$(date +%s%3N)
COLLECTION_DEADLINE=5 COVERAGE_GRACE=0.2 SPEED_TIME=9 ALLOW_HTTP=1 "$SCRIPT" 1134710 "$D3/state.json" "$D3" "$C3" "$TMP/coverage" >/dev/null 2>&1
ELAPSED=$(( $(date +%s%3N) - START ))
check "exact coverage closes collection early" '[[ "$ELAPSED" -lt 2000 ]]'
check "covered source collected" '[[ -f "$D3/extracted_1134710/source_0000/1134711_9001.manifest" ]]'
check "dead source excluded" '[[ ! -d "$D3/extracted_1134710/source_0001" ]]'

# Exact coverage and the shared startup deadline must not truncate another
# healthy source that is actively transferring complementary data. This models
# large multi-DLC archives that legitimately need longer than the fast path.
D3A="$TMP/d3a"; mkdir -p "$D3A"; C3A="$TMP/c3a.bin"; : > "$C3A"
write_candidate "$C3A" 0 "Covered" "http://127.0.0.1:$PORT/fast.zip" 200
write_candidate "$C3A" 1 "Large active" "http://127.0.0.1:$PORT/paced.zip" 200
printf '1134711\t9001\n' > "$TMP/coverage-active"
COLLECTION_DEADLINE=0.3 COVERAGE_GRACE=0.1 SPEED_TIME=9 ALLOW_HTTP=1 "$SCRIPT" 1134710 "$D3A/state.json" "$D3A" "$C3A" "$TMP/coverage-active" >/dev/null 2>&1
check "active large source survives coverage grace and startup deadline" '[[ -f "$D3A/extracted_1134710/source_0001/payload.bin" ]]'

# Once a small package makes the aggregate usable, a healthy larger source may
# need much longer than the enrichment fast path. The coordinator must retain
# complementary manifests from any source that continues making progress.
D3AA="$TMP/d3aa"; mkdir -p "$D3AA"; C3AA="$TMP/c3aa.bin"; : > "$C3AA"
write_candidate "$C3AA" 0 "Fast usable" "http://127.0.0.1:$PORT/fast.zip" 200
write_candidate "$C3AA" 1 "Large enrichment" "http://127.0.0.1:$PORT/paced.zip" 200
START=$(date +%s%3N)
COLLECTION_DEADLINE=0.1 ENRICHMENT_MAX=0.2 ACTIVE_PROGRESS_WINDOW=2 SPEED_TIME=2 \
  ALLOW_HTTP=1 "$SCRIPT" 1134710 "$D3AA/state.json" "$D3AA" "$C3AA" "$TMP/no-coverage" >/dev/null 2>&1
ELAPSED=$(( $(date +%s%3N) - START ))
check "active enrichment is not truncated by the fast-path ceiling" \
  '[[ -f "$D3AA/extracted_1134710/source_0001/1134712_9002.manifest" ]]'
check "collector waits for the active enrichment source to finish" '[[ "$ELAPSED" -ge 400 ]]'

# A filename alone is not coverage: an invalid exact-named manifest must not
# cancel a slower source carrying a real Steam manifest.
D3B="$TMP/d3b"; mkdir -p "$D3B"; C3B="$TMP/c3b.bin"; : > "$C3B"
write_candidate "$C3B" 0 "Invalid exact name" "http://127.0.0.1:$PORT/invalid.zip" 200
write_candidate "$C3B" 1 "Valid slower peer" "http://127.0.0.1:$PORT/othercovered.zip" 200
printf '1134711\t9001\n' > "$TMP/coverage-invalid"
START=$(date +%s%3N)
COLLECTION_DEADLINE=3 COVERAGE_GRACE=0.2 ALLOW_HTTP=1 "$SCRIPT" 1134710 "$D3B/state.json" "$D3B" "$C3B" "$TMP/coverage-invalid" >/dev/null 2>&1
ELAPSED=$(( $(date +%s%3N) - START ))
check "invalid named manifest cannot satisfy early coverage" '[[ "$ELAPSED" -ge 1500 ]]'
check "invalid source itself is still collected for its valid Lua" '[[ -f "$D3B/extracted_1134710/source_0000/1134710.lua" ]]'
check "valid slower coverage source survives" '[[ -f "$D3B/extracted_1134710/source_0001/1134711_9001.manifest" ]]'

# After one usable result, the fast-path deadline still bounds an unhealthy
# peer even when exact coverage is unavailable.
D4="$TMP/d4"; mkdir -p "$D4"; C4="$TMP/c4.bin"; : > "$C4"
write_candidate "$C4" 0 "Fast" "http://127.0.0.1:$PORT/fast.zip" 200
write_candidate "$C4" 1 "Dead" "http://127.0.0.1:$PORT/dead.zip" 200
START=$(date +%s%3N)
COLLECTION_DEADLINE=2 SPEED_TIME=9 ALLOW_HTTP=1 "$SCRIPT" 1134710 "$D4/state.json" "$D4" "$C4" "$TMP/no-coverage" >/dev/null 2>&1
ELAPSED=$(( $(date +%s%3N) - START ))
# The exact close time may be earlier when the usable peer finishes while curl
# processes are still being started. What matters is that the unhealthy peer
# is bounded well before curl's 9-second inactivity timeout; the next assertion
# independently proves that the successful peer survives that early close.
check "global deadline bounds unhealthy source" '[[ "$ELAPSED" -lt 8000 ]]'
check "successful peer survives deadline" '[[ -f "$D4/extracted_1134710/source_0000/1134710.lua" ]]'

# Losing a duplicate lock must not erase the active worker's extraction.
D4A="$TMP/d4a"; mkdir -p "$D4A"; C4A="$TMP/c4a.bin"; : > "$C4A"
write_candidate "$C4A" 0 "Fast" "http://127.0.0.1:$PORT/fast.zip" 200
write_candidate "$C4A" 1 "Dead" "http://127.0.0.1:$PORT/dead.zip" 200
COLLECTION_DEADLINE=1 SPEED_TIME=4 ALLOW_HTTP=1 "$SCRIPT" 1134710 "$D4A/state.json" "$D4A" "$C4A" "$TMP/no-coverage" >/dev/null 2>&1 &
FIRST_PID=$!
for _ in $(seq 1 100); do
  [[ -f "$D4A/extracted_1134710/source_0000/1134710.lua" ]] && break
  sleep 0.02
done
ALLOW_HTTP=1 "$SCRIPT" 1134710 "$D4A/duplicate-state.json" "$D4A" "$C4A" "$TMP/no-coverage" >/dev/null 2>&1 || true
wait "$FIRST_PID"
check "duplicate worker cannot erase active extraction" \
  '[[ -f "$D4A/extracted_1134710/source_0000/1134710.lua" ]]'

# Atomic state snapshots must remain valid JSON, progress must never drop,
# and known response sizes must expose real intermediate percentages.
D5="$TMP/d5"; mkdir -p "$D5"; C5="$TMP/c5.bin"; : > "$C5"
write_candidate "$C5" 0 "Paced" "http://127.0.0.1:$PORT/paced.zip" 200
write_candidate "$C5" 1 "Dead" "http://127.0.0.1:$PORT/dead.zip" 200
COLLECTION_DEADLINE=1.5 SPEED_TIME=9 ALLOW_HTTP=1 "$SCRIPT" 1134710 "$D5/state.json" "$D5" "$C5" "$TMP/no-coverage" >/dev/null 2>&1 &
WORKER_PID=$!
: > "$D5/observed"
JSON_ERRORS=0
while kill -0 "$WORKER_PID" 2>/dev/null; do
  if [[ -f "$D5/state.json" ]]; then
    value="$(python3 - "$D5/state.json" <<'PY' 2>/dev/null
import json, sys
with open(sys.argv[1], encoding="utf-8") as f:
    data = json.load(f)
print(int(data.get("bytesRead", 0)), int(data.get("totalBytes", 0)),
      int(data.get("progress", 0)))
PY
)" || JSON_ERRORS=$((JSON_ERRORS + 1))
    [[ -n "$value" ]] && printf '%s\n' "$value" >> "$D5/observed"
  fi
  sleep 0.01
done
wait "$WORKER_PID"
check "state remains valid JSON during rapid polling" '[[ "$JSON_ERRORS" -eq 0 ]]'
check "live byte progress is monotonic" 'python3 - "$D5/observed" <<'"'"'PY'"'"'
import sys
samples=[tuple(map(int, x.split())) for x in open(sys.argv[1]) if x.strip()]
values=[sample[0] for sample in samples]
raise SystemExit(0 if values and all(b >= a for a,b in zip(values, values[1:])) else 1)
PY'
check "known totals expose intermediate progress" 'python3 - "$D5/observed" <<'"'"'PY'"'"'
import sys
samples=[tuple(map(int, x.split())) for x in open(sys.argv[1]) if x.strip()]
pcts=[progress for _bytes_read, _total, progress in samples]
raise SystemExit(0 if any(1 < pct < 99 for pct in pcts) else 1)
PY'

# Luie may return its authenticated Lua without a Content-Length. One unknown
# response size must not collapse the aggregate progress contract to the UI's
# 1% fallback while another source is still transferring known bytes.
D5B="$TMP/d5b"; mkdir -p "$D5B"; C5B="$TMP/c5b.bin"; : > "$C5B"
write_candidate "$C5B" 0 "Paced" "http://127.0.0.1:$PORT/paced.zip" 200
write_candidate "$C5B" 1 "Luie" "http://127.0.0.1:$PORT/unknown-length.zip" 200
COLLECTION_DEADLINE=1.5 SPEED_TIME=9 ALLOW_HTTP=1 "$SCRIPT" 1134710 "$D5B/state.json" "$D5B" "$C5B" "$TMP/no-coverage" >/dev/null 2>&1 &
WORKER_PID=$!
: > "$D5B/observed"
while kill -0 "$WORKER_PID" 2>/dev/null; do
  if [[ -f "$D5B/state.json" ]]; then
    python3 - "$D5B/state.json" >> "$D5B/observed" 2>/dev/null <<'PY' || true
import json, sys
with open(sys.argv[1], encoding="utf-8") as f:
    data = json.load(f)
print(int(data.get("bytesRead", 0)), int(data.get("totalBytes", 0)),
      int(data.get("progress", 0)))
PY
  fi
  sleep 0.01
done
wait "$WORKER_PID"
check "unknown Luie length preserves intermediate progress" 'python3 - "$D5B/observed" <<'"'"'PY'"'"'
import sys
samples=[tuple(map(int, x.split())) for x in open(sys.argv[1]) if x.strip()]
pcts=[progress for _bytes_read, _total, progress in samples]
raise SystemExit(0 if any(1 < pct < 99 for pct in pcts) else 1)
PY'

# Existing pure progress contract remains monotonic and capped.
check "progress never decreases" '[[ "$(ALLOW_HTTP=1 "$SCRIPT" mono_pct 50 30)" == 50 ]]'
check "progress remains below terminal 100" '[[ "$(ALLOW_HTTP=1 "$SCRIPT" mono_pct 50 100)" == 99 ]]'

echo
printf 'passed: %d, failed: %d\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
