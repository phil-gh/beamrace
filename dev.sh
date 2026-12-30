#!/bin/sh
# Dev setup (Linux; dev.ps1 on Windows): links the client, the dev extension and the server plugin into BeamNG's user
# folder, then starts BeamNG.Earth. Save a file and it reloads in the running game. --remove takes the links away.
#   BEAMNG_USER   the game's user folder (default ~/.local/share/BeamNG/BeamNG.drive/current)
#   BEAMNG_EARTH  what starts the game (default: the BeamNG.Earth AppImage next to this repo); --link-only: none
set -e
cd "$(dirname "$0")"
repo=$(pwd)
user=${BEAMNG_USER:-$HOME/.local/share/BeamNG/BeamNG.drive/current}
[ -d "$user/mods/unpacked" ] || { echo "no mods folder at $user/mods/unpacked (set BEAMNG_USER)" >&2; exit 1; }

# (links at the top only: the game mounts a mod folder that is a link, not links inside a mod folder)
for l in mods/unpacked/beamrace:client mods/unpacked/beamrace_dev:dev beamraceServer:server; do
  path=$user/${l%%:*}
  if [ -e "$path" ] && [ ! -L "$path" ]; then echo "$path is a real folder, not a link: move it away first" >&2; exit 1; fi
  rm -f "$path"                             # (the link only, never what it points to)
  [ "$1" = --remove ] || ln -s "$repo/${l#*:}" "$path"
done
if [ "$1" = --remove ]; then echo 'links removed'; exit 0; fi
echo "linked into $user"
[ "$1" = --link-only ] && exit 0

if [ -n "$BEAMNG_EARTH" ]; then exec $BEAMNG_EARTH; fi
# (from its own folder: the BeamMP launcher writes its Launcher.cfg where it starts)
for f in ../BeamNG.Earth-*.AppImage; do [ -x "$f" ] && cd .. && exec "./${f#../}"; done
echo 'start the game yourself (or set BEAMNG_EARTH)'
