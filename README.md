# BeamRace

Shared routes, one race at a time for everyone, a scoreboard of the 5 best runs with their ghosts, for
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

## Develop (live reload)

```sh
./dev.sh                                                    # Linux: links, then starts BeamNG.Earth; --remove
```
```powershell
powershell -ExecutionPolicy Bypass -File dev.ps1            # Windows, once; -Remove takes the links away
```

`dev.sh` starts the BeamNG.Earth AppImage next to the repo, if there is one (`--link-only`: not); its user folder is
`$BEAMNG_USER` (default `~/.local/share/BeamNG/BeamNG.drive/current`). `dev.ps1` from before the Linux one: move the
`beamrace_dev` folder out of `mods/unpacked` first. Then play BeamNG.Earth in single player and add the BeamRace UI app. No BeamMP server, no
auth key, no zip: `server/main.lua` runs inside the game, and saving it or the client's Lua reloads both (the race on
is lost: Start again); saving the app's `app.js` reloads the UI. Routes and times: `settings/beamraceDev/` in the user
folder (`settings/beamracedev/` on Linux). Not testable this way: several players, the ghost car (the box only), chat commands.

End-to-end check, on demand: in BeamNG.Earth single player with the dev setup, run `beamraceDev.e2e()` in the game's Lua
console (or through its MCP server, Options › Advanced); `beamraceDev.e2eResult` then says `PASS` or `FAIL: step`. It
races a real road on Tenerife (~1 min) in the fixture's car, replaying a human run with BeamNG's script AI: saved from
GPS stops, start, GO, checkpoint, finish, the crash after the line, Stop, the ghost and its run past the finish. The run
and the car: `dev/beamraceDev/e2e.json`.

Joining a BeamMP server switches all your own mods off: switch `beamrace` and `beamrace_dev` on again in the mod
manager afterwards.

## Use

Shared routes, one race at a time for everyone, a scoreboard of the 5 best runs with their ghosts, for BeamNG.Earth on your
BeamMP server.

**UI app:** Escape → UI apps → add **BeamRace** (category BeamNG.Earth). **Routes** opens the route overview over almost
the whole screen: the list (tabs: your own **Custom** routes, the shipped **Road races** and **Scenic** routes, below),
and for the route clicked its map, description, length and scoreboard (the 5 best runs, a driver may hold several),
each run with **▶** to replay it (below; **Replays for everyone** makes it a replay everyone watches). **Pick** makes it
the route of the app's big **Start** button, **START** races it at once, **Teleport** goes to its spawn point; your own
routes are described (500 characters; only their creator) and deleted (click twice) there, the shipped ones are fixed.
**Export** copies one of your server's own routes (not a shipped one) to the clipboard as a string (`BR1:…`: stops,
map line, length, description; no times), and **Import from clipboard** saves such a string after showing what it holds,
under a free name (`name-2`, …) as yours.
The **Generate** tab makes a new route from where your car is: **A → B** or **Circuit**, its length in km, and **Main
roads only** (most of it on numbered roads: B 27, SS38, US 180). **Generate** plans random stops round the car with
BeamNG.Earth's GPS until one fits (about the length, never over the same road twice, a circuit through its start line
the right way; after 16 plans the closest) and shows it on the map: spawn point, start line, 8 checkpoints, finish. It
is your GPS route then: save it under a name there (as **Save route** would), or **Generate another**. Each player
generates their own; where roads are few (a canyon rim) a circuit or a length may not exist.
✕ or Esc closes it, so do a start, a replay and driving off. The map is BeamNG.Earth's world map; the line is the road
the GPS planned when the route was saved (a route saved before that: its stops joined straight, until saved again).
The main view shows your clock, last time and the record, and during a race the standings and **End race**. Someone's
start moves everyone to their route. **Save route** saves the GPS route. Above 20 km/h the app fades out (in a race the
clock stays) and comes back below 15 km/h. The ghost button cycles **car → box → off**.

Or in chat:

