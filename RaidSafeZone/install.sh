#!/usr/bin/env bash
# RaidSafeZone — установщик для Linux / Steam Deck (Proton).
#
#   ./install.sh                      установка (путь к игре ищется автоматически)
#   ./install.sh --game "/путь/к/Scrap Mechanic"
#   ./install.sh --uninstall          удаление
#   ./install.sh --content-root /путь/к/CustomGame [--alias '$CONTENT_DATA']
#   ./install.sh --reset-config       перезаписать RaidSafeZoneConfig.lua
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MOD_SOURCE="$HERE/raidsafezone"
MOD_FOLDER="raidsafezone"
MARKER_BEGIN='-- [RaidSafeZone] BEGIN'
MARKER_END='-- [RaidSafeZone] END'

GAME=""
CONTENT_ROOT=""
ALIAS=""
UNINSTALL=0
RESET_CONFIG=0

while [ $# -gt 0 ]; do
	case "$1" in
		--game) GAME="$2"; shift 2 ;;
		--content-root) CONTENT_ROOT="$2"; shift 2 ;;
		--alias) ALIAS="$2"; shift 2 ;;
		--uninstall) UNINSTALL=1; shift ;;
		--reset-config) RESET_CONFIG=1; shift ;;
		-h|--help) sed -n '2,9p' "$0"; exit 0 ;;
		*) echo "Неизвестный параметр: $1" >&2; exit 2 ;;
	esac
done

is_game_root() { [ -n "$1" ] && [ -f "$1/Survival/Scripts/game/SurvivalGame.lua" ]; }

find_game() {
	if [ -n "$GAME" ]; then
		is_game_root "$GAME" || { echo "ОШИБКА: в '$GAME' нет Survival/Scripts/game/SurvivalGame.lua" >&2; exit 1; }
		echo "$GAME"; return
	fi
	local dir="$HERE"
	for _ in 1 2 3 4; do
		if is_game_root "$dir"; then echo "$dir"; return; fi
		dir="$(dirname "$dir")"
	done
	local roots=(
		"$HOME/.steam/steam"
		"$HOME/.local/share/Steam"
		"$HOME/.var/app/com.valvesoftware.Steam/.local/share/Steam"
		"$HOME/snap/steam/common/.local/share/Steam"
	)
	local libs=()
	for root in "${roots[@]}"; do
		[ -d "$root" ] || continue
		libs+=("$root")
		local vdf="$root/steamapps/libraryfolders.vdf"
		if [ -f "$vdf" ]; then
			while IFS= read -r lib; do libs+=("$lib"); done < <(sed -n 's/.*"path"[[:space:]]*"\([^"]*\)".*/\1/p' "$vdf")
		fi
	done
	for lib in "${libs[@]}"; do
		if is_game_root "$lib/steamapps/common/Scrap Mechanic"; then
			echo "$lib/steamapps/common/Scrap Mechanic"; return
		fi
	done
	echo "ОШИБКА: папка Scrap Mechanic не найдена. Укажите её: ./install.sh --game \"/путь/к/Scrap Mechanic\"" >&2
	exit 1
}

if [ -n "$CONTENT_ROOT" ]; then
	[ -f "$CONTENT_ROOT/Scripts/game/SurvivalGame.lua" ] || { echo "ОШИБКА: в '$CONTENT_ROOT' нет Scripts/game/SurvivalGame.lua" >&2; exit 1; }
	ROOT="$CONTENT_ROOT"
	ALIAS="${ALIAS:-\$CONTENT_DATA}"
else
	ROOT="$(find_game)/Survival"
	ALIAS="\$SURVIVAL_DATA"
fi

SCRIPTS="$ROOT/Scripts/game"
GAME_LUA="$SCRIPTS/SurvivalGame.lua"
WORLD_LUA="$SCRIPTS/worlds/Overworld.lua"
DEST="$SCRIPTS/$MOD_FOLDER"

remove_block() {
	# удаляет ранее добавленный блок и пустую строку перед ним
	local file="$1" tmp
	tmp="$(mktemp)"
	# BINMODE=3: gawk в Git Bash/MSYS иначе удаляет \r из CRLF-файлов (на Linux не влияет)
	awk -v BINMODE=3 -v b="$MARKER_BEGIN" -v e="$MARKER_END" '
		index($0, b) == 1 { skip = 1; if (pending) { pending = 0; blank = "" } ; next }
		skip && index($0, e) == 1 { skip = 0; next }
		skip { next }
		{
			if (pending) { print blank; pending = 0 }
			if ($0 == "" || $0 == "\r") { pending = 1; blank = $0; next }
			print
		}
		END { if (pending) print blank }
	' "$file" > "$tmp"
	cat "$tmp" > "$file"
	rm -f "$tmp"
}

