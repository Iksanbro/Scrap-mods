# Выбирает интерпретатор Lua 5.1 для тестов: массив LUA_CMD.
# Подключается через source из run_tests.sh и test_install.sh.
_rsz_tests_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if command -v luajit > /dev/null 2>&1; then
	LUA_CMD=( luajit )
elif command -v lua5.1 > /dev/null 2>&1; then
	LUA_CMD=( lua5.1 )
elif command -v python > /dev/null 2>&1; then
	LUA_CMD=( python "$_rsz_tests_dir/lua_host.py" )
elif command -v python3 > /dev/null 2>&1; then
	LUA_CMD=( python3 "$_rsz_tests_dir/lua_host.py" )
else
	echo "Нужен luajit, lua5.1 или Python с установленной Scrap Mechanic" >&2
	exit 1
fi
