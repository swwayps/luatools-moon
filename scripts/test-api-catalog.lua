#!/usr/bin/env luajit
-- Regression test for the split between shipped API defaults and user state.

-- guard.lua is a pure validation module with no side effects, so it is
-- required for real rather than stubbed.
package.path = "plugin/backend/?.lua;" .. package.path
local DEFAULT_PATH = "/plugin/backend/api.defaults.json"
local LEGACY_PATH = "/plugin/backend/api.json"
local USER_PATH = "/plugin/backend/data/api.json"
local remote_manifest
local write_count = 0
local hubcap_api_key = "configured"
local lua_tools_logged_in = false
local ryuu_logged_in = false

local function copy(value)
    if type(value) ~= "table" then return value end
    local result = {}
    for key, item in pairs(value) do
        result[copy(key)] = copy(item)
    end
    return result
end

local files = {
    [DEFAULT_PATH] = {
        api_list = {
            {
                builtin_id = "hubcap",
                name = "Sadie (Hubcap)",
                url = "https://hubcapmanifest.com/api/v1/manifest/<appid>?api_key=<moapikey>",
                success_code = 200,
                unavailable_code = 404,
                enabled = true,
            },
            {
                builtin_id = "luie",
                name = "Luie",
                provider = "lua.tools",
                source_name = "Luie",
                managed = true,
                enabled = true,
            },
            {
                builtin_id = "ryuu-manifests",
                name = "Ryuu",
                provider = "ryuu.lol",
                source_name = "Ryuu",
                managed = true,
                enabled = true,
            },
        },
    },
    -- This is what install.sh migrates from an installation made before the
    -- persistent catalog existed.
    [USER_PATH] = {
        schema_version = 1,
        api_list = {
            {
                builtin_id = "morrenus",
                name = "Morrenus",
                url = "https://hubcapmanifest.com/api/v1/manifest/<appid>?api_key=<moapikey>",
                success_code = 200,
                unavailable_code = 404,
                enabled = false,
            },
            {
                name = "Minha Ryuu",
                url = "http://167.235.229.108/<appid>",
                success_code = 200,
                unavailable_code = 404,
                enabled = false,
            },
            {
                name = "TwentyTwo Cloud",
                url = "https://api.twentytwocloud.com/download?appid=<appid>",
                success_code = 200,
                unavailable_code = 404,
                enabled = true,
            },
            {
                name = "API da comunidade",
                url = "https://example.invalid/<appid>.zip",
                success_code = 201,
                unavailable_code = 410,
                enabled = true,
                api_key = "preserve-me",
            },
            {
                builtin_id = "skyapi",
                name = "Minha SkyAPI",
                url = "https://raw.githubusercontent.com/skyflarefox/Skyapi/refs/heads/main/<appid>.zip",
                success_code = 200,
                unavailable_code = 404,
                enabled = true,
            },
            {
                name = "Malformed persisted",
                url = "https://reader@evil.invalid/<appid>",
                enabled = true,
                custom = true,
            },
        },
    },
}
local shipped_defaults = copy(files[DEFAULT_PATH])

package.loaded.fs = {
    exists = function(path) return files[path] ~= nil end,
    parent_path = function(path) return path:match("^(.*)/[^/]+$") end,
    create_directories = function() return true end,
}
package.loaded.config = {
    API_DEFAULTS_FILE = "api.defaults.json",
    API_JSON_FILE = "api.json",
    API_MANIFEST_URL = "https://unused.invalid",
    API_MANIFEST_PROXY_URL = "https://unused.invalid",
    HTTP_PROXY_TIMEOUT_SECONDS = 1,
}
package.loaded.http_client = {
    get = function()
        if remote_manifest then
            return { status = 200, body = "REMOTE_MANIFEST" }
        end
    end,
}
package.loaded.plugin_logger = {
    log = function() end,
    warn = function() end,
}
package.loaded.paths = {
    backend_path = function(path) return "/plugin/backend/" .. path end,
}
package.loaded.plugin_utils = {
    read_text = function() return "" end,
    write_text = function() return true end,
    normalize_manifest_text = function(text) return text end,
    count_apis = function() return 0 end,
    decode_json = function(text)
        if text == "REMOTE_MANIFEST" then return copy(remote_manifest) end
        return {}
    end,
    encode_json = function() return "{}" end,
    read_json = function(path) return copy(files[path] or {}) end,
    write_json = function(path, value)
        write_count = write_count + 1
        files[path] = copy(value)
        return true
    end,
    write_json_atomic = function(path, value)
        write_count = write_count + 1
        files[path] = copy(value)
        return true
    end,
}
package.loaded["settings.manager"] = {
    get_hubcap_api_key = function() return hubcap_api_key end,
}
package.loaded.lua_tools_auth = {
    status = function()
        return { success = true, configured = lua_tools_logged_in }
    end,
}
package.loaded.ryuu_auth = {
    status = function()
        return { success = true, configured = ryuu_logged_in }
    end,
}

