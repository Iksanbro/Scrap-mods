#!/usr/bin/env bash
# Проверка install.sh на поддельной папке игры:
#  установка (LF и CRLF), повторная установка, загрузка пропатченных файлов в Lua, удаление.
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$REPO/tests/lua_cmd.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
FAIL=0
ok()   { echo "  ok: $1"; }
fail() { echo "  FAIL: $1"; FAIL=1; }

make_game() {
	# похоже на игру 1.0.7a: точки сброса в raid_util.lua, sv_e_spawnRaiders в BaseWorld
	local root="$1" eol="$2"
	mkdir -p "$root/Survival/Scripts/game/worlds"
	printf "function FilterAndSelectPoints( spawnPoints, world, attackPosition ) return spawnPoints end${eol}function GenerateRaiderSpawnPositions( world, basePos, count ) return {} end${eol}function GetRaidCellRange() return 1 end${eol}" > "$root/Survival/Scripts/game/raid_util.lua"
	printf "dofile( \"\$SURVIVAL_DATA/Scripts/game/raid_util.lua\" )${eol}BaseWorld = class( nil )${eol}function BaseWorld.sv_e_spawnRaiders( self, params )${eol}	self.vanilla = true${eol}end${eol}function BaseWorld.client_onUpdate( self, dt ) end${eol}Overworld = class( BaseWorld )${eol}function Overworld.server_onFixedUpdate( self ) end${eol}function Overworld.client_onUpdate( self, dt ) end${eol}${eol}${eol}${eol}" > "$root/Survival/Scripts/game/worlds/Overworld.lua" # как в игре: пустые строки в конце
	printf "SurvivalGame = class( nil )${eol}function SurvivalGame.bindChatCommands( self ) end${eol}function SurvivalGame.cl_onChatCommand( self, params ) end${eol}function SurvivalGame.client_showMessage( self, msg ) end${eol}" > "$root/Survival/Scripts/game/SurvivalGame.lua"
}

load_in_lua() {
	# грузит пропатченные файлы, подменяя $SURVIVAL_DATA на путь к поддельной игре
	local survival="$1"
	(cd "$REPO" && "${LUA_CMD[@]}" - "$survival" <<'LUA'
package.path = "./tests/?.lua;" .. package.path
local mock = require( "mock_sm" )
mock.install()
local survival = arg[1]
dofile = function( path ) return mock.dofileGame( ( path:gsub( "^%$SURVIVAL_DATA", survival ) ) ) end -- окружение игры, без rawget
dofile( "$SURVIVAL_DATA/Scripts/game/SurvivalGame.lua" )
dofile( "$SURVIVAL_DATA/Scripts/game/worlds/Overworld.lua" )
assert( RaidSafeZone, "module not loaded" )
assert( rawget( Overworld, "rsz_patched" ), "Overworld not patched" )
assert( rawget( SurvivalGame, "rsz_patched" ), "SurvivalGame not patched" )
assert( Overworld.rsz_originalSpawn ~= nil, "vanilla spawn kept" )
assert( RaidSafeZone.isOurs( FilterAndSelectPoints ), "raid_util hooked" )
assert( RaidSafeZone.isOurs( GenerateRaiderSpawnPositions ), "raider spread hooked" )
assert( RaidSafeZone.getConfig().safeRadius == 30, "config loaded" )
print( "lua-load-ok" )
LUA
	)
}

