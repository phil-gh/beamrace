# History

Short record of the work so far (Dec 2026).

1. **Routes and timing:** routes from BeamNG.Earth's GPS stops, saved on the server; checkpoints, splits, a shared
   scoreboard; chat commands `/race …`.
2. **Box ghost:** the record run, played back as a see-through box.
3. **One race at a time:** started by anyone, for everyone; live standings; anyone may end it; late joiners get it.
4. **UI app:** route list with best times, start, delete, save the GPS route, race clock and standings, end race,
   ghost mode.
5. **Ghost car (experimental):** the record run's real car, recorded from BeamMP's own packets and replayed as a
   virtual BeamMP player with the per-vehicle ghost flag (no collisions with it; real cars still collide). Kept alive
   past BeamNG.Earth's remote-player handling (anchor, retain list). Drawn 50 % transparent.
6. **Standing starts:** stop 1 = spawn point, stop 2 = start line; timed only after stopping at the spawn point;
   Teleport button (spawn point, facing the line); start / finish lines as line crossings, drawn as see-through gates.
   Routes saved before show as old.
7. **Repo prep:** paths made configurable, test players renamed, README / AGENTS.md / this file, git repo.
8. **Windows:** `install.ps1` (zip with `/` paths), route names that are Windows device names refused, test harness
   runs under Git Bash, LF line endings enforced.
9. **Grid start:** Start lines everyone up behind the start line in random order, holds the cars till 3-2-1-GO (after
   everyone has loaded, 30 s at most); the clock runs from GO. Replaces stopping at the spawn point; old times dropped.
10. **Dev mode:** `dev.ps1` links the mod into the game; the server plugin runs inside it (no BeamMP server), saved files
    reload.
11. **Mid-screen display:** loading, countdown, checkpoints and finish drawn large with imgui, with sounds, as in the
    earlier single-player mod; GPS cleared at the finish.
12. **UI app:** looks like the earlier single-player mod: big clock and buttons, own pages for routes and saving. The
    selected route is each player's own; a start selects it for everyone.
13. **App fades out while driving:** above 20 km/h, back below 15; the clock stays during a race.
14. **Ghost car at GO:** loads parked hidden over the grid during loading and countdown, no box for the first seconds.
15. **Dev mode on Linux:** `dev.sh` links the mod and starts BeamNG.Earth; links at the top only (the game does not
    mount links inside a mod folder), `dev.ps1` moved to the same layout. The game's MCP server drives it.
16. **Ghost past the finish:** a record run is recorded on for 30 s after the line and its ghost sent again; the
    ghost plays on after our own finish too.
17. **End-to-end check:** `beamraceDev.e2e()` in dev mode races a real road in single player, a human run replayed by
    script AI in its car (fixture `dev/beamraceDev/e2e.json`), and checks the time, the checkpoint, the ghost and its
    run past the finish up to Stop.
18. **Replay:** a route's record run driven again by script AI, in the record's car, from the UI (▶) or `/race replay`;
    optionally for everyone, who are brought there and watch from the driven car.
19. **Shipped routes:** `server/presets.json` (built by `tools/presets/build.py` from OpenStreetMap, checked against
    OSRM): ten road races and three scenic routes, tabs in the routes menu, never deleted. Courses the GPS cannot
    drive raced by the gates alone; the next two checkpoints drawn as yellow gates; the GPS given 10 stops at a time,
    so shipped routes take 64 points. Nordschleife AI lap in game: works up to BeamNG.Earth's bridge steps, hence
    bridge to gantry beside the full lap.
20. **Scoreboard and resets:** each route keeps its 5 best runs (a driver may hold several), each with its ghost; a
    route's details in the UI app list them, each to replay (▶ moved there; `/race replay NAME N`). A car's resets
    during a run are recorded, and the ghost car and replays are reset and repaired there: a hard crash no longer
    leaves a replayed car unable to drive. Records from before become the first run, their ghosts kept.
21. **Grand Canyon start:** the route started in Grand Canyon Village, where the road turns round 130 m after the
    start line: it starts past that now, heading east. Shipped routes take a `rev`: a higher one replaces a server's
    copy (and its times), so such a fix reaches existing servers.
22. **Dev links and BeamMP:** with the dev setup linked in, a race started on a real BeamMP server never loaded for
    that player (announced, then nothing): the client registers its event handlers once, in single player, and the
    dev extension kept them to itself. BeamMP now gets them too.
23. **Generated routes:** the route overview's Generate tab: A → B or a circuit of a chosen length from the car, optionally
    on main roads, planned by BeamNG.Earth's GPS and checked (length, no road driven twice, a circuit's way through its
    start line); it becomes the GPS route, saved as a planned one. A saved route's map line now finds stops between
    the GPS line's points too.