| command | |
|---|---|
| `/race save NAME` | save the route planned on the BeamNG.Earth map (stops, below) |
| `/race NAME` | start a race on it: everyone is lined up behind the start line and held till 3-2-1-GO; the clock runs from GO |
| `/race stop` | end the race (anyone can) |
| `/race list`, `/race top NAME` | the routes; a route's scoreboard (its 5 best runs) |
| `/race ghost`, `/race delete NAME` | ghost car / box / off; delete a route |
| `/race replay NAME [N]`, `/race replayall NAME [N]` | replay the record run (or the scoreboard's Nth) in your car; the same with everyone watching |

- Only one race runs at a time. **Start** (anyone) lines everyone up anew, in a new random order, and discards the
  runs under way; it may be another route. It is refused while someone else's run has been going for more than
  20 s (`/race stop` still ends the race for everyone). A player who joins during a race is in at the next start.
- One run per player and start; the standings show the finishers, then players still driving (by checkpoint).
- The start: you are teleported behind the start line (the first car 5 m, then every 8 m, in a straight line towards
  the spawn point: with a bend there the rear cars stand off the road), your car is repaired and held. The countdown
  begins once everyone has loaded, after 30 s at the latest.
- Loading, 3-2-1-GO, checkpoints and the finish time show large mid screen (with sounds), with the gap to the ghost in
  green or red. The GPS route is cleared at the finish.
- On the map: right-click → **Set GPS destination** first; after that the right-click menu also has **Add stop here**
  (stops are driven in the order added, before the destination; search results get a **+ Stop** button).
- The stops: **stop 1 = spawn point**, **stop 2 = start line** (3 to 200 m after the spawn point: the line is across
  the way from one to the other), further stops = checkpoints, the **destination = finish line**. A loop: the
  destination back at the start line. Save before driving to the stops (a stop reached is dropped from the GPS).
- Gates are feather flags at the roadsides (no collision; **Flags as checkpoints** in the route overview, off: see-through boxes): three a side at start and finish (a loop's one line: one
  START / FINISH gate), a pair at each of the next two checkpoints; checkpoints count within 25 m. The finish line is
  turned across the road the GPS planned into it. A saved route has at most 11 stops (the map plans no more).
- Routes saved before spawn points show as "old": save them again. Times from before the standing start at GO are
  dropped when the server first loads them (the routes stay).
- Times are kept per player name; a BeamMP guest gets a new name every session.
- Saving a route again under the same name replaces it and clears its times (its description stays).

**Shipped routes:** `server/presets.json` holds routes that come with BeamRace, added to a server when missing; they
cannot be deleted or overwritten by players. One BeamRace corrects comes with a higher `rev` and replaces the server's
copy, its times and ghosts with it (they were of the old course). Road races: the Nordschleife (a full lap, and `nordschleife-btg`, bridge to
gantry, below), Spa, Monaco, Guia (Macau), Mount Panorama (Bathurst), Snaefell Mountain (Isle of Man), Pikes Peak,
and the historic Montjuïc and Solitude circuits; scenic: Grand Canyon (East Rim Drive), Stelvio Pass, Transfăgărășan.
Up to 64 points: the GPS gets the next 10 stops at a time, moved on once half of them are passed. Courses the GPS
cannot drive (raceways: the Nordschleife, Spa) or detours on (Monaco, Guia) have no GPS route (`"gps": false`): the
gates show the way, a loop's finish line is its start line. BeamNG.Earth 1.11.6 builds some Nordschleife bridges with
a step (the one after Döttinger Höhe, Breidscheid, two on Döttinger Höhe): `nordschleife-btg` starts after the first
and finishes before it. `tools/presets/build.py` builds them from OpenStreetMap (ODbL: the note in the file),
checked against OSRM's car profile (the router BeamNG.Earth's GPS uses); see its header.

**Ghost car (experimental):** the record run is recorded from the packets BeamMP sends for your car and played back
as a virtual BeamMP player through BeamMP's own remote-car code, with BeamNG's per-vehicle ghost flag on: it drives
through cars, all other cars collide as usual, and it is drawn half see-through. It loads parked out of sight during
the countdown (the box on the grid meanwhile) and starts at GO. Records set before it have no car recording: the box.
A record run is recorded on for 30 s past the finish, so its ghost drives on (or crashes) after the line; it goes up at
the finish and again with those 30 s (sooner on a teleport, a new start or the race ended). A new record's ghost
reaches the others at the next race start. Every run on the scoreboard keeps its ghost (you race the record's); one
pushed off loses it. Resets of your car during a run (after a crash, say) are recorded with it: the ghost car and a
replay are reset and repaired there too, so a hard crash does not leave them stuck.

**Replay:** with no race on, a run from a route's scoreboard is driven again in your car by BeamNG's script AI (positions over
time, real physics): you are teleported to the first place on the grid and it drives the run, the 30 s past the finish
included, then lets go of the car (**End replay** or a teleport sooner); its start and finish lines are drawn as in a
race. For the replay your car is swapped for the run's (BeamMP runs only: older and single-player ones have no
car recording, so it stays yours), and you get your own back after; it collides as any car. **For everyone** (the option): everyone is brought behind the driven car and watches from it once
it is near; meanwhile all other cars (theirs, parked on the grid) are pass-through, so the replay cannot hit them.
No race starts till it is over or someone ends it (`/race stop`).

## Files

| path | |
|---|---|
| `client/` | the client mod (`beamrace.zip`): `lua/ge/extensions/beamrace.lua`, the UI app in `ui/modules/apps/BeamRace/`, `scripts/beamrace/modScript.lua` |
| `server/main.lua` | the server plugin |
| `server/presets.json` | the routes shipped with it (above) |
| `tools/presets/build.py` | builds `presets.json` from OpenStreetMap (Python 3, network: Overpass, OSRM), not in the zip |
| `dev.sh`, `dev.ps1`, `dev/` (with the end-to-end fixture) | live-reload dev setup (above), not in the zip |
| `test.sh`, `test.lua` | offline check: the real plugin and two client copies against a fake BeamMP and BeamNG.Earth (bash, e.g. Git Bash on Windows; needs `luajit`, `lua5.4` and a BeamNG.drive install for its JSON decoder: `BEAMNG_DIR`, default Steam's on Linux; `LUAJIT`, `LUA54` name other binaries) |
| `install.sh`, `install.ps1` | build and install (`BEAMMP_SERVER` / `-Server`); the bash one tests first |

Data on the server: `Resources/Server/BeamRace/data.json` (routes, times) and `ghosts/` (the scoreboard runs).