for eol in '\n' '\r\n'; do
	name="LF"; [ "$eol" = '\r\n' ] && name="CRLF"
	echo "* установка в игру с переводами строк $name"
	GAME="$WORK/game-$name/Scrap Mechanic"
	make_game "$GAME" "$eol"
	cp "$GAME/Survival/Scripts/game/worlds/Overworld.lua" "$WORK/Overworld.orig"
	cp "$GAME/Survival/Scripts/game/SurvivalGame.lua" "$WORK/SurvivalGame.orig"

	bash "$REPO/RaidSafeZone/install.sh" --game "$GAME" > "$WORK/log" 2>&1 || { cat "$WORK/log"; fail "install.sh завершился с ошибкой"; continue; }
	bash "$REPO/RaidSafeZone/install.sh" --game "$GAME" > "$WORK/log" 2>&1 || fail "повторная установка"

	W="$GAME/Survival/Scripts/game/worlds/Overworld.lua"
	G="$GAME/Survival/Scripts/game/SurvivalGame.lua"
	[ "$(grep -c 'RaidSafeZone\] BEGIN' "$W")" = 1 ] && ok "один блок в Overworld.lua" || fail "блок в Overworld.lua дублируется"
	[ "$(grep -c 'RaidSafeZone\] BEGIN' "$G")" = 1 ] && ok "один блок в SurvivalGame.lua" || fail "блок в SurvivalGame.lua дублируется"
	grep -q 'dofile( "$SURVIVAL_DATA/Scripts/game/raidsafezone/RaidSafeZone.lua" )' "$W" && ok "путь \$SURVIVAL_DATA" || fail "неверный путь в dofile"
	[ -f "$GAME/Survival/Scripts/game/raidsafezone/RaidSafeZone.lua" ] && ok "файлы мода скопированы" || fail "файлы мода не скопированы"
	[ -f "$W.rsz-backup" ] && cmp -s "$W.rsz-backup" "$WORK/Overworld.orig" && ok "резервная копия = оригинал" || fail "резервная копия"
	if [ "$name" = "CRLF" ]; then
		[ "$(grep -c $'\r$' "$W")" = "$(wc -l < "$W")" ] && ok "CRLF сохранён во всех строках" || fail "смешанные переводы строк"
	fi

	out="$(load_in_lua "$GAME/Survival" 2>&1 | tail -1)"
	[ "$out" = "lua-load-ok" ] && ok "пропатченные файлы загружаются в Lua" || { echo "$out"; fail "ошибка загрузки в Lua"; }

	# пользовательский конфиг не перезаписывается
	echo "-- user edit" >> "$GAME/Survival/Scripts/game/raidsafezone/RaidSafeZoneConfig.lua"
	bash "$REPO/RaidSafeZone/install.sh" --game "$GAME" > /dev/null 2>&1
	grep -q -- "-- user edit" "$GAME/Survival/Scripts/game/raidsafezone/RaidSafeZoneConfig.lua" && ok "конфиг пользователя сохранён" || fail "конфиг перезаписан"

	bash "$REPO/RaidSafeZone/install.sh" --game "$GAME" --uninstall > /dev/null 2>&1 || fail "uninstall"
	cmp -s "$W" "$WORK/Overworld.orig" && ok "после удаления Overworld.lua идентичен оригиналу" || { diff <(cat -A "$WORK/Overworld.orig") <(cat -A "$W") || true; fail "Overworld.lua отличается после удаления"; }
	cmp -s "$G" "$WORK/SurvivalGame.orig" && ok "после удаления SurvivalGame.lua идентичен оригиналу" || fail "SurvivalGame.lua отличается после удаления"
	[ ! -d "$GAME/Survival/Scripts/game/raidsafezone" ] && ok "папка мода удалена" || fail "папка мода осталась"
done

echo "* установка в Custom Game (\$CONTENT_DATA)"
CG="$WORK/customgame"
mkdir -p "$CG/Scripts/game/worlds"
cp "$WORK/game-LF/Scrap Mechanic/Survival/Scripts/game/worlds/Overworld.lua" "$CG/Scripts/game/worlds/"
cp "$WORK/game-LF/Scrap Mechanic/Survival/Scripts/game/SurvivalGame.lua" "$CG/Scripts/game/"
cp "$WORK/game-LF/Scrap Mechanic/Survival/Scripts/game/raid_util.lua" "$CG/Scripts/game/"
bash "$REPO/RaidSafeZone/install.sh" --content-root "$CG" > /dev/null 2>&1 || fail "install custom game"
grep -q 'dofile( "$CONTENT_DATA/Scripts/game/raidsafezone/RaidSafeZone.lua" )' "$CG/Scripts/game/worlds/Overworld.lua" && ok "путь \$CONTENT_DATA" || fail "путь для custom game"

echo
if [ "$FAIL" = 0 ]; then echo "install.sh: все проверки пройдены"; else echo "install.sh: есть ошибки"; exit 1; fi
