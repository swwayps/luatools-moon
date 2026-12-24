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

local saved_record = nil
local stored_files = {}

local function encode_val(v)
  local t = type(v)
  if t == "string" then return string.format("%q", v) end
  if t == "number" or t == "boolean" then return tostring(v) end
  if t == "table" then
    local is_arr = #v > 0
    local parts = {}
    if is_arr then
      for i = 1, #v do parts[#parts + 1] = encode_val(v[i]) end
      return "[" .. table.concat(parts, ",") .. "]"
    else
      for k, val in pairs(v) do
        parts[#parts + 1] = string.format("%q:%s", tostring(k), encode_val(val))
      end
      return "{" .. table.concat(parts, ",") .. "}"
    end
  end
  return "null"
end

package.loaded.json = {
  encode = encode_val,
  decode = function(raw)
    if raw == '{"count":12,"reset_in_seconds":3600}' then
      return { count = 12, reset_in_seconds = 3600 }
    end
    if raw == '{"count":50,"reset_in_seconds":1200}' then
      return { count = 50, reset_in_seconds = 1200 }
    end
    error("unexpected decode: " .. tostring(raw))
  end,
}
package.loaded.http_client = {
  get = function() error("unexpected live http_client.get") end,
}
package.loaded.fs = {
  exists = function(p) return stored_files[p] ~= nil end,
  parent_path = function(p) return p:match("^(.*)/[^/]+$") end,
  create_directories = function() return true end,
}
package.loaded.utils = {
  read_file = function(p) return stored_files[p] end,
  write_file = function(p, c) stored_files[p] = c; return true end,
  exec = function() return 0 end,
}
package.loaded.paths = {
  backend_path = function(rel) return "/tmp/test_ryuu/" .. rel end,
}

local ryuu_auth = dofile("plugin/backend/ryuu_auth.lua")

-- 1. Code & cookie normalization
local norm_code = ryuu_auth.normalize_code("  AbCd-1234_XyZ \n")
check("R1 auth code preserves case and strips whitespace", norm_code == "AbCd-1234_XyZ")
check("R2 too-short or control-char auth codes are rejected",
  ryuu_auth.normalize_code("abc") == nil
    and ryuu_auth.normalize_code("good\r\ninjected") == nil)
check("R3 session cookie parser accepts raw value, session=, and Cookie: prefix",
  ryuu_auth.normalize_session_cookie("eyJ.abc.def") == "eyJ.abc.def"
    and ryuu_auth.normalize_session_cookie("session=eyJ.abc.def; Path=/") == "eyJ.abc.def"
    and ryuu_auth.normalize_session_cookie("Cookie: session=eyJ.abc.def") == "eyJ.abc.def"
    and ryuu_auth.normalize_session_cookie("bad\r\ncookie") == nil)

-- 2. Cookie jar parsing
local jar = table.concat({
  "# Netscape HTTP Cookie File",
  ".other.example\tTRUE\t/\tTRUE\t0\tsession\twrong-domain",
  "#HttpOnly_.ryuu.lol\tTRUE\t/\tTRUE\t1800000000\tsession\tvalid.flask.cookie",
}, "\n")
check("R4 cookie jar extracts HttpOnly ryuu.lol session cookie only",
  ryuu_auth.parse_cookie_jar(jar) == "valid.flask.cookie")

-- 3. Profile HTML parsing
local logged_out_html = '<style>#profile-container { display: flex; }</style><body data-ost-logged-in="false" data-ost-auth-key=""></body>'
check("R5 logged-out home HTML returns nil even with #profile-container CSS", ryuu_auth.parse_profile_html(logged_out_html) == nil)

local discord_false_ost_html = [[
<body onclick="closeProfileMenu(event)" data-admin-authenticated="false" data-ost-logged-in="false" data-ost-auth-key="abc123def4567890">
  <div id="profile-container" onclick="toggleProfileMenu()">
    <img src="https://cdn.discordapp.com/avatars/555666/hash2.png" alt="">
    <span class="profile-name">DiscordUser</span>
    <div id="profile-menu" data-tier="Free"><a href="/logout">Logout</a></div>
  </div>
  <span id="downloads-left" data-user-id="555666">50</span>
</body>
]]
local parsed_discord = ryuu_auth.parse_profile_html(discord_false_ost_html)
check("R5b Discord-signed-in HTML with data-ost-logged-in=false parses key, profile, and quota userId",
  parsed_discord ~= nil
    and parsed_discord.auth_key == "abc123def4567890"
    and parsed_discord.account.displayName == "DiscordUser"
    and parsed_discord.account.avatarUrl == "https://cdn.discordapp.com/avatars/555666/hash2.png"
    and parsed_discord.account.userId == "555666"
    and parsed_discord.account.hasDailyLimit == true)

local free_html = [[
<body onclick="closeProfileMenu(event)" data-admin-authenticated="false" data-ost-logged-in="true" data-ost-auth-key="perm_key_999">
  <div id="profile-container">
    <img src="https://cdn.discordapp.com/avatars/123456/hash.png" alt="avatar">
    <span class="profile-name">Alice &amp; Bob</span>
  </div>
  <span id="downloads-left" data-user-id="987654321">50</span>
</body>
]]
local parsed_free = ryuu_auth.parse_profile_html(free_html)
check("R6 free account HTML parses key, username, avatar, userId and daily limit flag",
  parsed_free ~= nil
    and parsed_free.auth_key == "perm_key_999"
    and parsed_free.account.displayName == "Alice & Bob"
    and parsed_free.account.avatarUrl == "https://cdn.discordapp.com/avatars/123456/hash.png"
    and parsed_free.account.userId == "987654321"
    and parsed_free.account.hasDailyLimit == true)

local paid_html = [[
<body data-ost-logged-in="true" data-ost-auth-key="paid_key_abc">
  <div id="profile-container">
    <img src="https://evil.example/avatar.png">
    <span class="profile-name">PremiumUser</span>
  </div>
</body>
]]
local parsed_paid = ryuu_auth.parse_profile_html(paid_html)
check("R7 paid account HTML has hasDailyLimit=false and strips non-Discord avatars",
  parsed_paid ~= nil
    and parsed_paid.account.displayName == "PremiumUser"
    and parsed_paid.account.avatarUrl == ""
    and parsed_paid.account.hasDailyLimit == false)

-- 4. Sign in with permanent auth code
local now_ts = 1000000
local base_deps = {
  load = function() return saved_record end,
  save = function(rec) saved_record = rec; return true end,
  remove = function() saved_record = nil; return true end,
  now = function() return now_ts end,
  get = function(url)
    if url == "https://generator.ryuu.lol/api/download_count/987654321" then
      return { status = 200, body = '{"count":12,"reset_in_seconds":3600}' }
    end
    return { status = 404, body = "" }
  end,
}

local bad_code = ryuu_auth.sign_in_with_code("WrongCode123", {
  load = base_deps.load, save = base_deps.save, remove = base_deps.remove,
  now = base_deps.now, get = base_deps.get,
  exchange_code = function()
    return { status = 200, effective_url = "https://generator.ryuu.lol/login?error=invalid_auth&auth=1", body = logged_out_html }
  end,
})
check("R8 invalid auth code is rejected without saving credentials",
  bad_code.success == false and bad_code.errorCode == "invalid_code" and saved_record == nil)

local good_code = ryuu_auth.sign_in_with_code("ManualAuthCodeXYZ", {
  load = base_deps.load, save = base_deps.save, remove = base_deps.remove,
  now = base_deps.now, get = base_deps.get,
  exchange_code = function()
    return {
      status = 200,
      effective_url = "https://generator.ryuu.lol/",
      body = free_html,
      session = "sess.cookie.1",
    }
  end,
})
check("R9 valid auth code saves session+auth_key, exposes quota, and never leaks secrets",
  good_code.success == true
    and good_code.configured == true
    and good_code.account.displayName == "Alice & Bob"
    and good_code.quota and good_code.quota.downloadsRemaining == 38
    and good_code.quota.dailyLimit == 50
    and good_code.session == nil and good_code.auth_key == nil
    and saved_record.auth_key == "perm_key_999"
    and saved_record.session == "sess.cookie.1")

-- 5. Fast status & auth headers
local fast_status = ryuu_auth.status({
  load = base_deps.load, save = base_deps.save, remove = base_deps.remove,
  now = base_deps.now,
  get = function() error("fast status must not hit network") end,
})
check("R10 fast status succeeds without network requests",
  fast_status.success == true and fast_status.configured == true)

local headers = ryuu_auth.get_auth_headers(base_deps)
check("R11 auth headers include both X-Auth-Key and Cookie when present",
  headers == "X-Auth-Key: perm_key_999\nCookie: session=sess.cookie.1")

-- 6. Auto-refresh expired session using permanent auth_key
saved_record.session_expires_at = now_ts - 10
local re_exchanged = false
local refreshed_status = ryuu_auth.status({
  load = base_deps.load, save = base_deps.save, remove = base_deps.remove,
  now = base_deps.now, get = base_deps.get,
  exchange_code = function(code)
    re_exchanged = (code == "perm_key_999")
    return {
      status = 200,
      effective_url = "https://generator.ryuu.lol/",
      body = free_html,
      session = "sess.cookie.2",
    }
  end,
})
check("R12 expired session silently re-mints via stored permanent auth_key",
  re_exchanged and refreshed_status.configured == true and saved_record.session == "sess.cookie.2")

-- 7. Adopt session from Discord OAuth (paid account, no quota cap)
saved_record = nil
local adopted = ryuu_auth.adopt_session("discord.session.abc", {
  load = base_deps.load, save = base_deps.save, remove = base_deps.remove,
  now = base_deps.now,
  get = function(url, opts)
    check("R13 adopt_session sends Cookie header without following credential redirects",
      url == "https://generator.ryuu.lol/"
        and opts.headers.Cookie == "session=discord.session.abc"
        and opts.follow_redirects_with_credentials == false)
    return { status = 200, body = paid_html }
  end,
})
check("R14 Discord OAuth adopt_session works for paid account without imposing 50/day cap",
  adopted.success == true and adopted.configured == true
    and adopted.account.displayName == "PremiumUser"
    and adopted.quota == nil
    and saved_record.auth_key == "paid_key_abc")

-- 8. Logout clears state
local cleared = ryuu_auth.clear(base_deps)
local after_clear = ryuu_auth.status(base_deps)
local hdr_after, hdr_err = ryuu_auth.get_auth_headers(base_deps)
check("R15 clear removes session and locks auth headers",
  cleared.success == true and cleared.configured == false
    and after_clear.configured == false
    and hdr_after == nil and hdr_err and hdr_err.code == "not_signed_in")

if failures > 0 then os.exit(1) end
print("ALL RYUU AUTH CHECKS PASSED")
