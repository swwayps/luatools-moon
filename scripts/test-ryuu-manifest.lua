#!/usr/bin/env luajit
package.path = "plugin/backend/?.lua;" .. package.path

local failures = 0
local function check(name, condition)
  if condition then
    print("ok   " .. name)
  else
    print("FAIL " .. name)
    failures = failures + 1
  end
end

package.loaded.json = {
  decode = function(body)
    if body == '{"branch_manifests":{"public":{"depots":{"10":"1"}}}}' then
      return { branch_manifests = { public = { depots = { ["10"] = "1" } } } }
    end
    return {}
  end,
}
package.loaded.config = { USER_AGENT = "test-ua" }
package.loaded.http_client = {
  head = function() error("unexpected live head") end,
  get = function() error("unexpected live get") end,
}
package.loaded.ryuu_auth = {
  status = function() return { success = true, configured = false } end,
  get_auth_headers = function() return nil, { code = "not_signed_in", message = "Sign in to Ryuu's Manifests first." } end,
}

local ryuu_manifest = dofile("plugin/backend/ryuu_manifest.lua")

-- 1. Signed-out checks and candidate creation
local locked = ryuu_manifest.check(250900)
check("M1 check reports locked Needs login while signed out",
  locked.available == false and locked.locked == true
    and locked.needsLogin == true and locked.authProvider == "ryuu.lol"
    and locked.status == "auth_required")

local cand_none, cand_err = ryuu_manifest.download_candidate(250900)
check("M2 download_candidate refuses signed-out state",
  cand_none == nil and cand_err and cand_err.code == "not_signed_in")

local bad_id, bad_err = ryuu_manifest.download_candidate("not-a-number")
check("M3 download_candidate rejects invalid appid",
  bad_id == nil and bad_err and bad_err.code == "invalid_appid")

-- 2. Signed-in candidate
local cand = ryuu_manifest.download_candidate(250900, {
  get_auth_headers = function() return "X-Auth-Key: secret_key\nCookie: session=abc" end,
})
check("M4 download_candidate targets /api/download/<appid>?file_type=manifest with header auth",
  cand ~= nil
    and cand.url == "https://generator.ryuu.lol/api/download/250900?file_type=manifest"
    and cand.authHeader == "X-Auth-Key: secret_key\nCookie: session=abc"
    and cand.provider == "ryuu.lol"
    and cand.successCode == 200)

-- 3. Fast HEAD check (200 / 404 / 429)
local head_url_seen = nil
local head_had_auth = false
local ok_200 = ryuu_manifest.check(250900, {
  auth_status = function() return { success = true, configured = true } end,
  head = function(url, opts)
    head_url_seen = url
    head_had_auth = opts and opts.headers and (opts.headers["X-Auth-Key"] ~= nil or opts.headers["Cookie"] ~= nil)
    return { status = 200, body = "" }
  end,
})
check("M5 HEAD 200 reports available without sending credentials (zero quota spent)",
  ok_200.available == true and ok_200.locked == false
    and head_url_seen == "https://generator.ryuu.lol/api/download/250900?file_type=manifest"
    and not head_had_auth)

local miss_404 = ryuu_manifest.check(999999999, {
  auth_status = function() return { success = true, configured = true } end,
  head = function() return { status = 404, body = '{"error":"Not found"}' } end,
})
check("M6 HEAD 404 reports unavailable",
  miss_404.available == false and miss_404.locked == false and miss_404.status == "unavailable")

local throttled = ryuu_manifest.check(250900, {
  auth_status = function() return { success = true, configured = true } end,
  head = function() return { status = 429, body = "" } end,
})
check("M7 HEAD 429 classifies as rate_limited",
  throttled.available == false and throttled.limitCode == "rate_limited")

-- 4. Fallback to /manifestinfo/<appid> if HEAD returns 403/405
local fallback_url = nil
local fallback_ok = ryuu_manifest.check(250900, {
  auth_status = function() return { success = true, configured = true } end,
  head = function() return { status = 405, body = "" } end,
  get = function(url)
    fallback_url = url
    return { status = 200, body = '{"branch_manifests":{"public":{"depots":{"10":"1"}}}}' }
  end,
})
check("M8 HEAD 405 falls back cleanly to /manifestinfo/<appid>",
  fallback_ok.available == true
    and fallback_url == "https://generator.ryuu.lol/manifestinfo/250900")

if failures > 0 then os.exit(1) end
print("ALL RYUU MANIFEST CHECKS PASSED")
