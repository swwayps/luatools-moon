#!/usr/bin/env luajit
-- Regression tests for Lumen audit fixes & upstream source migration:
--   1. RenameApi / GetTranslations Lumen alphabetical positional arg order
--   2. locales/manager.lua in-memory merge without disk writes
--   3. Hubcap priority in smart download (skips check_apis when available + quota ok;
--      falls back to dynamic check_apis sources when unavailable or quota exhausted)
--   4. Dynamic check_apis source surfacing + allow_http on custom http:// sources
--   5. fixes.check_for_fixes fails fast without dead mirror network probes

package.path = "plugin/backend/?.lua;" .. package.path

local failures = 0
local function check(name, cond)
  if cond then
    print("ok   " .. name)
  else
    print("FAIL " .. name)
    failures = failures + 1
  end
end

-- ── 1. RenameApi & GetTranslations (Lumen alphabetical RPC args) ─────────────
do
  local renamed_old, renamed_new
  local requested_locale

  local saved = {}
  local function stub(name, mod)
    saved[name] = package.loaded[name]
    package.loaded[name] = mod
  end
  local function restore()
    for name, prev in pairs(saved) do package.loaded[name] = prev end
  end

  stub("json", { encode = function(v) return v end, decode = function(v) return v end })
  stub("plugin_logger", { log = function() end, warn = function() end, error = function() end })
  stub("fs", { join = function(...) return table.concat({ ... }, "/") end, exists = function() return false end })
  stub("utils", { getenv = function() return nil end, read_file = function() return nil end, write_file = function() return true end })
  stub("millennium", {})
  stub("http_client", {})
  stub("paths", { backend_path = function(p) return "/p/" .. tostring(p) end, get_plugin_dir = function() return "/p" end })
  stub("plugin_utils", {})
  stub("steam_utils", {})
  stub("api_manifest", {
    rename_api = function(o, n)
      renamed_old, renamed_new = o, n
      return { success = true }
    end,
  })
  stub("locales.manager", {
    DEFAULT_LOCALE = "en",
    get_locale_manager = function()
      return {
        get_locale_strings = function(_, lang)
          requested_locale = lang
          return { hello = "ola" }
        end,
      }
    end,
  })
  stub("settings.manager", {
    get_available_locales = function() return { { code = "en" }, { code = "pt-BR" } } end,
  })
  for _, name in ipairs({
    "downloads", "fixes", "lua_tools_auth", "lua_tools_fixes",
    "lua_tools_fix_index", "lua_tools_fix_state", "lua_tools_recommended_add",
    "lua_tools_auto_fix", "auto_update", "launchopts", "fix_overlays", "launcherfix",
  }) do
    stub(name, {})
  end

  dofile("plugin/backend/main.lua")

  -- Lumen alphabetical: { old_name, new_name, contentScriptQuery } -> ("", new, old)
  local r1 = RenameApi("", "NewAPI", "OldAPI")
  check("A1 RenameApi accepts Lumen alphabetical (contentScriptQuery, new_name, old_name)",
    r1.success == true and renamed_old == "OldAPI" and renamed_new == "NewAPI")

  -- Table form
  renamed_old, renamed_new = nil, nil
  local r2 = RenameApi({ old_name = "TableOld", new_name = "TableNew" })
  check("A2 RenameApi accepts table payload",
    r2.success == true and renamed_old == "TableOld" and renamed_new == "TableNew")

  -- Legacy 2-arg positional form
  renamed_old, renamed_new = nil, nil
  local r3 = RenameApi("LegacyOld", "LegacyNew")
  check("A3 RenameApi accepts legacy 2-arg positional (old_name, new_name)",
    r3.success == true and renamed_old == "LegacyOld" and renamed_new == "LegacyNew")

  -- Lumen alphabetical: { language, contentScriptQuery } -> ("", "pt-BR")
  requested_locale = nil
  local t1 = GetTranslations("", "pt-BR")
  check("A4 GetTranslations accepts Lumen alphabetical (contentScriptQuery, language)",
    t1.success == true and t1.language == "pt-BR" and requested_locale == "pt-BR")

  -- Table form
  requested_locale = nil
  local t2 = GetTranslations({ language = "es" })
  check("A5 GetTranslations accepts table payload",
    t2.success == true and t2.language == "es" and requested_locale == "es")

  -- Single positional string
  requested_locale = nil
  local t3 = GetTranslations("fr")
  check("A6 GetTranslations accepts single positional language string",
    t3.success == true and t3.language == "fr" and requested_locale == "fr")

  -- ResolveOnlineFix fails fast
  local rof = ResolveOnlineFix(238320, "", "Outlast")
  check("A7 ResolveOnlineFix fails fast with found=false and retired=true",
    rof.success == true and rof.found == false and rof.retired == true)

  restore()
end

