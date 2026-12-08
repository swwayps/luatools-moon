#!/usr/bin/env luajit
-- Unit tests verifying that finalizing a file-based overlay clears any stale
-- FakeAppIds[appid] entry in ~/.config/SLSsteam/config.yaml without failing
-- when no entry or config.yaml exists.

package.path = "plugin/backend/?.lua;" .. package.path

local TMP = "/tmp/lt-overlay-fakeappids-test"
os.execute("rm -rf '" .. TMP .. "' && mkdir -p '" .. TMP .. "/home/.config/SLSsteam'")
local CFG = TMP .. "/home/.config/SLSsteam/config.yaml"

local apply_status = { success = true, state = { status = "done" } }
local pending_fix = nil
local install_manifest_ok = true
local complete_ok = true

package.preload.json = function()
  return {
    encode = function(value) return value end,
    decode = function(value) return value end,
  }
end
package.preload.plugin_logger = function()
  return { log = function() end, warn = function() end, error = function() end }
end
package.preload.utils = function()
  return {
    getenv = function(key)
      if key == "HOME" then return TMP .. "/home" end
      if key == "XDG_CONFIG_HOME" then return TMP .. "/home/.config" end
      return os.getenv(key)
    end,
  }
end
package.preload.fs = function()
  return {
    join = function(...) return table.concat({ ... }, "/") end,
    remove = function() return true end,
  }
end
package.preload.steam_utils = function()
  return { detect_steam_install_path = function() return TMP .. "/steam" end }
end
package.preload.fixes = function()
  return {
    get_apply_status = function()
      return {
        success = apply_status.success,
        state = { status = apply_status.state.status },
      }
    end,
  }
end
package.preload.lua_tools_fix_state = function()
  return {
    get_pending = function() return pending_fix end,
    install_staged_manifest = function()
      if install_manifest_ok then return true end
      return false, "manifest_failed"
    end,
    abort = function() pending_fix = nil; return true end,
    complete = function() return complete_ok end,
    get_applied = function() return { fixId = "fix-1" } end,
  }
end
package.preload.slsteam = function()
  return dofile("plugin/backend/slsteam.lua")
end

for _, name in ipairs({
  "millennium", "http_client", "paths", "plugin_utils",
  "locales.manager", "api_manifest", "downloads",
  "lua_tools_auth", "lua_tools_fixes", "lua_tools_fix_index",
  "lua_tools_recommended_add", "lua_tools_auto_fix", "settings.manager",
  "auto_update", "launchopts", "fix_overlays", "launcherfix",
}) do
  package.preload[name] = function() return {} end
end

-- Override os.getenv for slsteam.lua's config_root() lookup.
local real_getenv = os.getenv
os.getenv = function(key)
  if key == "HOME" then return TMP .. "/home" end
  if key == "XDG_CONFIG_HOME" then return TMP .. "/home/.config" end
  return real_getenv(key)
end

dofile("plugin/backend/main.lua")

local fails = 0
local function check(name, cond)
  if cond then
    print("ok   " .. name)
  else
    print("FAIL " .. name)
    fails = fails + 1
  end
end

local function write_cfg(text)
  local f = assert(io.open(CFG, "w"))
  f:write(text)
  f:close()
end

local function read_cfg()
  local f = io.open(CFG, "r")
  if not f then return nil end
  local s = f:read("*a")
  f:close()
  return s
end

local INITIAL_CFG = [[
PlayNotOwnedGames: yes
FakeAppIds:
  285900: 480
  570: 480
AdditionalApps:
  - 12345
]]

-- 1. While still downloading, stale FakeAppIds[appid] must NOT be cleared yet.
write_cfg(INITIAL_CFG)
apply_status = { success = true, state = { status = "downloading" } }
pending_fix = { fixId = "fix-1", category = "online_fix" }
local r_dl = GetApplyFixStatus({ appid = 285900 })
check("downloading status keeps FakeAppIds intact",
  r_dl and r_dl.success == true and read_cfg():find("285900: 480", 1, true) ~= nil)

-- 2. If manifest install fails during finalization, FakeAppIds must NOT be cleared.
write_cfg(INITIAL_CFG)
apply_status = { success = true, state = { status = "done" } }
pending_fix = { fixId = "fix-1", category = "online_fix" }
install_manifest_ok = false
local r_fail = GetApplyFixStatus({ appid = 285900 })
check("manifest install failure returns failed and keeps FakeAppIds",
  r_fail and r_fail.state and r_fail.state.status == "failed"
    and read_cfg():find("285900: 480", 1, true) ~= nil)

-- 3. Clean finalization clears FakeAppIds[285900] while preserving FakeAppIds[570].
write_cfg(INITIAL_CFG)
apply_status = { success = true, state = { status = "done" } }
pending_fix = { fixId = "fix-1", category = "online_fix" }
install_manifest_ok = true
local r_done = GetApplyFixStatus({ appid = 285900 })
local after_done = read_cfg()
check("clean GetApplyFixStatus(done) succeeds",
  r_done and r_done.success == true and r_done.state and r_done.state.status == "done")
check("clean GetApplyFixStatus(done) removes FakeAppIds[285900]",
  after_done:find("285900: 480", 1, true) == nil)
check("clean GetApplyFixStatus(done) preserves unrelated FakeAppIds[570]",
  after_done:find("570: 480", 1, true) ~= nil)

-- 4. Clean finalization succeeds when appid has no FakeAppIds entry.
pending_fix = nil
local r_no_entry = GetApplyFixStatus({ appid = 999999 })
check("GetApplyFixStatus(done) succeeds when no FakeAppIds entry exists",
  r_no_entry and r_no_entry.success == true and r_no_entry.state.status == "done")

-- 5. CompleteLuaToolsFixApply also clears stale FakeAppIds[appid].
write_cfg(INITIAL_CFG)
complete_ok = true
local r_comp = CompleteLuaToolsFixApply({ appid = 285900, fixId = "fix-1" })
local after_comp = read_cfg()
check("CompleteLuaToolsFixApply succeeds and removes FakeAppIds[285900]",
  r_comp and r_comp.success == true
    and after_comp:find("285900: 480", 1, true) == nil
    and after_comp:find("570: 480", 1, true) ~= nil)

-- 6. Clean finalization succeeds even when config.yaml does not exist.
os.remove(CFG)
local r_nocfg = GetApplyFixStatus({ appid = 285900 })
local r_comp_nocfg = CompleteLuaToolsFixApply({ appid = 285900, fixId = "fix-1" })
check("GetApplyFixStatus(done) is non-fatal when config.yaml is absent",
  r_nocfg and r_nocfg.success == true and r_nocfg.state.status == "done")
check("CompleteLuaToolsFixApply is non-fatal when config.yaml is absent",
  r_comp_nocfg and r_comp_nocfg.success == true)

os.execute("rm -rf '" .. TMP .. "'")
if fails == 0 then
  print("\nALL OVERLAY FAKEAPPIDS TESTS OK")
else
  print("\n" .. fails .. " FAILED")
  os.exit(1)
end
