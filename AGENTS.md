# AGENTS.md

BeamRace: race add-on for BeamNG.Earth over BeamMP. Read README.md for what it does.

- `client/lua/ge/extensions/beamrace.lua`: game-engine Lua (LuaJIT). Uses `beamngEarth_api` (v1) and BeamMP's
  client modules (`MPVehicleGE`, `positionGE`, `MPInputsGE`), always through `rawget(_G, ...)`: either may be absent.
- `client/ui/modules/apps/BeamRace/`: Angular UI app; calls `beamrace.ui(cmd, arg)`, listens to `BeamRaceState` /
  `BeamRaceClock`.
- `server/main.lua`: BeamMP server plugin (Lua 5.3, `MP.*`, `Util.Json*`). It is the authority: validate everything
  a client sends. Client ↔ server events are named `brc*`.
- Routes: points = spawn point, start line, checkpoints…, finish (`v = 2`). A format change must keep old data
  on servers loading (as `v` does: older routes are listed as old).

Rules
- Run `./test.sh` after every change; extend `test.lua` for new behaviour. Must print `ALL PASS`.
- `./install.sh` only while the BeamMP server is stopped (it refuses otherwise).
- Windows and Linux servers both: plugin paths relative with `/`, route names are file names (no Windows device
  names), `install.sh` / `install.ps1` and `dev.sh` / `dev.ps1` kept in step, LF line endings (`.gitattributes`).
- No personal data in the repo: no home paths, user names, server keys (`ServerConfig.toml` stays out), real
  coordinates of players. Paths go through env vars (`BEAMMP_SERVER`, `BEAMNG_DIR`).
- Comments say why, briefly. Keep it small: no new files or abstractions without need.
- Live game: BeamNG.drive has a built-in MCP server (Options › Advanced › enable MCP; streamable HTTP at
  `http://127.0.0.1:29292/mcp`, only while the game runs) with `run_lua`, `get_logs`, `screenshot`. Use it to check a
  change in the running game, best with the dev setup (README › Develop): no BeamMP server, reloads on save.
  `beamraceDev.e2e()` there is the end-to-end check (on demand, not in `./test.sh`). Claude Code:
  `claude mcp add --transport http beamng http://127.0.0.1:29292/mcp`.
- The ghost car is a virtual BeamMP player (id 250) with `obj:setGhostEnabled(true)`; never turn off collisions
  between real players' cars.
