local cjson = require("json")
local http_client = require("http_client")
local fs = require("fs")
local m_utils = require("utils")
local paths = require("paths")

local auth = {}

local RYUU_BASE_URL = "https://generator.ryuu.lol"
local SESSION_FILE = (type(paths) == "table" and type(paths.backend_path) == "function")
  and paths.backend_path("data/ryuu_auth.json")
  or "data/ryuu_auth.json"
local SESSION_TTL_SECONDS = 29 * 24 * 60 * 60
local FREE_DAILY_LIMIT = 50
local STATUS_CACHE_TTL = 45

local _cached_quota = nil
local _cached_quota_at = 0

local function shell_quote(value)
  return "'" .. tostring(value or ""):gsub("'", "'\\''") .. "'"
end

local function urlencode(value)
  return (tostring(value or ""):gsub("([^%w%-_%.~])", function(char)
    return string.format("%%%02X", char:byte())
  end))
end

local function html_unescape(text)
  text = tostring(text or "")
  text = text:gsub("&amp;", "&")
  text = text:gsub("&lt;", "<")
  text = text:gsub("&gt;", ">")
  text = text:gsub("&quot;", '"')
  text = text:gsub("&#39;", "'")
  text = text:gsub("&#x27;", "'")
  return text
end

local function safe_avatar_url(url)
  url = tostring(url or ""):match("^%s*(.-)%s*$") or ""
  if url:match("^https://cdn%.discordapp%.com/")
      or url:match("^https://media%.discordapp%.net/") then
    if not url:find("[\r\n%s]") then
      return url
    end
  end
  return ""
end

local function has_forbidden_header_chars(value)
  return type(value) ~= "string" or value == ""
    or value:find("[%c%z]") ~= nil
end

local write_seq = 0
local function save_default(record)
  if type(record) ~= "table" then return false end
  local has_session = type(record.session) == "string" and record.session ~= ""
  local has_key = type(record.auth_key) == "string" and record.auth_key ~= ""
  if not (has_session or has_key) then return false end
  local parent = fs.parent_path(SESSION_FILE)
  if not fs.exists(parent) and fs.create_directories(parent) == false then return false end
  local ok_encode, encoded = pcall(cjson.encode, record)
  if not ok_encode then return false end
  write_seq = write_seq + 1
  local temp = SESSION_FILE .. "." .. tostring(os.time()) .. "." .. tostring(write_seq) .. ".tmp"
  local ok_write, written = pcall(m_utils.write_file, temp, encoded)
  if not ok_write or written == false then pcall(os.remove, temp); return false end
  m_utils.exec("chmod 600 -- " .. shell_quote(temp))
  if not os.rename(temp, SESSION_FILE) then pcall(os.remove, temp); return false end
  m_utils.exec("chmod 600 -- " .. shell_quote(SESSION_FILE))
  return true
end

local function load_default()
  local raw = m_utils.read_file(SESSION_FILE)
  if type(raw) ~= "string" or raw == "" then return nil end
  local ok, record = pcall(cjson.decode, raw)
  if not ok or type(record) ~= "table" then return nil end
  local has_session = type(record.session) == "string" and record.session ~= ""
  local has_key = type(record.auth_key) == "string" and record.auth_key ~= ""
  if not (has_session or has_key) then return nil end
  return record
end

local function remove_default()
  local ok, err = os.remove(SESSION_FILE)
  return ok == true or err == nil or not fs.exists(SESSION_FILE)
end

function auth.normalize_code(value)
  local trimmed = tostring(value or ""):match("^%s*(.-)%s*$") or ""
  if trimmed == "" or trimmed:find("[%c%z]") then
    return nil, "Enter the permanent Auth Code from /login in Ryuu's Discord."
  end
  value = trimmed:gsub(" +", "")
  if #value < 4 or #value > 128 then
    return nil, "Enter the permanent Auth Code from /login in Ryuu's Discord."
  end
  return value
end

function auth.normalize_session_cookie(value)
  value = tostring(value or ""):match("^%s*(.-)%s*$") or ""
  value = value:gsub("^[Cc]ookie:%s*", "")
  local extracted = value:match("^session=([^;%s]+)")
  if extracted then value = extracted end
  if value == "" or #value > 8192 or value:find("[%c%z%s;]") then
    return nil, "Invalid Ryuu session cookie."
  end
  return value
