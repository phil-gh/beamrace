#!/bin/bash
# Runs the offline check (test.lua) in a temp dir, and a syntax check of the server plugin under Lua 5.4 (BeamMP: 5.3).
set -e
src="$(cd "$(dirname "$0")" && (pwd -W 2>/dev/null || pwd))"   # (-W: a Windows lua reads C:/..., not /c/...)
"${LUA54:-lua5.4}" -e "assert(loadfile('$src/server/main.lua'))"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
# BeamNG's own JSON decoder (lua/common/ljson.lua) from the game's install: BEAMNG_DIR, default Steam's
lua="${BEAMNG_DIR:-$HOME/.steam/steam/steamapps/common/BeamNG.drive}/lua/common"
[ -f "$lua/ljson.lua" ] || { echo "BeamNG.drive not found: set BEAMNG_DIR to its install folder"; exit 1; }
cd "$tmp" && "${LUAJIT:-luajit}" "$src/test.lua" "$src" "$lua"
