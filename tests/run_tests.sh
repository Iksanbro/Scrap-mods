#!/usr/bin/env bash
# Запускает все офлайн-тесты RaidSafeZone.
# Нужен luajit или lua5.1; без них — Python и установленная Scrap Mechanic
# (tests/lua_host.py берёт LuaJIT из Release/lua51.dll игры).
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
source tests/lua_cmd.sh
echo "== Lua: ${LUA_CMD[*]}"
"${LUA_CMD[@]}" tests/test_raidsafezone.lua | grep -v "patched$\|hooks installed"
echo "== настоящий raid_util.lua из игры (пропускается, если игры нет)"
"${LUA_CMD[@]}" tests/test_vanilla_integration.lua
echo "== install.sh"
bash tests/test_install.sh
if command -v powershell.exe > /dev/null 2>&1; then
	echo "== install.ps1 (Windows)"
	powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests/test_install.ps1
fi