end

function auth.parse_cookie_jar(jar_text)
  if type(jar_text) ~= "string" or jar_text == "" then return nil end
  local found = nil
  for line in jar_text:gmatch("[^\r\n]+") do
    local clean = line:gsub("^#HttpOnly_", "")
    if clean:sub(1, 1) ~= "#" then
      local cols = {}
      for field in (clean .. "\t"):gmatch("([^\t]*)\t") do
        cols[#cols + 1] = field
      end
      if #cols >= 7 then
        local domain = tostring(cols[1] or ""):lower():gsub("^%.", "")
        local name = cols[6]
        local val = cols[7]
        if (domain == "ryuu.lol" or domain == "generator.ryuu.lol")
            and name == "session" and type(val) == "string" and val ~= "" then
          found = val
        end
      end
    end
  end
  return found
end

function auth.parse_profile_html(html)
  if type(html) ~= "string" or html == "" then return nil end
  local body_tag = html:match("<[Bb][Oo][Dd][Yy][^>]*>") or html
  local ost_logged_in = tostring(
    body_tag:match('[Dd][Aa][Tt][Aa]%-[Oo][Ss][Tt]%-[Ll][Oo][Gg][Gg][Ee][Dd]%-[Ii][Nn]%s*=%s*"([^"]*)"')
    or body_tag:match("[Dd][Aa][Tt][Aa]%-[Oo][Ss][Tt]%-[Ll][Oo][Gg][Gg][Ee][Dd]%-[Ii][Nn]%s*=%s*'([^']*)'")
    or ""
  ):lower() == "true"

  local auth_key = body_tag:match('[Dd][Aa][Tt][Aa]%-[Oo][Ss][Tt]%-[Aa][Uu][Tt][Hh]%-[Kk][Ee][Yy]%s*=%s*"([^"]*)"')
    or body_tag:match("[Dd][Aa][Tt][Aa]%-[Oo][Ss][Tt]%-[Aa][Uu][Tt][Hh]%-[Kk][Ee][Yy]%s*=%s*'([^']*)'")
    or ""
  auth_key = auth_key:match("^%s*(.-)%s*$") or ""
  if has_forbidden_header_chars(auth_key) then auth_key = "" end

  -- Discord sessions on generator.ryuu.lol keep data-ost-logged-in="false"
  -- while populating data-ost-auth-key, #profile-container, #downloads-left,
  -- and /logout. Require at least one real authenticated HTML marker (never
  -- match CSS selectors like `#profile-container {` on the logged-out page).
  local profile_block = html:match('<[Dd][Ii][Vv][^>]*id=["\']profile%-container["\'][^>]*>.-</div>')
    or html:match('id=["\']profile%-container["\'].-</div>')
  local downloads_user_id =
    html:match('id=["\']downloads%-left["\'][^>]*data%-user%-id=["\'](%d+)["\']')
    or html:match('data%-user%-id=["\'](%d+)["\'][^>]*id=["\']downloads%-left["\']')
  local has_logout = html:find('href="/logout"', 1, true) ~= nil
    or html:find("href='/logout'", 1, true) ~= nil
  if not (ost_logged_in or auth_key ~= "" or profile_block ~= nil
      or downloads_user_id ~= nil or has_logout) then
    return nil
  end

  local search_profile = profile_block or html
  local display_name = search_profile:match('class=["\'][^"\']*profile%-name[^"\']*["\'][^>]*>([^<]+)<')
    or html:match('class=["\'][^"\']*profile%-name[^"\']*["\'][^>]*>([^<]+)<')
    or ""
  display_name = html_unescape(display_name):match("^%s*(.-)%s*$") or ""
  if display_name == "" then display_name = "Ryuu account" end

  local raw_avatar = search_profile:match('<[Ii][Mm][Gg][^>]*src=["\']([^"\']+)["\']')
    or html:match('<[Ii][Mm][Gg][^>]*src=["\'](https://cdn%.discordapp%.com/avatars/[^"\']+)["\']')
    or ""
  local avatar_url = safe_avatar_url(raw_avatar)

  local has_daily_limit = downloads_user_id ~= nil
    or html:find('id="downloads-left"', 1, true) ~= nil
    or html:find("id='downloads-left'", 1, true) ~= nil
  local user_id = downloads_user_id or html:match('data%-user%-id=["\'](%d+)["\']') or ""

  return {
    logged_in = true,
    auth_key = auth_key,
    account = {
      displayName = display_name,
      avatarUrl = avatar_url,
      userId = user_id,
      hasDailyLimit = has_daily_limit,
    },
  }
end

local function account_from_record(record)
  local acc = type(record) == "table" and type(record.account) == "table" and record.account or {}
  local name = tostring(acc.displayName or ""):match("^%s*(.-)%s*$") or ""
  if name == "" then name = "Ryuu account" end
  return {
    displayName = name,
    avatarUrl = safe_avatar_url(acc.avatarUrl),
    userId = type(acc.userId) == "string" and acc.userId:match("^%d+$") and acc.userId or "",
    hasDailyLimit = acc.hasDailyLimit == true,
  }
end

local function public_status(record, quota)
  local result = {
    success = true,
    configured = true,
    account = account_from_record(record),
  }
  if type(quota) == "table" then
    result.quota = quota
  end
  return result
end

local exchange_seq = 0
local function exchange_auth_code_default(code)
  local parent = fs.parent_path(SESSION_FILE)
  if not fs.exists(parent) and fs.create_directories(parent) == false then
    return nil, "storage_failed", "Could not prepare temporary login storage."
  end
  exchange_seq = exchange_seq + 1
  local stamp = tostring(os.time()) .. "." .. tostring(exchange_seq)
  local body_path = SESSION_FILE .. ".body." .. stamp .. ".tmp"
  local jar_path = SESSION_FILE .. ".jar." .. stamp .. ".tmp"
  local out_path = SESSION_FILE .. ".out." .. stamp .. ".tmp"

  local function cleanup()
    pcall(os.remove, body_path)
    pcall(os.remove, jar_path)
    pcall(os.remove, out_path)
  end

  local payload = "auth_code=" .. urlencode(code)
  if m_utils.write_file(body_path, payload) == false then
    cleanup()
    return nil, "storage_failed", "Could not prepare auth code request."
  end
  m_utils.exec("chmod 600 -- " .. shell_quote(body_path))
  m_utils.write_file(jar_path, "")
  m_utils.exec("chmod 600 -- " .. shell_quote(jar_path))
  m_utils.write_file(out_path, "")
  m_utils.exec("chmod 600 -- " .. shell_quote(out_path))

  local cmd = table.concat({
    "curl -sSL --proto =https --proto-redir =https",
    "--connect-timeout 10 --max-time 20",
    "-H 'Content-Type: application/x-www-form-urlencoded'",
    "-c", shell_quote(jar_path),
    "-b", shell_quote(jar_path),
    "-d", shell_quote("@" .. body_path),
    "-o", shell_quote(out_path),
    "-w '%{http_code}\\t%{url_effective}'",
    shell_quote(RYUU_BASE_URL .. "/login/auth"),
    "2>/dev/null",
  }, " ")

  local pipe = io.popen(cmd, "r")
  local meta = pipe and pipe:read("*a") or ""
  if pipe then pipe:close() end

  local html = m_utils.read_file(out_path) or ""
  local jar = m_utils.read_file(jar_path) or ""
  cleanup()

  local status_str, effective_url = meta:match("^(%d+)\t(.*)$")
  local status = tonumber(status_str)
  if not status or status == 0 then
    return nil, "service_unavailable", "Could not reach generator.ryuu.lol."
  end
  return {
    status = status,
    effective_url = effective_url or "",
    body = html,
    session = auth.parse_cookie_jar(jar),
  }
end

local function resolve_deps(deps)
  deps = deps or {}
  return {
    get = deps.get or http_client.get,
    decode = deps.decode or cjson.decode,
    load = deps.load or load_default,
    save = deps.save or save_default,
    remove = deps.remove or remove_default,
    now = deps.now or os.time,
    exchange_code = deps.exchange_code or exchange_auth_code_default,
    refresh = deps.refresh == true,
  }
end

local function fetch_quota(account, d)
  if type(account) ~= "table" or account.hasDailyLimit ~= true
      or type(account.userId) ~= "string" or not account.userId:match("^%d+$") then
    return nil
  end
  local ok_get, resp = pcall(d.get,
    RYUU_BASE_URL .. "/api/download_count/" .. account.userId,
    { timeout = 6 })
  if not ok_get or type(resp) ~= "table" or tonumber(resp.status) ~= 200 then
    return nil
  end
  local ok_dec, data = pcall(d.decode, resp.body or "")
  if not ok_dec or type(data) ~= "table" or type(data.count) ~= "number" then
    return nil
  end
  local used = math.max(0, math.floor(data.count))
  local remaining = math.max(0, FREE_DAILY_LIMIT - used)
  local quota = {
    dailyUsage = used,
    dailyLimit = FREE_DAILY_LIMIT,
    downloadsRemaining = remaining,
    resetInSeconds = tonumber(data.reset_in_seconds),
  }
  _cached_quota = quota
  _cached_quota_at = d.now()
  return quota
end

local function fetch_profile_with_session(session_cookie, d)
  local ok_get, resp = pcall(d.get, RYUU_BASE_URL .. "/", {
    headers = { ["Cookie"] = "session=" .. session_cookie },
    timeout = 15,
    follow_redirects_with_credentials = false,
  })
  if not ok_get or type(resp) ~= "table" then
    return nil, "service_unavailable", "Could not reach generator.ryuu.lol."
  end
  local status = tonumber(resp.status)
  if status ~= 200 then
    if status == 401 or status == 403 or status == 302 then
      return nil, "not_signed_in", "Ryuu session is not signed in."
    end
    return nil, "service_unavailable", "Ryuu's Manifests is temporarily unavailable."
  end
  local parsed = auth.parse_profile_html(resp.body or "")
  if not parsed then
    return nil, "not_signed_in", "Ryuu session is not signed in."
  end
  return parsed
end

function auth.sign_in_with_code(input, deps)
  local code, code_error = auth.normalize_code(input)
  if not code then
    return { success = false, errorCode = "invalid_code", error = code_error }
  end
  local d = resolve_deps(deps)
  local exchanged, err_code, err_msg = d.exchange_code(code)
  if type(exchanged) ~= "table" then
    return {
      success = false,
      errorCode = err_code or "service_unavailable",
      error = err_msg or "Could not verify the Ryuu auth code.",
    }
  end

  local effective = tostring(exchanged.effective_url or "")
  if effective:find("/login", 1, true) or effective:find("invalid_auth", 1, true) then
    return {
      success = false,
      errorCode = "invalid_code",
      error = "Invalid Ryuu auth code. Use the permanent Auth Code from /login in Discord (not the short login code).",
    }
  end

  local parsed = auth.parse_profile_html(exchanged.body or "")
  if not parsed then
    return {
      success = false,
      errorCode = "invalid_code",
      error = "Invalid Ryuu auth code. Use the permanent Auth Code from /login in Discord (not the short login code).",
    }
  end

  local session_cookie = type(exchanged.session) == "string" and exchanged.session or ""
  if has_forbidden_header_chars(session_cookie) then session_cookie = "" end
  local auth_key = parsed.auth_key ~= "" and parsed.auth_key or code

  local now = d.now()
  local record = {
    session = session_cookie,
    auth_key = auth_key,
    account = parsed.account,
    saved_at = now,
    session_expires_at = session_cookie ~= "" and (now + SESSION_TTL_SECONDS) or 0,
  }
  if d.save(record) ~= true then
    return {
      success = false,
      errorCode = "storage_failed",
      error = "Could not save the Ryuu session.",
    }
  end
  _cached_quota = nil
  _cached_quota_at = 0
  local quota = fetch_quota(record.account, d)
  return public_status(record, quota)
end

function auth.adopt_session(cookie_input, deps)
  local cookie_val, cookie_err = auth.normalize_session_cookie(cookie_input)
  if not cookie_val then
    return { success = false, configured = false, errorCode = "invalid_session", error = cookie_err }
  end
  local d = resolve_deps(deps)
  local parsed, err_code, err_msg = fetch_profile_with_session(cookie_val, d)
  if not parsed then
    return {
      success = false,
      configured = false,
      errorCode = err_code or "not_signed_in",
      error = err_msg or "Ryuu session is not signed in.",
    }
  end

  local now = d.now()
  local record = {
    session = cookie_val,
    auth_key = parsed.auth_key or "",
    account = parsed.account,
    saved_at = now,
    session_expires_at = now + SESSION_TTL_SECONDS,
  }
  if d.save(record) ~= true then
    return {
      success = false,
      configured = false,
      errorCode = "storage_failed",
      error = "Could not save the Ryuu session.",
    }
  end
  _cached_quota = nil
  _cached_quota_at = 0
  local quota = fetch_quota(record.account, d)
  return public_status(record, quota)
end

function auth.status(deps)
  local d = resolve_deps(deps)
  local record = d.load()
  if type(record) ~= "table" then
    return { success = true, configured = false }
  end

  local now = d.now()
  local has_key = type(record.auth_key) == "string" and not has_forbidden_header_chars(record.auth_key)
  local has_session = type(record.session) == "string" and not has_forbidden_header_chars(record.session)
  local session_exp = tonumber(record.session_expires_at) or 0
  local session_expired = has_session and session_exp > 0 and session_exp <= now + 300

  if not has_key and not has_session then
    return { success = true, configured = false }
  end

  if not d.refresh and not session_expired then
    local quota = nil
    if _cached_quota and (now - _cached_quota_at) <= STATUS_CACHE_TTL then
      quota = _cached_quota
    end
    return public_status(record, quota)
  end

  -- Verify live session when refresh requested or session nearing expiry.
  if has_session and not session_expired then
    local parsed, err_code = fetch_profile_with_session(record.session, d)
    if parsed then
      record.account = parsed.account
      if parsed.auth_key ~= "" then record.auth_key = parsed.auth_key end
      d.save(record)
      local quota = fetch_quota(record.account, d)
      return public_status(record, quota)
    elseif err_code == "service_unavailable" then
      return public_status(record, _cached_quota)
    end
  end

  -- Session expired or rejected: if we hold a permanent auth_key, silently
  -- re-mint a fresh session and refresh the profile.
  if has_key then
    local refreshed = auth.sign_in_with_code(record.auth_key, deps)
    if refreshed and refreshed.success and refreshed.configured then
      return refreshed
    end
    if refreshed and refreshed.errorCode == "service_unavailable" then
      return public_status(record, _cached_quota)
    end
  end

  d.remove()
  _cached_quota = nil
  _cached_quota_at = 0
  return {
    success = true,
    configured = false,
    errorCode = "session_expired",
    error = "The Ryuu session expired. Sign in again.",
  }
end

function auth.get_auth_headers(deps)
  local d = resolve_deps(deps)
  local record = d.load()
  if type(record) ~= "table" then
    return nil, { code = "not_signed_in", message = "Sign in to Ryuu's Manifests first." }
  end

  local now = d.now()
  local has_key = type(record.auth_key) == "string" and not has_forbidden_header_chars(record.auth_key)
  local has_session = type(record.session) == "string" and not has_forbidden_header_chars(record.session)
  local session_exp = tonumber(record.session_expires_at) or 0
  local session_fresh = has_session and (session_exp == 0 or session_exp > now + 300)

  if not has_key and not session_fresh then
    if has_session then
      -- Refresh or confirm expiry once when no permanent auth_key is stored.
      local live = auth.status({
        get = d.get, decode = d.decode, load = d.load, save = d.save,
        remove = d.remove, now = d.now, exchange_code = d.exchange_code,
        refresh = true,
      })
      if not (live and live.configured) then
        return nil, { code = "session_expired", message = "The Ryuu session expired. Sign in again." }
      end
      record = d.load() or record
      has_key = type(record.auth_key) == "string" and not has_forbidden_header_chars(record.auth_key)
      has_session = type(record.session) == "string" and not has_forbidden_header_chars(record.session)
      session_fresh = has_session
    else
      return nil, { code = "not_signed_in", message = "Sign in to Ryuu's Manifests first." }
    end
  end

  local lines = {}
  if has_key then
    lines[#lines + 1] = "X-Auth-Key: " .. record.auth_key
  end
  if session_fresh then
    lines[#lines + 1] = "Cookie: session=" .. record.session
  end
  if #lines == 0 then
    return nil, { code = "not_signed_in", message = "Sign in to Ryuu's Manifests first." }
  end
  return table.concat(lines, "\n")
end

function auth.clear(deps)
  local d = resolve_deps(deps)
  _cached_quota = nil
  _cached_quota_at = 0
  if d.remove() ~= true then
    return { success = false, configured = true, error = "Could not remove the Ryuu session." }
  end
  return { success = true, configured = false }
end

return auth