-- ── 2. locales/manager.lua in-memory merge without disk writes ───────────────
do
  local write_calls = 0
  local locale_files = {
    ["/p/locales/en.json"] = { _meta = { name = "English" }, strings = { a = "Alpha", b = "Beta" } },
    ["/p/locales/pt-BR.json"] = { _meta = { name = "Portuguese" }, strings = { a = "Alfa" } },
  }

  local saved = {}
  local function stub(name, mod)
    saved[name] = package.loaded[name]
    package.loaded[name] = mod
  end
  local function restore()
    for name, prev in pairs(saved) do package.loaded[name] = prev end
  end

  stub("fs", {
    exists = function(p) return p == "/p/locales" or locale_files[p] ~= nil end,
    create_directories = function() return true end,
    join = function(a, b) return a .. "/" .. b end,
    list = function() return { { name = "en.json" }, { name = "pt-BR.json" } } end,
  })
  stub("paths", { backend_path = function(p) return "/p/" .. tostring(p) end })
  stub("plugin_logger", { log = function() end, warn = function() end })
  stub("plugin_utils", {
    read_json = function(p) return locale_files[p] end,
    write_json = function() write_calls = write_calls + 1; return true end,
  })

  local lm_mod = dofile("plugin/backend/locales/manager.lua")
  local mgr = lm_mod.get_locale_manager()
  local pt = mgr:get_locale_strings("pt-BR")
  check("A8 locales/manager merges missing keys from en.json in memory",
    pt.a == "Alfa" and pt.b == "Beta")
  check("A9 locales/manager never writes locale JSON files to disk on refresh",
    write_calls == 0)

  restore()
end

