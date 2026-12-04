#!/usr/bin/env bash
# Запускает все офлайн-тесты RaidSafeZone.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
LUA="$(command -v luajit || command -v lua5.1 || true)"
[ -n "$LUA" ] || { echo "Нужен luajit или lua5.1" >&2; exit 1; }
echo "== Lua: $LUA"
"$LUA" tests/test_raidsafezone.lua | grep -v "patched$"
echo "== install.sh"
bash tests/test_install.sh
