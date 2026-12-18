<div align="center">
  <img src="res/moon.png" width="76" alt="luatools-moon">
  <h1>luatools-moon</h1>
  <p>
    <a href="https://github.com/swwayps/luatools-moon/releases/latest"><img src="https://img.shields.io/github/v/release/swwayps/luatools-moon?style=flat-square&amp;label=version&amp;color=2563eb" alt="version"></a>
    <a href="https://github.com/swwayps/luatools-moon/releases/latest"><img src="https://img.shields.io/badge/platform-Linux%20(x86__64)-2ECF5F?style=flat-square&amp;logo=linux&amp;logoColor=white" alt="platform"></a>
    <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-64748b?style=flat-square" alt="license"></a>
  </p>
</div>

Linux port of `ltsteamplugin`, built for [slsteam-moon](https://github.com/swwayps/slsteam-moon) and [Lumen](https://github.com/swwayps/lumen). It integrates directly into Steam on Linux to fetch and manage manifest packs natively.

## Install

Set up slsteam-moon, Lumen, and the LuaTools plugin automatically with a single command:

```bash
curl -fsSL https://raw.githubusercontent.com/swwayps/luatools-moon/main/install.sh | bash
```

> **Requirements:** Linux x86_64 and **native Steam** installed from your package manager (open Steam at least once before installing). Flatpak and Snap Steam are not supported.

## Uninstall

Want to remove everything? Run:

```bash
curl -fsSL https://raw.githubusercontent.com/swwayps/luatools-moon/main/uninstall.sh | bash
```

## Credits

Upstream:

- [piqseu](https://github.com/piqseu/ltsteamplugin) — the `ltsteamplugin` release line this fork tracks. Originally by [madoiscool](https://github.com/madoiscool/ltsteamplugin).

Reference material:

- [StarWarsK & geovanygrdt](https://github.com/Star123451/LuaToolsLinux) — prior Linux port.
- [Millennium](https://github.com/SteamClientHomebrew/Millennium) — Steam client theming and plugin format reference.
- [CloudRedirect](https://github.com/Selectively11/CloudRedirect) by Selectively11 — optional cloud save redirection.

## Support

Open an issue: https://github.com/swwayps/luatools-moon/issues