local api_manifest = dofile("plugin/backend/api_manifest.lua")
local failures = 0

local function check(condition, message)
    if condition then
        print("ok   " .. message)
    else
        print("FAIL " .. message)
        failures = failures + 1
    end
end

local function find_api(list, name)
    for _, api in ipairs(list or {}) do
        if api.name == name then return api end
    end
end

local function index_of(list, name)
    for index, api in ipairs(list or {}) do
        if api.name == name then return index end
    end
end

local all = api_manifest.get_all_apis().apis
check(#all == 5, "live defaults (Sadie, Luie, Ryuu) and custom APIs are visible (retired ryuu-ip/sushi/twentytwo removed)")
check(find_api(all, "TwentyTwo Cloud") == nil, "retired TwentyTwo default is removed")
check(find_api(all, "Sadie (Hubcap)") ~= nil, "legacy Morrenus source adopts the current upstream name")
check(find_api(all, "Morrenus") == nil, "obsolete source name is not kept as a user-visible rename")
check(find_api(all, "Sadie (Hubcap)").enabled == false,
    "legacy Hubcap preferences survive the source identity migration")
check(find_api(all, "Minha Ryuu") == nil, "retired Ryuu built-in is removed even if previously renamed")
check(find_api(all, "Sushi") == nil, "retired Sushi built-in is removed")
check(find_api(all, "API da comunidade") ~= nil, "custom API survives reconciliation")
check(find_api(all, "Minha SkyAPI") ~= nil,
    "non-default SkyAPI is preserved instead of treated as retired")
check(find_api(all, "Malformed persisted") == nil,
    "malformed persisted custom source is excluded during reconciliation")
local luie = find_api(all, "Luie")
check(luie and luie.managed == true and luie.needsLogin == true
    and luie.locked == true and luie.url == "",
    "Luie is always visible as a managed source without exposing an endpoint")
local ryuu = find_api(all, "Ryuu")
check(ryuu and ryuu.managed == true and ryuu.needsLogin == true
    and ryuu.locked == true and ryuu.url == "" and ryuu.authProvider == "ryuu.lol",
    "Ryuu is always visible as a managed source without exposing an endpoint")
check(index_of(all, "Luie") == index_of(all, "Sadie (Hubcap)") + 1,
    "catalog v1 migration places Luie directly below Sadie")
check(index_of(all, "Ryuu") == index_of(all, "Luie") + 1,
    "catalog v3 migration places Ryuu directly below Luie")
check(files[USER_PATH].schema_version == 3,
    "the one-time Luie/Ryuu ordering migrations advance the catalog schema to v3")

local active = api_manifest.load_api_manifest()
check(find_api(active, "Minha Ryuu") == nil, "retired API is excluded from downloads")
check(find_api(active, "API da comunidade") ~= nil, "enabled custom API is used for downloads")

for _, api in ipairs(files[USER_PATH].api_list) do
    if api.builtin_id == "hubcap" then api.enabled = true end
end
table.insert(files[USER_PATH].api_list, {
    name = "Custom key source",
    url = "https://custom.invalid/<appid>?key=<apikey>",
    enabled = true,
    custom = true,
})

hubcap_api_key = ""
local source_status = api_manifest.get_api_list().apis
local hubcap_status = find_api(source_status, "Sadie (Hubcap)")
local custom_key_status = find_api(source_status, "Custom key source")
local keyless_status = find_api(source_status, "API da comunidade")
check(hubcap_status and hubcap_status.needsKey == true and hubcap_status.locked == true,
    "Hubcap remains visible and locked when its key is missing")
check(custom_key_status and custom_key_status.needsKey == true and custom_key_status.locked == true,
    "custom placeholder source is locked without its own key")
check(hubcap_status and hubcap_status.api_key == nil,
    "source status never exposes the configured credential")
check(keyless_status and keyless_status.needsKey == false and keyless_status.locked == false,
    "sources without credentials retain their normal waiting state")
local luie_status = find_api(source_status, "Luie")
check(luie_status and luie_status.needsLogin == true and luie_status.locked == true,
    "Luie reports Needs login while signed out")

lua_tools_logged_in = true
source_status = api_manifest.get_api_list().apis
luie_status = find_api(source_status, "Luie")
local ryuu_status = find_api(source_status, "Ryuu")
check(luie_status and luie_status.locked == false,
    "Luie unlocks automatically with the shared lua.tools session")
check(ryuu_status and ryuu_status.needsLogin == true and ryuu_status.locked == true,
    "Ryuu stays locked when only lua.tools is signed in")
ryuu_logged_in = true
source_status = api_manifest.get_api_list().apis
ryuu_status = find_api(source_status, "Ryuu")
check(ryuu_status and ryuu_status.locked == false,
    "Ryuu unlocks automatically with its ryuu.lol session")
lua_tools_logged_in = false
ryuu_logged_in = false

hubcap_api_key = "configured"
for _, api in ipairs(files[USER_PATH].api_list) do
    if api.name == "Custom key source" then api.api_key = "configured" end
end
source_status = api_manifest.get_api_list().apis
hubcap_status = find_api(source_status, "Sadie (Hubcap)")
custom_key_status = find_api(source_status, "Custom key source")
check(hubcap_status and hubcap_status.needsKey == true and hubcap_status.locked == false,
    "Hubcap waits normally after its key is configured")
check(custom_key_status and custom_key_status.needsKey == true and custom_key_status.locked == false,
    "custom placeholder source unlocks with its own key")

local persisted_custom = find_api(files[USER_PATH].api_list, "API da comunidade")
check(persisted_custom and persisted_custom.custom == true, "legacy custom API is marked as user-owned")
check(persisted_custom and persisted_custom.api_key == "preserve-me", "custom API metadata is preserved")

api_manifest.add_custom_api({
    name = "Outra custom",
    url = "https://custom.invalid/<appid>",
    success_code = 202,
    unavailable_code = 418,
    api_key = "secret",
})
all = api_manifest.get_all_apis().apis
check(find_api(all, "Outra custom") ~= nil, "new custom API is stored in the persistent catalog")
check(api_manifest.add_custom_api({
    name = "luie", url = "https://example.invalid/<appid>",
}).success == false, "custom sources cannot replace the reserved Luie identity")
check(api_manifest.add_custom_api({
    name = "ryuu", url = "https://example.invalid/<appid>",
}).success == false, "custom sources cannot replace the reserved Ryuu identity")
check(api_manifest.rename_api("Luie", "Changed").success == false,
    "managed Luie cannot be renamed")
check(api_manifest.remove_api("Luie").success == false,
    "managed Luie cannot be removed")
check(api_manifest.rename_api("Ryuu", "Changed").success == false,
    "managed Ryuu cannot be renamed")
check(api_manifest.remove_api("Ryuu").success == false,
    "managed Ryuu cannot be removed")

local reorder_names = {}
for _, api in ipairs(files[USER_PATH].api_list) do
    if api.name ~= "Luie" and api.removed ~= true then
        reorder_names[#reorder_names + 1] = api.name
    end
end
reorder_names[#reorder_names + 1] = "Luie"
check(api_manifest.set_api_order(reorder_names).success == true,
    "all sources including managed Luie can be reordered")
local luie_after_order
for index, api in ipairs(files[USER_PATH].api_list) do
    if api.builtin_id == "luie" then luie_after_order = index end
end
check(luie_after_order == #files[USER_PATH].api_list,
    "managed Luie persists at the user-selected position")
api_manifest.get_all_apis()
local luie_after_reconcile
for index, api in ipairs(files[USER_PATH].api_list) do
    if api.builtin_id == "luie" then luie_after_reconcile = index end
end
check(luie_after_reconcile == luie_after_order,
    "default placement does not override a later user reorder")

local toggled_luie = api_manifest.toggle_api("Luie")
check(toggled_luie.success and toggled_luie.enabled == false,
    "managed Luie still allows its enable toggle")
lua_tools_logged_in = true
all = api_manifest.get_all_apis().apis
check(find_api(all, "Luie").enabled == false and find_api(all, "Luie").locked == false,
    "login unlocks Luie without overriding an explicit disabled preference")
lua_tools_logged_in = false
all = api_manifest.get_all_apis().apis
check(find_api(all, "Luie").enabled == false and find_api(all, "Luie").locked == true,
    "logout relocks Luie without changing its toggle preference")

api_manifest.remove_api("Sadie (Hubcap)")
all = api_manifest.get_all_apis().apis
check(find_api(all, "Sadie (Hubcap)") == nil, "removed built-in stays hidden after reconciliation")
local hubcap_state
for _, api in ipairs(files[USER_PATH].api_list) do
    if api.builtin_id == "hubcap" then hubcap_state = api end
end
check(hubcap_state and hubcap_state.removed == true, "built-in removal is saved as a tombstone")

-- FetchFreeApisNow must return cleanly without hitting the retired remote list
-- or resurrecting dead built-ins (ryuu, sushi, twentytwo-cloud), while keeping
-- user custom APIs intact.
remote_manifest = {
    api_list = {
        {
            name = "Ryuu",
            url = "http://167.235.229.108/<appid>",
            enabled = true,
        },
        {
            name = "Sushi",
            url = "https://raw.githubusercontent.com/sushi-dev55-alt/sushitools-games-repo-alt/refs/heads/main/<appid>.zip",
            enabled = true,
        },
        {
            name = "TwentyTwo Cloud",
            url = "https://api.twentytwocloud.com/download?appid=<appid>",
            enabled = true,
        },
    },
}
local fetched = api_manifest.fetch_free_apis_now()
all = api_manifest.get_all_apis().apis
check(fetched.success == true and type(fetched.count) == "number",
    "fetch_free_apis_now returns cleanly without remote manifest dependency")
check(find_api(all, "API da comunidade") ~= nil, "fetch preserves existing custom APIs")
check(find_api(all, "Minha SkyAPI") ~= nil, "fetch preserves the user's non-default SkyAPI")
check(find_api(all, "TwentyTwo Cloud") == nil, "fetch cannot reintroduce TwentyTwo Cloud")
local ryuu_after_fetch = find_api(all, "Ryuu")
check(ryuu_after_fetch and ryuu_after_fetch.managed == true and ryuu_after_fetch.url == "",
    "fetch keeps managed Ryuu and cannot reintroduce retired direct-IP Ryuu")
check(find_api(all, "Sushi") == nil, "fetch cannot reintroduce retired Sushi")

files[DEFAULT_PATH] = copy(shipped_defaults)
files[USER_PATH] = nil
files[LEGACY_PATH] = {
    api_list = {
        {
            name = "Custom antes do auto-update",
            url = "https://legacy-custom.invalid/<appid>",
            enabled = true,
        },
        {
            name = "TwentyTwo Cloud",
            url = "https://api.twentytwocloud.com/download?appid=<appid>",
            enabled = true,
        },
    },
}
remote_manifest = nil
local legacy_manifest = dofile("plugin/backend/api_manifest.lua")
all = legacy_manifest.get_all_apis().apis
check(find_api(all, "Custom antes do auto-update") ~= nil,
    "first boot migrates the legacy catalog left by the old auto-updater")
check(find_api(all, "TwentyTwo Cloud") == nil,
    "legacy auto-update migration removes retired defaults")
check(find_api(files[USER_PATH].api_list, "Custom antes do auto-update") ~= nil,
    "legacy catalog is persisted under backend/data")
check(find_api(files[LEGACY_PATH].api_list, "Custom antes do auto-update") ~= nil,
    "migration does not overwrite the recoverable legacy file")

files[USER_PATH] = { corrupt = "keep this for recovery" }
files[LEGACY_PATH] = nil
local writes_before_invalid_read = write_count
local invalid_manifest = dofile("plugin/backend/api_manifest.lua")
local invalid_result = invalid_manifest.get_all_apis()
check(invalid_result.success == false, "invalid persistent catalog is reported")
check(files[USER_PATH].corrupt == "keep this for recovery",
    "invalid persistent catalog is not replaced by defaults")
check(write_count == writes_before_invalid_read,
    "invalid persistent catalog is never rewritten implicitly")

files[DEFAULT_PATH] = { api_list = {} }
files[USER_PATH] = nil
files[LEGACY_PATH] = nil
remote_manifest = {
    api_list = {
        {
            name = "Ryuu",
            url = "http://167.235.229.108/<appid>",
            enabled = true,
        },
        {
            name = "TwentyTwo Cloud",
            url = "https://api.twentytwocloud.com/download?appid=<appid>",
            enabled = true,
        },
    },
}
local fallback_manifest = dofile("plugin/backend/api_manifest.lua")
local init_res = fallback_manifest.init_apis()
check(init_res.success == true,
    "init_apis succeeds cleanly even when defaults are empty without remote fetch")
check(find_api(files[USER_PATH].api_list, "TwentyTwo Cloud") == nil
    and find_api(files[USER_PATH].api_list, "Ryuu") == nil,
    "empty defaults never inject retired remote APIs")

-- Upgrade path: earlier releases persisted retired providers (Ryuu/Sushi) with
-- custom=true when they lacked builtin_id; reconciliation must prune them even
-- on an already-v2 catalog while keeping genuine user custom sources intact.
files[DEFAULT_PATH] = copy(shipped_defaults)
files[USER_PATH] = {
    schema_version = 2,
    api_list = {
        {
            builtin_id = "hubcap",
            name = "Sadie (Hubcap)",
            url = "https://hubcapmanifest.com/api/v1/manifest/<appid>?api_key=<moapikey>",
            success_code = 200,
            unavailable_code = 404,
            enabled = false,
        },
        {
            builtin_id = "luie",
            name = "Luie",
            provider = "lua.tools",
            source_name = "Luie",
            managed = true,
            enabled = true,
        },
        {
            name = "Ryuu",
            url = "http://167.235.229.108/<appid>",
            custom = true,
            success_code = 200,
            unavailable_code = 404,
            enabled = true,
        },
        {
            name = "Sushi",
            url = "https://raw.githubusercontent.com/sushi-dev55-alt/sushitools-games-repo-alt/refs/heads/main/<appid>.zip",
            custom = true,
            success_code = 200,
            unavailable_code = 404,
            enabled = true,
        },
        {
            name = "User Mirror",
            url = "https://mirror.example.invalid/<appid>.zip",
            custom = true,
            success_code = 200,
            unavailable_code = 404,
            enabled = true,
        },
    },
}
files[LEGACY_PATH] = nil
local retired_custom_manifest = dofile("plugin/backend/api_manifest.lua")
all = retired_custom_manifest.get_all_apis().apis
local ryuu_count = 0
for _, item in ipairs(all) do
    if item.name == "Ryuu" then ryuu_count = ryuu_count + 1 end
end
local ryuu_entry = find_api(all, "Ryuu")
check(ryuu_count == 1 and ryuu_entry and ryuu_entry.managed == true and ryuu_entry.url == "",
    "reconcile prunes retired direct-IP Ryuu even when saved with custom=true and keeps managed Ryuu")
check(find_api(all, "Sushi") == nil,
    "reconcile prunes retired Sushi even when previously saved with custom=true")
check(find_api(all, "User Mirror") ~= nil,
    "reconcile preserves real custom sources when pruning retired custom=true entries")

if failures > 0 then
    print("\n" .. failures .. " CHECK(S) FAILED")
    os.exit(1)
end
print("\nALL API CATALOG CHECKS PASSED")
