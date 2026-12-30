# BeamRace

Shared routes, one race at a time for everyone, one scoreboard and the best run's ghost, for
[BeamNG.Earth](https://github.com/TecnaGamer/BeamNG.Earth) on your [BeamMP](https://beammp.com) server.

## Requirements

- A BeamMP server (Lua plugins, 5.3), and BeamNG.Earth with its BeamMP server plugin on it.
- Every player: BeamNG.drive with BeamMP and the BeamNG.Earth app (modding API v1, with the `gpsRoute` feature).
  BeamRace's client mod reaches players through the server like any BeamMP mod.

## Install

Linux / macOS:

```sh
BEAMMP_SERVER=/path/to/your/BeamMP-Server ./install.sh   # default: ../server beside this folder
```

Windows (PowerShell):

```powershell
powershell -ExecutionPolicy Bypass -File install.ps1 -Server C:\path\to\BeamMP-Server
```

Both zip `client/` into `Resources/Client/beamrace.zip` and copies `server/main.lua` to
`Resources/Server/BeamRace/main.lua` (`install.sh` runs the offline test first). Stop the server first: a mod zip changed under a running server breaks the
download for players who join. By hand: the same two steps; the zip holds `lua/`, `scripts/` and `ui/` at its top,
with `/` in its paths (Windows PowerShell 5.1's `Compress-Archive` writes `\`: use `install.ps1`).

## Use

Shared routes, one race at a time for everyone, one scoreboard and the best run's ghost, for BeamNG.Earth on your
BeamMP server.

**UI app:** Escape → UI apps → add **BeamRace** (category BeamNG.Earth). It lists the routes with their best time
(**Teleport** to its spawn point, **Start**, **Delete**: click twice), saves the GPS route under a name, and during a race shows your clock, the
standings and **End race**. The ghost button cycles **car → box → off**.

Or in chat:

| command | |
|---|---|
| `/race save NAME` | save the route planned on the BeamNG.Earth map (stops, below) |
| `/race NAME` | start a race on it for everyone: stop at the spawn point, then go; the clock runs from the start line to the finish line |
| `/race stop` | end the race (anyone can) |
| `/race list`, `/race top NAME` | the routes; a route's scoreboard |
| `/race ghost`, `/race delete NAME` | ghost car / box / off; delete a route |

- Only one race runs at a time. A player who joins during it gets it too. Laps can be repeated during a race; the
  standings show each player's best lap, then players still driving (by checkpoint).
- On the map: right-click → **Set GPS destination** first; after that the right-click menu also has **Add stop here**
  (stops are driven in the order added, before the destination; search results get a **+ Stop** button).
- The stops: **stop 1 = spawn point**, **stop 2 = start line** (3 to 200 m after the spawn point: the line is across
  the way from one to the other), further stops = checkpoints, the **destination = finish line**. A loop: the
  destination back at the start line. Save before driving to the stops (a stop reached is dropped from the GPS).
- No running starts: a run is timed only after standing still within 20 m of the spawn point (or Teleport there, which
  also turns the car to the start line). Another lap: back to the spawn point and stop.
- Start and finish lines are drawn as green and red see-through gates, 24 m wide; checkpoints count within 25 m.
  The finish line is turned across the road the GPS planned into it. A route has at most 11 stops.
- Routes saved before spawn points show as "old": save them again.
- Times are kept per player name; a BeamMP guest gets a new name every session.
- Saving a route again under the same name replaces it and clears its times.

**Ghost car (experimental):** the record run is recorded from the packets BeamMP sends for your car and played back
as a virtual BeamMP player through BeamMP's own remote-car code, with BeamNG's per-vehicle ghost flag on: it drives
through cars, all other cars collide as usual, and it is drawn half see-through. It waits at the start line, and spawns only when you
are 15 m clear of that spot (the box meanwhile). Records set before this version have no car recording: the box.
A new record's ghost reaches the others at the next race start.

## Files

| path | |
|---|---|
| `client/` | the client mod (`beamrace.zip`): `lua/ge/extensions/beamrace.lua`, the UI app in `ui/modules/apps/BeamRace/`, `scripts/beamrace/modScript.lua` |
| `server/main.lua` | the server plugin |
| `test.sh`, `test.lua` | offline check: the real plugin and two client copies against a fake BeamMP and BeamNG.Earth (bash, e.g. Git Bash on Windows; needs `luajit`, `lua5.4` and a BeamNG.drive install for its JSON decoder: `BEAMNG_DIR`, default Steam's on Linux; `LUAJIT`, `LUA54` name other binaries) |
| `install.sh`, `install.ps1` | build and install (`BEAMMP_SERVER` / `-Server`); the bash one tests first |

Data on the server: `Resources/Server/BeamRace/data.json` (routes, times) and `ghosts/` (the record runs).

