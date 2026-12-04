"""Запуск Lua-скрипта на LuaJIT из самой игры (Scrap Mechanic/Release/lua51.dll).

Нужен, если в системе нет luajit/lua5.1 (обычно на Windows). Использование:

    python tests/lua_host.py <script.lua | -> [аргументы...]

"-" — читать скрипт из stdin. Аргументы попадают в глобальную таблицу arg,
как у обычного интерпретатора. Путь к DLL: переменная RSZ_LUA_DLL или папка
игры в SM_GAME_PATH; иначе ищется в типичных библиотеках Steam.
"""
import ctypes
import os
import sys

LUA_GLOBALSINDEX = -10002


def candidate_dlls():
    env_dll = os.environ.get("RSZ_LUA_DLL")
    if env_dll:
        yield env_dll
    game = os.environ.get("SM_GAME_PATH")
    if game:
        yield os.path.join(game, "Release", "lua51.dll")
    for drive in "CDEFGB":
        for lib in ("Program Files (x86)\\Steam", "Program Files\\Steam", "SteamLibrary", "Steam", "Games\\Steam"):
            yield f"{drive}:\\{lib}\\steamapps\\common\\Scrap Mechanic\\Release\\lua51.dll"


def load_lua():
    for path in candidate_dlls():
        if os.path.isfile(path):
            os.add_dll_directory(os.path.dirname(path))
            return ctypes.CDLL(path), path
    sys.stderr.write("lua51.dll не найдена: задайте RSZ_LUA_DLL или SM_GAME_PATH\n")
    sys.exit(2)


def main():
    if len(sys.argv) < 2:
        sys.stderr.write(__doc__)
        return 2
    script = sys.argv[1]
    if script == "-":
        code = sys.stdin.buffer.read()
        chunkname = b"=stdin"
    else:
        with open(script, "rb") as f:
            code = f.read()
        chunkname = b"@" + script.encode("utf-8")

    lua, _ = load_lua()
    lua.luaL_newstate.restype = ctypes.c_void_p
    lua.luaL_openlibs.argtypes = [ctypes.c_void_p]
    lua.luaL_loadbuffer.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_size_t, ctypes.c_char_p]
    lua.lua_pcall.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_int, ctypes.c_int]
    lua.lua_tolstring.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_void_p]
    lua.lua_tolstring.restype = ctypes.c_char_p
    lua.lua_createtable.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_int]
    lua.lua_pushstring.argtypes = [ctypes.c_void_p, ctypes.c_char_p]
    lua.lua_rawseti.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_int]
    lua.lua_setfield.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_char_p]

    L = lua.luaL_newstate()
    lua.luaL_openlibs(L)

    # arg = { [0] = script, ... }
    lua.lua_createtable(L, len(sys.argv), 0)
    for i, value in enumerate(sys.argv[1:]):
        lua.lua_pushstring(L, value.encode("utf-8"))
        lua.lua_rawseti(L, -2, i)
    lua.lua_setfield(L, LUA_GLOBALSINDEX, b"arg")

    status = lua.luaL_loadbuffer(L, code, len(code), chunkname)
    if status == 0:
        status = lua.lua_pcall(L, 0, 0, 0)
    if status != 0:
        message = lua.lua_tolstring(L, -1, None)
        sys.stdout.flush()
        sys.stderr.write((message or b"lua error").decode("utf-8", "replace") + "\n")
    flush = b"io.stdout:flush()"
    lua.luaL_loadbuffer(L, flush, len(flush), b"=flush")
    lua.lua_pcall(L, 0, 0, 0)
    return 0 if status == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