add_block() {
	local file="$1"; shift
	remove_block "$file"
	local nl=$'\n'
	if grep -q $'\r' "$file"; then nl=$'\r\n'; fi
	# гарантируем перевод строки в конце файла
	if [ -n "$(tail -c 1 "$file")" ]; then printf '%s' "$nl" >> "$file"; fi
	printf '%s' "$nl" >> "$file"
	for line in "$@"; do printf '%s%s' "$line" "$nl" >> "$file"; done
}

backup_once() {
	if [ ! -f "$1.rsz-backup" ]; then cp -p "$1" "$1.rsz-backup"; echo "  резервная копия: $1.rsz-backup"; fi
}

if [ "$UNINSTALL" -eq 1 ]; then
	for f in "$GAME_LUA" "$WORLD_LUA"; do
		if [ -f "$f" ] && grep -qF -e "$MARKER_BEGIN" "$f"; then remove_block "$f"; echo "  отключено: $f"; fi
	done
	if [ -d "$DEST" ]; then rm -rf "$DEST"; echo "  удалено: $DEST"; fi
	echo "RaidSafeZone удалён. Резервные копии *.rsz-backup оставлены рядом с файлами игры."
	exit 0
fi

echo "Папка скриптов: $SCRIPTS"
[ -f "$WORLD_LUA" ] || { echo "ОШИБКА: не найден $WORLD_LUA" >&2; exit 1; }
[ -f "$MOD_SOURCE/RaidSafeZone.lua" ] || { echo "ОШИБКА: рядом с установщиком нет папки raidsafezone" >&2; exit 1; }
grep -Eq 'SurvivalGame[[:space:]]*=[[:space:]]*class' "$GAME_LUA" || { echo "ОШИБКА: SurvivalGame.lua не похож на скрипт Survival" >&2; exit 1; }
RAID_UTIL="$SCRIPTS/raid_util.lua"
if [ ! -f "$RAID_UTIL" ] || ! grep -Eq 'function[[:space:]]+FilterAndSelectPoints' "$RAID_UTIL"; then
	echo "ВНИМАНИЕ: в raid_util.lua не найдена FilterAndSelectPoints — эта версия игры выбирает точки сброса иначе;"
	echo "          мод установится, но будет работать только проверка перед появлением ботов."
fi

mkdir -p "$DEST"
cp "$MOD_SOURCE/RaidSafeZone.lua" "$DEST/"
if [ "$RESET_CONFIG" -eq 1 ] || [ ! -f "$DEST/RaidSafeZoneConfig.lua" ]; then
	cp "$MOD_SOURCE/RaidSafeZoneConfig.lua" "$DEST/"
else
	echo "  ваш RaidSafeZoneConfig.lua сохранён (для сброса: --reset-config)"
fi
echo "  файлы мода: $DEST"

BASE="$ALIAS/Scripts/game/$MOD_FOLDER"
backup_once "$WORLD_LUA"
add_block "$WORLD_LUA" \
	"$MARKER_BEGIN (added by RaidSafeZone installer, remove with uninstall)" \
	"dofile( \"$BASE/RaidSafeZoneConfig.lua\" )" \
	"dofile( \"$BASE/RaidSafeZone.lua\" )" \
	"RaidSafeZone.patchOverworld( Overworld )" \
	"$MARKER_END"
echo "  подключено: $WORLD_LUA"
backup_once "$GAME_LUA"
add_block "$GAME_LUA" \
	"$MARKER_BEGIN (added by RaidSafeZone installer, remove with uninstall)" \
	"dofile( \"$BASE/RaidSafeZoneConfig.lua\" )" \
	"dofile( \"$BASE/RaidSafeZone.lua\" )" \
	"RaidSafeZone.patchGame( SurvivalGame )" \
	"$MARKER_END"
echo "  подключено: $GAME_LUA"
echo
echo "Готово! В игре: /raidzone — настройки, /raidzone radius 30 — радиус, /raidzone show — показать зону."
echo "После обновления игры или проверки целостности файлов в Steam запустите установщик ещё раз."