-- ── 3 & 4. Hubcap priority + dynamic check_apis + custom http:// allow_http ──
do
  local hubcap_key = "smm_" .. string.rep("b", 96)
  local hubcap_status_code = 200
  local hubcap_stats_body = '{"daily_usage":1,"daily_limit":50}'
  local check_apis_calls = 0
  local available_proxy_sources = { "Luie", "RevivedSource" }
  local head_opts_seen, get_opts_seen
  local written_candidates = nil

  local saved = {}
  local function stub(name, mod)
    saved[name] = package.loaded[name]
    package.loaded[name] = mod
  end
  local function restore()
    for name, prev in pairs(saved) do package.loaded[name] = prev end
  end

  local TMP = "/tmp/lt-audit-test"
  os.execute("rm -rf " .. TMP .. " && mkdir -p " .. TMP)

  stub("utils", {
    getenv = function() return TMP end,
    read_file = function() return nil end,
    write_file = function(path, content)
      if path:find("_candidates.bin", 1, true) then written_candidates = content end
      local f = io.open(path, "wb")
      if f then f:write(content or ""); f:close() end
      return true
    end,
    exec = function() return "", true end,
  })
  stub("fs", {
    join = function(...) return table.concat({ ... }, "/") end,
    exists = function() return false end,
    remove = function() return true end,
    remove_all = function() return true end,
    create_directories = function() return true end,
  })
  stub("http_client", {
    get = function(url, opts)
      if url:find("hubcapmanifest.com/api/v1/status/", 1, true) then
        return { status = hubcap_status_code, body = "{}" }
      elseif url:find("hubcapmanifest.com/api/v1/user/stats", 1, true) then
        return { status = 200, body = hubcap_stats_body }
      end
      get_opts_seen = opts
      return { status = 200, body = "" }
    end,
    head = function(url, opts)
      head_opts_seen = opts
      return { status = 405, body = "" }
    end,
  })
  stub("config", { USER_AGENT = "discord(dot)gg/luatools" })
  stub("plugin_logger", { log = function() end, warn = function() end })
  stub("paths", { get_plugin_dir = function() return "/p" end, backend_path = function(p) return TMP .. "/" .. p end })
  stub("steam_utils", { detect_steam_install_path = function() return TMP end })
  stub("plugin_utils", { ensure_temp_download_dir = function() return TMP end })
  stub("api_manifest", {
    load_api_manifest = function()
      return {
        {
          builtin_id = "hubcap",
          name = "Sadie (Hubcap)",
          url = "https://hubcapmanifest.com/api/v1/manifest/<appid>?api_key=<moapikey>",
          success_code = 200,
          enabled = true,
        },
        {
          builtin_id = "luie",
          name = "Luie",
          provider = "lua.tools",
          managed = true,
          enabled = true,
        },
        {
          name = "Custom Plaintext",
          url = "http://custom.local/<appid>.zip",
          success_code = 200,
          enabled = true,
          custom = true,
        },
      }
    end,
    get_api_credential_state = function(api, hk)
      if api.builtin_id == "hubcap" then
        return { needsKey = true, needsLogin = false, locked = hk == "" }
      elseif api.builtin_id == "luie" then
        return { needsKey = false, needsLogin = true, locked = false }
      end
      return { needsKey = false, needsLogin = false, locked = false }
    end,
  })
  stub("settings.manager", {
    get_hubcap_api_key = function() return hubcap_key end,
  })
  stub("smart_merge", { parse_appinfo_depots = function() return {} end })
  stub("source_limits", dofile("plugin/backend/source_limits.lua"))
  stub("lua_tools_manifest", {
    is_valid_source_name = function(n) return type(n) == "string" and n:match("^[A-Za-z0-9._-]+$") ~= nil end,
    check_all = function()
      check_apis_calls = check_apis_calls + 1
      return {
        available = #available_proxy_sources > 0,
        locked = false,
        needsLogin = true,
        status = "available",
        sources = { Luie = "available", RevivedSource = "available" },
        availableSources = available_proxy_sources,
      }
    end,
    download_candidate = function(appid, src)
      src = src or "Luie"
      return {
        url = "https://lua.tools/api/manifest/download?appid=" .. tostring(appid) .. "&source=" .. src,
        bearer = "tok-123",
        source = src,
        successCode = 200,
      }
    end,
  })
  stub("json", {
    decode = function(s)
      local u = tonumber(s:match('"daily_usage"%s*:%s*(%d+)'))
      local l = tonumber(s:match('"daily_limit"%s*:%s*(%d+)'))
      return { daily_usage = u, daily_limit = l }
    end,
    encode = function() return "{}" end,
  })

  local downloads = dofile("plugin/backend/downloads.lua")

  -- Hubcap available + quota ok -> direct download from Hubcap WITHOUT hitting check_apis
  written_candidates = nil
  check_apis_calls = 0
  local res1 = downloads.start_add_via_luatools_smart(570)
  check("A10 smart download prioritizes Hubcap directly when key+status+quota are valid",
    res1.success == true and check_apis_calls == 0
      and written_candidates ~= nil
      and written_candidates:find("hubcapmanifest.com/api/v1/manifest/570?api_key=" .. hubcap_key, 1, true) ~= nil
      and written_candidates:find("lua.tools/api/manifest/download", 1, true) == nil)

  -- Hubcap quota exhausted -> falls back to dynamic check_apis sources (Luie + RevivedSource)
  hubcap_stats_body = '{"daily_usage":50,"daily_limit":50}'
  written_candidates = nil
  check_apis_calls = 0
  local res2 = downloads.start_add_via_luatools_smart(570)
  check("A11 exhausted Hubcap quota falls back cleanly to dynamic check_apis sources",
    res2.success == true and check_apis_calls == 1
      and written_candidates ~= nil
      and written_candidates:find("source=Luie", 1, true) ~= nil
      and written_candidates:find("source=RevivedSource", 1, true) ~= nil
      and written_candidates:find("hubcapmanifest.com", 1, true) == nil)

  -- check_apis_for_app surfaces all dynamic available sources & passes allow_http for http:// custom source
  head_opts_seen, get_opts_seen = nil, nil
  local chk = downloads.check_apis_for_app(570)
  local saw_luie, saw_revived = false, false
  for _, item in ipairs(chk.results or {}) do
    if item.name == "Luie" and item.managed and item.available then saw_luie = true end
    if item.name == "RevivedSource" and item.managed and item.available then saw_revived = true end
  end
  check("A12 check_apis_for_app surfaces Luie and arbitrary available check_apis sources",
    chk.success == true and saw_luie and saw_revived)
  check("A13 custom http:// source passes allow_http=true on HEAD and GET fallback",
    head_opts_seen and head_opts_seen.allow_http == true
      and get_opts_seen and get_opts_seen.allow_http == true)

  -- start_add_via_luatools_source supports arbitrary valid source name
  written_candidates = nil
  local res3 = downloads.start_add_via_luatools_source(570, "RevivedSource")
  check("A14 start_add_via_luatools_source downloads arbitrary valid check_apis source",
    res3.success == true and written_candidates ~= nil
      and written_candidates:find("source=RevivedSource", 1, true) ~= nil)

  os.execute("rm -rf " .. TMP)
  restore()
end

-- ── 5. fixes.check_for_fixes fails fast without network probes ───────────────
do
  local net_calls = 0
  local saved = {}
  local function stub(name, mod)
    saved[name] = package.loaded[name]
    package.loaded[name] = mod
  end
  local function restore()
    for name, prev in pairs(saved) do package.loaded[name] = prev end
  end

  stub("utils", { getenv = function() return nil end })
  stub("fs", { join = function(...) return table.concat({ ... }, "/") end })
  stub("http_client", { get = function() net_calls = net_calls + 1; return nil end })
  stub("plugin_logger", { log = function() end, warn = function() end })
  stub("plugin_utils", {})
  stub("paths", { backend_path = function(p) return "/p/" .. tostring(p) end, get_plugin_dir = function() return "/p" end })
  stub("json", {})

  local fixes = dofile("plugin/backend/fixes.lua")
  local f = fixes.check_for_fixes(238320)
  check("A15 fixes.check_for_fixes makes zero network calls to dead mirrors",
    net_calls == 0 and f.success == true
      and f.genericFix.available == false and f.onlineFix.available == false)

  restore()
end

if failures > 0 then
  print("\n" .. failures .. " AUDIT CHECK(S) FAILED")
  os.exit(1)
end
print("\nALL AUDIT FIX CHECKS PASSED")
