local cjson = require("json")
local http_client = require("http_client")
local lua_tools_auth = require("lua_tools_auth")
local domain = require("lua_tools_domain")

local manifests = {}

local API_BASE_URL = "https://lua.tools"
local DISCOVERY_URL = "http://167.235.229.108/check_apis"
local DISCOVERY_USER_AGENT = "secretgoonpoon"
local DEFAULT_SOURCE = "Luie"

local function valid_source_name(name)
  return type(name) == "string"
    and #name > 0
    and #name <= 64
    and name:match("^[A-Za-z0-9._-]+$") ~= nil
end

manifests.is_valid_source_name = valid_source_name

function manifests.download_candidate(appid, source_name, deps)
  if type(source_name) == "table" and deps == nil then
    deps = source_name
    source_name = DEFAULT_SOURCE
  end
  appid = domain.positive_appid(appid)
  if not appid then
    return nil, { code = "invalid_appid", message = "Invalid Steam app ID." }
  end
  if source_name == nil or source_name == "" then
    source_name = DEFAULT_SOURCE
  elseif type(source_name) == "string" and source_name:lower() == "luie" then
    source_name = DEFAULT_SOURCE
  end
  if not valid_source_name(source_name) then
    return nil, { code = "invalid_source", message = "Invalid manifest source name." }
  end
  deps = deps or {}
  local token, token_error = (deps.get_token or lua_tools_auth.get_valid_access_token)(deps.auth_deps)
  if not token then return nil, token_error end
  return {
    url = API_BASE_URL .. "/api/manifest/download?appid=" .. tostring(appid)
      .. "&source=" .. source_name,
    bearer = token,
    source = source_name,
    successCode = 200,
  }
end

function manifests.check_all(appid, deps)
  appid = domain.positive_appid(appid)
  if not appid then
    return {
      available = false,
      status = "invalid_appid",
      sources = {},
      availableSources = {},
    }
  end
  deps = deps or {}
  local auth_status = (deps.auth_status or lua_tools_auth.status)(deps.auth_deps)
  if type(auth_status) ~= "table" or auth_status.configured ~= true then
    return {
      available = false,
      locked = true,
      needsLogin = true,
      status = "auth_required",
      sources = {},
      availableSources = {},
    }
  end

  -- allow_http is an explicit request for plaintext, honoured by the Lumen HTTP
  -- shim (which defaults to TLS) and ignored by Millennium's, which has no such
  -- option and permits http anyway. Either way it records the intent at the call
  -- site rather than leaving the plaintext fetch looking accidental.
  --
  -- This endpoint has no TLS at all: it is reachable only by bare IP, which cannot
  -- present a valid certificate. The exposure is real and deliberate —
  -- the queried AppID and the fixed discovery User-Agent both travel in the
  -- clear, and an observer on the path can force the "unavailable" answer. The
  -- failure mode is fail-closed (the source reports unavailable), so nothing is
  -- installed on a forged reply. Moving this probe behind a hostname with a
  -- certificate is the actual fix and needs a server-side change.
  local response = (deps.get or http_client.get)(
    DISCOVERY_URL .. "?appid=" .. tostring(appid), {
      headers = { ["User-Agent"] = DISCOVERY_USER_AGENT },
      timeout = 8,
      allow_http = true,
    })
  if type(response) ~= "table" or tonumber(response.status) ~= 200 then
    return {
      available = false,
      locked = false,
      needsLogin = true,
      status = "unavailable",
      sources = {},
      availableSources = {},
    }
  end
  local ok, statuses = pcall(deps.decode or cjson.decode, response.body or "")
  if not ok or type(statuses) ~= "table" then
    return {
      available = false,
      locked = false,
      needsLogin = true,
      status = "unavailable",
      sources = {},
      availableSources = {},
    }
  end

  local sources = {}
  local available_sources = {}
  for name, state in pairs(statuses) do
    if valid_source_name(name) and type(state) == "string" then
      sources[name] = state
      if state == "available" then
        available_sources[#available_sources + 1] = name
      end
    end
  end
  table.sort(available_sources, function(a, b)
    if a == DEFAULT_SOURCE then return true end
    if b == DEFAULT_SOURCE then return false end
    return a < b
  end)

  local primary_status = #available_sources > 0 and "available"
    or (type(statuses[DEFAULT_SOURCE]) == "string" and statuses[DEFAULT_SOURCE])
    or "unavailable"

  return {
    available = #available_sources > 0,
    locked = false,
    needsLogin = true,
    status = primary_status,
    sources = sources,
    availableSources = available_sources,
  }
end

function manifests.check(appid, deps)
  return manifests.check_all(appid, deps)
end

return manifests
