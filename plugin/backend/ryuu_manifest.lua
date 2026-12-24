local cjson = require("json")
local config = require("config")
local http_client = require("http_client")
local ryuu_auth = require("ryuu_auth")
local domain = require("lua_tools_domain")
local source_limits = require("source_limits")

local manifests = {}

local RYUU_BASE_URL = "https://generator.ryuu.lol"
local SOURCE_NAME = "Ryuu"
local PROVIDER_ID = "ryuu.lol"

function manifests.download_candidate(appid, deps)
  appid = domain.positive_appid(appid)
  if not appid then
    return nil, { code = "invalid_appid", message = "Invalid Steam app ID." }
  end
  deps = deps or {}
  local auth_header, auth_error =
    (deps.get_auth_headers or ryuu_auth.get_auth_headers)(deps.auth_deps)
  if not auth_header then return nil, auth_error end
  return {
    url = RYUU_BASE_URL .. "/api/download/" .. tostring(appid) .. "?file_type=manifest",
    authHeader = auth_header,
    source = SOURCE_NAME,
    provider = PROVIDER_ID,
    successCode = 200,
  }
end

function manifests.check(appid, deps)
  appid = domain.positive_appid(appid)
  if not appid then
    return {
      available = false,
      status = "invalid_appid",
    }
  end
  deps = deps or {}
  local auth_status = (deps.auth_status or ryuu_auth.status)(deps.auth_deps)
  if type(auth_status) ~= "table" or auth_status.configured ~= true then
    return {
      available = false,
      locked = true,
      needsLogin = true,
      authProvider = PROVIDER_ID,
      status = "auth_required",
    }
  end

  local download_url = RYUU_BASE_URL .. "/api/download/" .. tostring(appid) .. "?file_type=manifest"
  local head_fn = deps.head or http_client.head
  local ok_head, resp = pcall(head_fn, download_url, {
    headers = { ["User-Agent"] = config.USER_AGENT },
    timeout = 6,
  })
  local status = ok_head and type(resp) == "table" and tonumber(resp.status) or nil
  if status == 200 then
    return {
      available = true,
      locked = false,
      needsLogin = true,
      authProvider = PROVIDER_ID,
      status = "available",
    }
  end
  if status == 404 then
    return {
      available = false,
      locked = false,
      needsLogin = true,
      authProvider = PROVIDER_ID,
      status = "unavailable",
    }
  end
  if status then
    local limit_code = source_limits.classify(status, resp.body)
    if limit_code then
      return {
        available = false,
        locked = false,
        needsLogin = true,
        authProvider = PROVIDER_ID,
        status = limit_code,
        limitCode = limit_code,
      }
    end
  end

  -- Fallback if HEAD is ever gated or rejected: query public manifestinfo.
  if status == nil or status == 403 or status == 405 then
    local get_fn = deps.get or http_client.get
    local ok_info, info_resp = pcall(get_fn,
      RYUU_BASE_URL .. "/manifestinfo/" .. tostring(appid), {
        headers = { ["User-Agent"] = config.USER_AGENT },
        timeout = 6,
      })
    if ok_info and type(info_resp) == "table" and tonumber(info_resp.status) == 200 then
      local ok_dec, data = pcall(deps.decode or cjson.decode, info_resp.body or "")
      if ok_dec and type(data) == "table" and type(data.branch_manifests) == "table"
          and next(data.branch_manifests) ~= nil then
        return {
          available = true,
          locked = false,
          needsLogin = true,
          authProvider = PROVIDER_ID,
          status = "available",
        }
      end
    end
  end

  return {
    available = false,
    locked = false,
    needsLogin = true,
    authProvider = PROVIDER_ID,
    status = "unavailable",
  }
end

return manifests
