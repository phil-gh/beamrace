#!/bin/bash
# Builds the client mod (beamrace.zip) and installs both halves into the BeamMP server. Run after changing the code.
# The server reloads a changed plugin by itself; a changed beamrace.zip reaches players at their next join.
set -e
src="$(cd "$(dirname "$0")" && pwd)"
# the BeamMP server's folder (the one with ServerConfig.toml): BEAMMP_SERVER, default ../server beside this folder
res="${BEAMMP_SERVER:-$src/../server}/Resources"
[ -d "$res" ] || { echo "no $res: set BEAMMP_SERVER to your BeamMP server folder"; exit 1; }
# (the server announces the mods' hashes at its start: a zip changed under it breaks the download for joining players)
pgrep -x BeamMP-Server > /dev/null && { echo "the server is running: stop it first (quit the game / pkill -x BeamMP-Server)"; exit 1; }
"$src/test.sh" > /dev/null || { echo "test failed: run ./test.sh"; exit 1; }
rm -f "$res/Client/beamrace.zip"
(cd "$src/client" && zip -qrX "$res/Client/beamrace.zip" lua scripts ui)
mkdir -p "$res/Server/BeamRace"
cp "$src/server/main.lua" "$src/server/presets.json" "$res/Server/BeamRace/"
echo "installed: $res/Client/beamrace.zip, $res/Server/BeamRace/main.lua, presets.json"
