#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
API_FILE="$ROOT/plugin/backend/api.defaults.json"

python3 - "$API_FILE" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as source:
    entries = json.load(source)["api_list"]

expected = [
    ("hubcap", "Sadie (Hubcap)", "https://hubcapmanifest.com/api/v1/manifest/<appid>?api_key=<moapikey>"),
    ("luie", "Luie", None),
    ("ryuu-manifests", "Ryuu", None),
]
actual = [(entry.get("builtin_id"), entry["name"], entry.get("url")) for entry in entries]
if actual != expected:
    raise SystemExit(f"default APIs differ: expected {expected}, got {actual}")
if any("twentytwocloud.com" in entry.get("url", "").lower() for entry in entries):
    raise SystemExit("removed TwentyTwo Cloud endpoint returned to the defaults")
if any("167.235.229.108" in entry.get("url", "").lower() or entry.get("builtin_id") == "ryuu" for entry in entries):
    raise SystemExit("retired Ryuu direct endpoint returned to the defaults")
if any("sushi-dev55-alt" in entry.get("url", "").lower() or entry.get("builtin_id") == "sushi" for entry in entries):
    raise SystemExit("retired Sushi endpoint returned to the defaults")
if any("skyflarefox" in entry.get("url", "").lower() for entry in entries):
    raise SystemExit("SkyAPI is live but must not be a default source")
if any((entry.get("builtin_id") not in ("luie", "ryuu-manifests") and
        (entry.get("success_code") != 200 or entry.get("unavailable_code") != 404))
       or entry.get("enabled") is not True for entry in entries):
    raise SystemExit("default API status codes or enabled flags changed")
PY

echo "ok - default APIs contain only currently supported sources"
