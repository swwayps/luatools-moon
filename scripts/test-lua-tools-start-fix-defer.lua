#!/usr/bin/env luajit

package.path = "plugin/backend/?.lua;" .. package.path

local failures = 0
local function check(name, cond)
  if cond then print("ok   " .. name)
  else print("FAIL " .. name); failures = failures + 1 end
end

local ok_json, json = pcall(require, "cjson")
if not ok_json then
  -- Minimal JSON codec fallback when running under plain Lua without lua-cjson.
  local function encode(v)
    local t = type(v)
    if t == "nil" then return "null" end
    if t == "boolean" then return v and "true" or "false" end
    if t == "number" then return tostring(v) end
    if t == "string" then
      return '"' .. v:gsub('\\', '\\\\'):gsub('"', '\\"'):gsub('\n', '\\n') .. '"'
    end
    if t == "table" then
      local is_arr, n = true, 0
      for k in pairs(v) do
        if type(k) ~= "number" or k < 1 or math.floor(k) ~= k then is_arr = false; break end
        if k > n then n = k end
      end
      local out = {}
      if is_arr and n > 0 then
        for i = 1, n do out[#out + 1] = encode(v[i]) end
        return "[" .. table.concat(out, ",") .. "]"
      end
      for k, val in pairs(v) do
        out[#out + 1] = encode(tostring(k)) .. ":" .. encode(val)
      end
      return "{" .. table.concat(out, ",") .. "}"
    end
    return "null"
  end
  json = {
    encode = encode,
    decode = function() return {} end,
  }
end

local decoded_last
local orig_encode = json.encode
package.loaded.json = {
  encode = function(v)
    decoded_last = v
    return orig_encode(v)
  end,
  decode = json.decode,
}
package.loaded.millennium = {
  steam_path = function() return "/steam" end,
  ready = function() end,
  add_browser_js = function() end,
  add_browser_css = function() end,
  version = function() return "lumen-test" end,
}
package.loaded.fs = {
  join = function(...) return table.concat({ ... }, "/"):gsub("/+", "/") end,
  exists = function() return true end,
  create_directories = function() return true end,
  parent_path = function(p) return p:match("^(.*)/[^/]+$") or "" end,
}
package.loaded.utils = {
  read_file = function() return nil end,
  write_file = function() return true end,
  exec = function() return true end,
  getenv = function() return "/tmp" end,
  ensure_temp_download_dir = function() return "/tmp/luatools-test" end,
}
package.loaded.plugin_logger = { log = function() end, warn = function() end, error = function() end }
package.loaded.paths = { backend_path = function(name) return "/tmp/lt-test/" .. name end }
package.loaded.locales = { load = function() return {} end, get = function() return {} end }
package.loaded.settings_manager = {
  load = function() return {} end,
  get = function() return nil end,
  apply_changes = function() return { success = true } end,
}
package.loaded.config = { APP_VERSION = "test" }
package.loaded.api_manifest = { load = function() return {} end }
package.loaded.downloads = {}
package.loaded.ryuu_auth = { status = function() return { configured = false } end }
package.loaded.ryuu_manifest = {}
package.loaded.lua_tools_auth = { status = function() return { configured = true } end }
package.loaded.lua_tools_fix_index = { lookup = function() return nil end }
package.loaded.lua_tools_recommended_add = { start = function() return { success = true } end }
package.loaded.steam_utils = {
  detect_steam_install_path = function() return "/steam" end,
  get_game_install_path_response = function(appid)
    return { success = true, installPath = "/games/Avatar", appid = appid }
  end,
  get_game_install_state = function()
    return { found = true, complete = true, installPath = "/games/Avatar" }
  end,
}

local FIX_ID = "f1e6f21a-6025-45d0-8802-e5ff4667a095"
local MANIFEST_LUA = 'addappid(2840770)\naddappid(2840771,1,"' .. string.rep("a", 64) .. '")\nsetManifestid(2840771,"1313257464760795001")\n'

local state = {
  selected = {
    id = FIX_ID,
    category = "bypass",
    title = "voices38",
    hasFix = true,
    hasManifest = true,
  },
  resolved_slots = {},
  availability = { ready = true, offline = false, missing = 0, targets = 1 },
  publish_calls = {},
  build_ready = false,
  apply_calls = {},
  mark_ready_calls = {},
  queue_calls = {},
  abort_calls = 0,
  begin_calls = {},
}

package.loaded.lua_tools_fixes = {
  get_game = function(appid)
    return { appid = appid, name = "Avatar", fixes = { state.selected } }
  end,
  resolve_download = function(fix_id, slot)
    state.resolved_slots[#state.resolved_slots + 1] = slot
    return { url = "https://cdn.example/" .. fix_id .. "/" .. slot }
  end,
}
package.loaded.http_client = {
  get = function()
    return { status = 200, body = MANIFEST_LUA }
  end,
}
package.loaded.fixes = {
  apply_game_fix = function(appid, url, install_path)
    state.apply_calls[#state.apply_calls + 1] = { appid = appid, url = url, install_path = install_path }
    return { success = true }
  end,
  mark_apply_ready = function(appid)
    state.mark_ready_calls[#state.mark_ready_calls + 1] = appid
    return { success = true }
  end,
}
package.loaded.lua_tools_fix_state = {
  validate_manifest = function(body, appid)
    if type(body) ~= "string" or not body:find("addappid%(" .. tostring(appid)) then
      return false, "manifest_appid_mismatch"
    end
    return true
  end,
  abort = function() state.abort_calls = state.abort_calls + 1; return true end,
  begin = function(appid, fix, staged)
    state.begin_calls[#state.begin_calls + 1] = { appid = appid, fix = fix, staged = staged }
    return true
  end,
  get_pending = function() return nil end,
  get_applied = function() return nil end,
}
package.loaded.lua_tools_auto_fix = {
  queue = function(appid, fix_id, deps)
    state.queue_calls[#state.queue_calls + 1] = { appid = appid, fix_id = fix_id, deps = deps }
    return true
  end,
  cancel = function() return { success = true } end,
  tick = function() return {} end,
}
package.loaded.manifestpins = {
  default_ctx = function()
    return { config_path = "/cfg/config.yaml", steam_root = "/steam", stplug_dir = "/steam/config/stplug-in" }
  end,
  recommended_manifest_availability = function()
    return state.availability
  end,
  install_luatools_manifest = function(ctx, appid, body)
    state.publish_calls[#state.publish_calls + 1] = { ctx = ctx, appid = appid, body = body }
    return true, { appid = appid, pinned = 1 }
  end,
  recommended_build_ready = function()
    return state.build_ready
  end,
}

local function reset_state(overrides)
  state.resolved_slots = {}
  state.publish_calls = {}
  state.apply_calls = {}
  state.mark_ready_calls = {}
  state.queue_calls = {}
  state.abort_calls = 0
  state.begin_calls = {}
  state.availability = { ready = true, offline = false, missing = 0, targets = 1 }
  state.build_ready = false
  state.selected = {
    id = FIX_ID,
    category = "bypass",
    title = "voices38",
    hasFix = true,
    hasManifest = true,
  }
  for k, v in pairs(overrides or {}) do state[k] = v end
end

dofile("plugin/backend/main.lua")

-- Case 1: Installed build differs from manifest-pinned build -> publish pins,
-- do NOT resolve/extract fix archive, queue auto_fix, return deferred + needsValidation.
reset_state({ build_ready = false })
StartLuaToolsFix({ appid = 2840770, fixId = FIX_ID, gameName = "Avatar", installPath = "/games/Avatar" })
check("DF1 build mismatch publishes .lua + ManifestPins atomically",
  #state.publish_calls == 1
    and state.publish_calls[1].appid == 2840770
    and state.publish_calls[1].ctx.stplug_dir == "/steam/config/stplug-in")
check("DF2 build mismatch skips resolving and extracting the fix zip",
  #state.resolved_slots == 1 and state.resolved_slots[1] == "manifest"
    and #state.apply_calls == 0 and #state.begin_calls == 0)
check("DF3 build mismatch queues auto_fix with seenInstallActivity and observedManifest",
  #state.queue_calls == 1
    and state.queue_calls[1].appid == 2840770
    and state.queue_calls[1].fix_id == FIX_ID
    and state.queue_calls[1].deps
    and state.queue_calls[1].deps.seenInstallActivity == true
    and state.queue_calls[1].deps.observedManifest == true)
check("DF4 build mismatch returns deferred + needsValidation + autoApplyQueued",
  decoded_last and decoded_last.success == true
    and decoded_last.deferred == true
    and decoded_last.needsValidation == true
    and decoded_last.autoApplyQueued == true
    and decoded_last.pinned == 1)

-- Case 2: Installed build ALREADY matches pinned build -> publish pins and
-- resolve + extract fix archive immediately without queueing auto_fix.
reset_state({ build_ready = true })
StartLuaToolsFix({ appid = 2840770, fixId = FIX_ID, gameName = "Avatar", installPath = "/games/Avatar" })
check("DF5 matching build extracts immediately without queueing auto_fix",
  #state.publish_calls == 1
    and #state.queue_calls == 0
    and #state.resolved_slots == 2
    and state.resolved_slots[1] == "manifest"
    and state.resolved_slots[2] == "fix"
    and #state.apply_calls == 1
    and #state.begin_calls == 1
    and state.begin_calls[1].staged == ""
    and decoded_last and decoded_last.success == true
    and decoded_last.deferred == nil)

-- Case 3: Manifest-only fix on build mismatch -> publish pins, do NOT queue
-- auto_fix (no zip to apply), still return deferred + needsValidation.
reset_state({
  build_ready = false,
  selected = { id = FIX_ID, category = "bypass", title = "manifest-only", hasFix = false, hasManifest = true },
})
StartLuaToolsFix({ appid = 2840770, fixId = FIX_ID, gameName = "Avatar", installPath = "/games/Avatar" })
check("DF6 manifest-only build mismatch skips auto_fix queue and prompts validation",
  #state.publish_calls == 1
    and #state.queue_calls == 0
    and #state.apply_calls == 0
    and #state.mark_ready_calls == 0
    and decoded_last and decoded_last.success == true
    and decoded_last.deferred == true
    and decoded_last.needsValidation == true
    and decoded_last.autoApplyQueued == false)

-- Case 4: Offline manifest server with missing local manifests -> refuse before
-- touching config.yaml or extracting files.
reset_state({
  availability = { ready = false, offline = true, missing = 2, targets = 2 },
  build_ready = false,
})
StartLuaToolsFix({ appid = 2840770, fixId = FIX_ID, gameName = "Avatar", installPath = "/games/Avatar" })
check("DF7 offline manifest server refuses before publishing pins or extracting",
  #state.publish_calls == 0
    and #state.queue_calls == 0
    and #state.apply_calls == 0
    and decoded_last and decoded_last.success == false
    and decoded_last.errorCode == "manifest_server_unavailable")

if failures > 0 then os.exit(1) end
print("ALL START FIX DEFER CHECKS PASSED")
