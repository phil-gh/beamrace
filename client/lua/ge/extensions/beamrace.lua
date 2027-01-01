-- BeamRace (client): shared routes, timed runs and ghosts for BeamNG.Earth over BeamMP.
-- The UI app (ui/modules/apps/BeamRace) and chat commands (/race help) go to the server plugin
-- (Resources/Server/BeamRace/main.lua), which tells this side what to do through BeamMP events (brc*). Positions are
-- real lat / lon from beamngEarth_api, so BeamNG.Earth's moving origin (rebases) does not matter.
--
-- Ghosts: a box drawn along the record run, or (experimental, the default) the record run's real car, played back as a
-- virtual BeamMP player: the run is recorded from the packets BeamMP sends for our car (position, rotation, velocity,
-- inputs), and played back through BeamMP's own remote-car code under a player id no one has. That car has BeamNG's
-- per-vehicle ghost flag on (obj:setGhostEnabled), so it drives through cars; every other car collides as always.
local M = {}

local R = 25             -- m: a checkpoint is passed within this distance
local GRID_FIRST = 5     -- m: the first car's place behind the start line
local GRID_GAP = 8       -- m: between the cars lined up behind it
local FAR = 300          -- m: farther off, BeamNG.Earth loads the world there first
local SETTLE = 2         -- s the roads must have stayed loaded before we report ready
local COUNT = 3          -- s of countdown
local GATE_W = 24        -- m: the start / finish line's width (a crossing counts within it)
local FLAG = '/levels/west_coast_usa/art/shapes/objects/featherflag_beamng.dae'   -- (the game's own, 7.5 m)
local FLAG_SCALE = 0.6
local FLAG_OFF = 6       -- m: a flag this far beside the gate's point where the game knows no road there
local GATE_H = 4         -- m: a see-through gate's height (the flags off)
local GATE_COLOR = { start = { 0.2, 1, 0.3, 0.2 }, finish = { 1, 0.25, 0.2, 0.2 },   -- (80 % transparent)
  cp = { 1, 0.85, 0.1, 0.12 } }
local CP_AHEAD = 2       -- the next checkpoints drawn as gates
local GPS_STOPS = 10     -- BeamNG.Earth's GPS takes 10 stops: a longer route's next ones, moved on GPS_STOPS / 2 at a time
local GHOST_ALPHA = 0.5  -- the ghost car's mesh alpha
local GHOST_DT = 0.2     -- s between box-ghost samples
local GHOST_MAX = 9000   -- samples (30 min); a longer run is still timed, without a ghost
local GHOST_Z = 0.75     -- m: the ghost box's centre over the recorded position (calibration knob)
local CAR_DT = 0.1       -- s between real-car samples
local CAR_MAX = 18000    -- samples (30 min)
local TAIL = 30          -- s: a record run recorded on past the finish (the ghost drives on, or crashes), then sent again
local CAR_SEND = 1 / 30  -- s between position packets to the ghost car (BeamMP sends 50 a second)
local CAR_CLEAR = 15     -- m: the ghost car spawns only this far from us (it is solid until its ghost flag is on)
local CAR_PARK = 50      -- m: over its start, hidden, the ghost car loads there while we are held (it takes seconds)
local FAKE = 250         -- the ghost car's BeamMP player id (the server's start at 0)
local SID = FAKE .. '-0'
local CHUNK = 16000      -- bytes of ghost data per message (BeamNG.Earth itself sends 24 KB ones)
local MODES = { car = 'box', box = 'off', off = 'car' }

-- a route's points: spawn point, start line, checkpoints..., finish line
local route              -- { name, rev, points = { { lat, lon }... }, cut, gStart, gFin (gates, below) }
local state = 'idle'     -- idle | loading (lined up, held) | countdown | running | done (till the next start)
local t, nextCp, splits, samples, clockT = 0, 3, {}, {}, 0
local grid = {}            -- the start under way: { needTp, placed, sent, go, wait, settled, hold, count, n }
local passed = nil         -- the checkpoint just counted (R m before it): its flags stay till we are past them
local driven, prevP = 0, nil   -- m driven this run (the GPS knows a map-stops route only to the next stop); last pose
local face, faceT, tuneT = nil, nil, 0   -- teleport to a spawn point: then turn to the start line; finish-line tuning
local ghost, ghostIn = nil, nil   -- ghost: { by, t, splits, s = { { lat, lon, alt, hdg }... }, car, rs (its resets) }
local ghostMode = 'car'
local registered = false
local server = {}        -- the server's last brcState: { routes, race }
local selected = nil     -- the route the app's Start button means: ours, till someone's start moves everyone to theirs
local lasts, finished = {}, nil   -- our last time per route { rev, t }; this start's finish time
local tail = nil         -- after a scoreboard finish: { route, rev, t } till its ghost goes up with TAIL s more
local resets = {}        -- s into the run our car was reset (a crash, recovery): its ghost and replays reset there too
-- a record run replayed (no race on): { name, drive (our car drives it) or driver (whose car we watch from), all,
-- s (its box ghost), rs (its resets), ri (the next one), car (the run's car: jbm, vcf), mine (our car meanwhile
-- swapped for it: model, config),
-- phase = load | drive | watch, wait, t (s into it), rebased, own (our car, while watching), watching (the driver's
-- car id we entered), ghosted (for everyone: the parked cars' ids made pass-through, see updateReplay), ghostT }
local replay = nil
local replayAll = false  -- the app's option: replays for everyone
local useFlags = true    -- the app's option: gates as feather flags, else see-through boxes
local clock = 0          -- s of sim time (the ghost car's packet clock)
local banner = nil       -- the big text mid screen: { text, left (s), scale, diff (s to the ghost), by }
-- real-car recording: BeamMP's latest position packet of our car, our inputs, the run's samples
local lastPkt, inputs, bucket = nil, {}, nil
local carS, carI, carVeh, carLast, carBad = {}, {}, nil, nil, false
-- the ghost car now
local gc = { spawned = false, sendT = 0, flagT = 0, ii = 1, ri = 1, lastGt = -1 }

local function api()
  local a = rawget(_G, 'beamngEarth_api')
  if a and a.version() == 1 then return a end
end
local function g(name) return rawget(_G, name) end
local function msg(text, ttl, cat)
  local f = g('ui_message')
  if f then f(text, ttl or 5, cat or 'beamrace', 'flag') end
end
local function send(name, data)
  local f = g('TriggerServerEvent')
  if f then f(name, jsonEncode(data)) end
end
local function fmt(s) return string.format('%d:%06.3f', math.floor(s / 60), s % 60) end
local function delta(d) return string.format('%s%.3f', d < 0 and '-' or '+', math.abs(d)) end

local function enu(lat0, lon0, lat, lon)         -- m east, north of (lat0, lon0), equirectangular (plenty here)
  local k = math.pi / 180
  return (lon - lon0) * k * math.cos(lat0 * k) * 6371000, (lat - lat0) * k * 6371000
end
local function dist(lat1, lon1, lat2, lon2)
  local x, y = enu(lat1, lon1, lat2, lon2)
  return math.sqrt(x * x + y * y)
end

-- a start / finish line: through point `at`, across the way coming from point `from` ({ lat, lon, ux, uy }: u the
-- direction of travel, east / north); crossed when a pose goes from behind it to past it within GATE_W / 2 of `at`
local function gate(at, from)
  local ex, ey = enu(at[1], at[2], from[1], from[2])
  local m = math.sqrt(ex * ex + ey * ey)
  if m < 1 then return { at[1], at[2], 0, 1 } end
  return { at[1], at[2], -ex / m, -ey / m }
end
local function finishGate(pts, gps, gStart)  -- (a circuit without GPS, see setGps: its finish line is its start line)
  local f, st = pts[#pts], pts[2]
  return gps == false and dist(f[1], f[2], st[1], st[2]) < 1 and gStart or gate(f, pts[#pts - 1])
end
local function crossed(gt, p0, p)
  local x0, y0 = enu(gt[1], gt[2], p0.lat, p0.lon)
  local x1, y1 = enu(gt[1], gt[2], p.lat, p.lon)
  return x0 * gt[3] + y0 * gt[4] < 0 and x1 * gt[3] + y1 * gt[4] >= 0 and math.abs(y1 * gt[3] - x1 * gt[4]) <= GATE_W / 2
end

local function title(name)         -- a shipped route's title, else its name
  for _, r in ipairs(server.routes or {}) do if r.name == name and r.title then return r.title end end
  return name
end

-- mid screen: drawn with imgui, so it shows without the UI app ---------------------------------------------------------

local function flash(text, seconds, scale, diff, by)
  banner = { text = text, left = seconds or 1, scale = scale or 7, diff = diff, by = by }
end
local function sound(name)
  local e = g('Engine')
  if e then e.Audio.playOnce('AudioGui', 'event:>UI>' .. name) end
end
local function drawBanner(dtReal)
  local im = g('ui_imgui')
  if not (banner and im) then return end
  local vp = im.GetMainViewport()
  im.SetNextWindowPos(im.ImVec2(vp.Pos.x + vp.Size.x * 0.5, vp.Pos.y + vp.Size.y * 0.3), im.Cond_Always, im.ImVec2(0.5, 0.5))
  im.SetNextWindowBgAlpha(0.5)
  im.Begin('##beamraceBanner', nil, bit.bor(im.WindowFlags_NoTitleBar, im.WindowFlags_AlwaysAutoResize,
    im.WindowFlags_NoInputs, im.WindowFlags_NoFocusOnAppearing, im.WindowFlags_NoSavedSettings))
  im.SetWindowFontScale(banner.scale)
  im.TextUnformatted(banner.text)
  if banner.diff then                       -- (green: ahead of the ghost, red: behind it)
    local c = banner.diff <= 0 and im.ImVec4(0.2, 1, 0.3, 1) or im.ImVec4(1, 0.25, 0.2, 1)
    im.TextColored(c, delta(banner.diff) .. ' s vs ' .. banner.by)
  end
  im.End()
  banner.left = banner.left - dtReal
  if banner.left <= 0 then banner = nil end
end

-- the UI app ---------------------------------------------------------------------------------------------------------

local function pushUi()
  local gh = g('guihooks')
  if not gh then return end
  local cfg = g('MPConfig')
  local last
  for _, r in ipairs(server.routes or {}) do
    local l = r.name == selected and lasts[selected]
    if l and l.rev == r.rev then last = l.t end
  end
  gh.trigger('BeamRaceState', { routes = server.routes or {}, race = server.race, mode = ghostMode,
    me = cfg and cfg.getNickname and cfg.getNickname() or '', state = state, route = route and route.name,
    selected = selected, last = last, finished = finished, replay = replay and replay.name, everyone = replayAll, flags = useFlags })
end
local function pushClock()
  local gh = g('guihooks')
  if gh then
    gh.trigger('BeamRaceClock', { t = t, cp = #splits, n = route and #route.points - 2 or 0, state = state })
  end
end

-- the map tiles of the app's route overview, from BeamNG.Earth's world map (files its server writes; the UI loads no web
-- page itself): list { { z, x, y } }, returns { "z/x/y" = the tile's file } for those there, asks for the others
function M.tiles(list)
  local s, out = g('beamngEarth_settings'), {}
  if not (s and s.mapTiles and s.mapTilePath and type(list) == 'table') then return out end
  local want = {}
  for i, q in ipairs(list) do want[i] = { q[1], q[2], q[3], 'map' } end
  for _, key in ipairs(s.mapTiles(want)) do
    local z, x, y = key:match('^map/(%d+)/(%d+)/(%d+)$')
    if z then out[z .. '/' .. x .. '/' .. y] = s.mapTilePath('map', tonumber(z), tonumber(x), tonumber(y)) end
  end
  return out
end

-- a route as a string to share: BR1: and base64 of its JSON, the points as Google's encoded polyline (~1 m, short)
local SHARE, SHARE_MAX = 'BR1:', 20000
local pasted = nil       -- the route read from the clipboard, till the app's Import confirms it
local function packPoints(pts)
  local out, last = {}, { 0, 0 }
  for _, p in ipairs(pts) do
    for k = 1, 2 do
      local v = math.floor(p[k] * 1e5 + 0.5)
      local d = v - last[k]
      last[k], d = v, d < 0 and -2 * d - 1 or 2 * d
      while d >= 32 do
        out[#out + 1] = string.char(95 + d % 32)
        d = math.floor(d / 32)
      end
      out[#out + 1] = string.char(63 + d)
    end
  end
  return table.concat(out)
end
local function unpackPoints(s)
  if type(s) ~= 'string' then return end
  local pts, last, k, d, mul = {}, { 0, 0 }, 1, 0, 1
  for i = 1, #s do
    local c = s:byte(i) - 63
    d, mul = d + c % 32 * mul, mul * 32
    if c < 32 then
      last[k] = last[k] + (d % 2 == 0 and d / 2 or -(d + 1) / 2)
      if k == 2 then pts[#pts + 1] = { last[1] / 1e5, last[2] / 1e5 } end
      k, d, mul = 3 - k, 0, 1
    end
  end
  return pts
end
local function share(d)                -- to the app: { copied } | { name, km, cps } | { error }
  local gh = g('guihooks')
  if gh then gh.trigger('BeamRaceShare', d) end
end
local function onExport(data)
  local d, b64, im = jsonDecode(data), g('mime'), g('ui_imgui')
  if type(d) ~= 'table' or type(d.points) ~= 'table' then return end
  -- (imgui's clipboard: the game's setClipboard writes nothing here)
  if not (b64 and im) then return share({ error = 'no clipboard here' }) end
  im.SetClipboardText(SHARE .. (b64.b64(jsonEncode({ n = d.name, p = packPoints(d.points), l = d.line and packPoints(d.line),
    d = d.dist and math.floor(d.dist), t = d.desc }))))
  share({ copied = d.name })
end
local function readShare()             -- the clipboard's route, or nil
  local b64, im = g('mime'), g('ui_imgui')
  local p = b64 and im and im.GetClipboardText()                  -- (a C string, or null)
  local s = p ~= nil and require('ffi').string(p):gsub('%s', '')  -- (a chat may have wrapped it)
  if not s or #s > SHARE_MAX or s:sub(1, #SHARE) ~= SHARE then return end
  local ok, d = pcall(function() return jsonDecode((b64.unb64(s:sub(#SHARE + 1)))) end)
  if not (ok and type(d) == 'table' and type(d.n) == 'string') then return end
  local points = unpackPoints(d.p)
  if not points or #points < 3 then return end
  return { name = d.n, points = points, line = unpackPoints(d.l), dist = tonumber(d.d),
    desc = type(d.t) == 'string' and d.t or nil }
end

-- the app's buttons: info NAME, desc { name, desc }, refresh, select NAME, ghost (cycle car / box / off), teleport NAME, save NAME, start NAME, delete NAME, stop,
-- export NAME, paste (read an exported route off the clipboard), import (save the one pasted),
-- generate { km, loop, main } (a new route round the car, as the GPS route)
local generate           -- (below, with the route generator)
function M.ui(cmd, arg)
  if cmd == 'refresh' then
    pushUi()
    send('brcCmd', { c = 'state' })
  elseif cmd == 'desc' then
    send('brcDesc', arg)
  elseif cmd == 'paste' then
    pasted = readShare()
    share(pasted and { name = pasted.name, km = pasted.dist and pasted.dist / 1000, cps = #pasted.points - 3 }
      or { error = 'no BeamRace route in the clipboard' })
  elseif cmd == 'import' then
    if pasted then send('brcImport', pasted) end
    pasted = nil
    share({})
  elseif cmd == 'select' then
    selected = arg
    pushUi()
  elseif cmd == 'ghost' then
    ghostMode = MODES[ghostMode]
    pushUi()
  elseif cmd == 'flags' then
    useFlags = not useFlags
    pushUi()
  elseif cmd == 'everyone' then             -- (the option: a replay for everyone)
    replayAll = not replayAll
    pushUi()
  elseif cmd == 'replay' then
    if state ~= 'idle' and state ~= 'done' or replay then return msg('BeamRace: a replay when no race or replay is on') end
    send('brcCmd', { c = replayAll and 'replayall' or 'replay', a = tostring(arg or '') })
  elseif cmd == 'generate' then
    generate(type(arg) == 'table' and arg or {})
  elseif cmd == 'teleport' then             -- to the route's spawn point, then facing its start line (onUpdate)
    if state == 'loading' or state == 'countdown' then return end      -- (held on the grid)
    local r, a = nil, api()
    for _, x in ipairs(server.routes or {}) do if x.name == arg then r = x end end
    if not (r and type(r.spawn) == 'table' and type(r.start) == 'table' and a) then
      return msg('BeamRace: that route has no spawn point (save it again)')
    end
    local ok, why = a.teleport(r.spawn[1], r.spawn[2], 'BeamRace ' .. r.name)
    if ok then face = { s = r.spawn, e = r.start } else msg('BeamRace: teleport: ' .. tostring(why)) end
  else
    send('brcCmd', { c = tostring(cmd), a = tostring(arg or '') })
  end
end

local function sendGhost(m)                -- the run's ghost so far, for its result m = { route, rev, t } (the server checks)
  local car = not carBad and carVeh and #carS > 1 and #carS <= CAR_MAX
    and { v = carVeh, p = table.concat(carS, ';'), i = carI } or nil
  local box = #samples <= GHOST_MAX and table.concat(samples, ';') or nil
  local data = box and jsonEncode({ d = box, car = car, rs = #resets > 0 and resets or nil })
  if not data then return end
  local id, n = tostring(os.time()) .. '-' .. tostring(math.random(1000000)), math.ceil(#data / CHUNK)
  for i = 1, n do
    send('brcGhost', { id = id, i = i, n = n, route = m.route, rev = m.rev, t = m.t,
      d = data:sub((i - 1) * CHUNK + 1, i * CHUNK) })
  end
end

local function endTail()                   -- (early too: a teleport, a new start, the race ended)
  if tail then sendGhost(tail) tail = nil end
end

local function carLua(cmd)                 -- a Lua command to our car
  local veh = g('getPlayerVehicle') and g('getPlayerVehicle')(0)
  if veh then veh:queueLuaCommand(cmd) end
end

local function swapCar(model, config)     -- our car replaced, where it is
  local cv = g('core_vehicles')
  if cv then pcall(cv.replaceVehicle, model, { config = config }) end
end

local function endReplay(told)             -- (told: the server ended it, nothing to tell it)
  local r = replay
  if not r then return end
  replay = nil
  if r.drive and r.phase == 'drive' then carLua('ai.setMode("disabled")') end
  if r.mine then swapCar(r.mine.model, r.mine.config) end   -- (our own car back)
  for id in pairs(r.ghosted or {}) do g('be'):queueObjectFastLua(id, 'obj:setGhostEnabled(false)') end
  if r.drive and r.all and not told then send('brcCmd', { c = 'replayend', a = '' }) end
  local own = r.own and g('getObjectByID') and g('getObjectByID')(r.own)
  if own then g('be'):enterVehicle(0, own) end   -- (back from watching the driver's car)
  pushUi()
end

local function setGps()
  local a = api()
  if not (a and route) then return end
  if route.gps == false then return a.gpsClear() end   -- (a course the GPS cannot route, a closed circuit: gates only)
  local pts, n = {}, #route.points
  -- (not the spawn point: it lies behind the grid, the GPS would turn us round; past the start: from the window holding
  -- the next checkpoint, so it moves when half its stops are passed)
  local half = GPS_STOPS / 2
  local first = state == 'running' and 2 + math.floor((nextCp - 2) / half) * half or 2
  for i = first, math.min(n, first + GPS_STOPS - 1) do
    local p = route.points[i]
    pts[#pts + 1] = { lat = p[1], lon = p[2], name = i == 2 and 'Start' or i == n and 'Finish' or ('CP ' .. (i - 2)) }
  end
  local ok, why = a.gpsSetRoute(pts)
  if not ok then msg('GPS: ' .. tostring(why)) end
end

-- the ghost car: a virtual BeamMP player -----------------------------------------------------------------------------

local function mpOk()
  local v, p, i, st, net = g('MPVehicleGE'), g('positionGE'), g('MPInputsGE'), g('settings'), g('MPCoreNetwork')
  return v and p and i and st and net and type(v.handle) == 'function' and type(p.handle) == 'function'
    and type(i.handle) == 'function' and net.isMPSession and net.isMPSession()
end

-- (once per BeamMP / BeamNG.Earth module table, and safe over a reload of this one: the wrappers look this module up)
local function hookBeamMP()
  local function wrap(tbl, key, hook)
    if type(tbl) ~= 'table' or type(tbl[key]) ~= 'function' or tbl['br_' .. key] then return end
    local orig = tbl[key]
    tbl[key] = function(...)
      local br = rawget(_G, 'beamrace')
      if br and br[hook] then pcall(br[hook], ...) end
      return orig(...)
    end
    tbl['br_' .. key] = true
  end
  wrap(g('positionGE'), 'sendVehiclePosRot', '_pos')       -- our car's position packets, as BeamMP sends them
  wrap(g('MPInputsGE'), 'sendInputs', '_inputs')          -- ... and its inputs (only the changed ones)
  -- BeamNG.Earth switches off every car whose owner's world origin it was not told (mpsession), and forgets every
  -- player the server's list does not name (mpanchor.retainRemote): the ghost player is kept in that list
  local ma = package.loaded['beamngEarth/mpanchor']
  if ma and type(ma.retainRemote) == 'function' and not ma.br_retain then
    local orig = ma.retainRemote
    ma.retainRemote = function(players)
      local c = {}
      for k, v in pairs(players or {}) do c[k] = v end
      c[tostring(FAKE)] = true
      return orig(c)
    end
    ma.br_retain = true
  end
end

local function isMine(id)
  local b = g('be')
  return b and id == b:getPlayerVehicleID(0)
end
function M._pos(data, id) if isMine(id) then lastPkt = data end end
function M._inputs(data, id)
  if not isMine(id) then return end
  local d = jsonDecode(data)
  if type(d) ~= 'table' then return end
  for k, v in pairs(d) do
    inputs[k] = v
    if state == 'running' or tail then bucket = bucket or {} bucket[k] = v end
  end
end

local function spawnInfo()                 -- our car as BeamMP's spawn packet has it (MPVehicleGE.sendVehicleSpawn)
  local h, gpv, ext = g('MPHelpers'), g('getPlayerVehicle'), g('extensions')
  if not (h and gpv and ext and ext.core_vehicle_manager) then return nil end
  local ok, v = pcall(function()
    local veh = gpv(0)
    local vcf = h.simplifyVehConfig(deepcopy(ext.core_vehicle_manager.getVehicleData(veh:getID()).config))
    vcf.paints = h.getColorsFromVehObj(veh)
    vcf.licenseName = 'GHOST'
    return { jbm = veh:getJBeamFilename(), vcf = vcf }
  end)
  return ok and v or nil
end

local CAR_FMT = '%.7f,%.7f,%.2f,%.4f,%.4f,%.4f,%.4f,%.2f,%.2f,%.2f,%.3f,%.3f,%.3f'
local function carSample(a, p)              -- BeamMP's latest packet of our car: lat, lon, h, rot, vel, rvel
  local d = lastPkt and jsonDecode(lastPkt)
  if type(d) == 'table' and type(d.pos) == 'table' and type(d.rot) == 'table' and type(d.vel) == 'table'
      and type(d.rvel) == 'table' and a.toGeo then
    local la, lo, h = a.toGeo(d.pos[1], d.pos[2], d.pos[3])
    -- (a packet from before a rebase, converted after it, lands far off: the last good sample again)
    if la and dist(la, lo, p.lat, p.lon) < 50 then
      local r, v, w = d.rot, d.vel, d.rvel
      carLast = string.format(CAR_FMT, la, lo, h, r[1], r[2], r[3], r[4], v[1], v[2], v[3], w[1], w[2], w[3])
    end
  end
  if not carLast then carBad = true end
  carS[#carS + 1] = carLast or ''
  if bucket then carI[#carI + 1] = { math.floor(t * 100) / 100, bucket } bucket = nil end
end

local function parseCar(c)
  if not (type(c) == 'table' and type(c.v) == 'table' and type(c.v.jbm) == 'string' and type(c.p) == 'string'
          and type(c.i) == 'table') then return nil end
  local s = {}
  for rec in c.p:gmatch('[^;]+') do
    local n = {}
    for x in rec:gmatch('[^,]+') do n[#n + 1] = tonumber(x) end
    if #n ~= 13 then return nil end
    s[#s + 1] = n
  end
  for _, e in ipairs(c.i) do
    if not (type(e) == 'table' and type(e[1]) == 'number' and type(e[2]) == 'table') then return nil end
  end
  return #s > 1 and { v = c.v, s = s, i = c.i } or nil
end

local function carPose(a, gt)               -- the ghost car at gt: x, y, z, rot, vel, rvel (in our frame now)
  local s = ghost.car.s
  local f = gt / CAR_DT + 1
  local i = math.max(1, math.min(math.floor(f), #s))
  local j, u = math.min(i + 1, #s), math.max(0, math.min(f - i, 1))
  local A, B = s[i], s[j]
  local function l(k) return A[k] + (B[k] - A[k]) * u end
  local x, y, z = a.toGame(l(1), l(2), l(3))
  if not x then return nil end
  local sg = (A[4] * B[4] + A[5] * B[5] + A[6] * B[6] + A[7] * B[7]) < 0 and -1 or 1
  local q = {}
  for k = 4, 7 do q[k - 3] = A[k] + (B[k] * sg - A[k]) * u end
  local qn = math.sqrt(q[1] ^ 2 + q[2] ^ 2 + q[3] ^ 2 + q[4] ^ 2)
  for k = 1, 4 do q[k] = q[k] / qn end
  local still = f >= #s                     -- (past its finish: parked)
  -- ponytail: rotation and velocity kept in the recording's frame (it turns ~0.01 deg a km off our origin)
  local vel = still and { 0, 0, 0 } or { l(8), l(9), l(10) }
  local rvel = still and { 0, 0, 0 } or { l(11), l(12), l(13) }
  return x, y, z, q, vel, rvel
end

local function carDespawn()
  if gc.spawned then pcall(g('MPVehicleGE').handle, 'd:' .. SID) end
  gc.spawned = false
end

local function carSpawn(x, y, z, rot)
  local st = g('settings')
  local v = { pid = FAKE, vid = 0, jbm = ghost.car.v.jbm, vcf = ghost.car.v.vcf, pos = { x, y, z }, rot = rot,
    pro = '0', ign = 3, abs = st.getValue('absBehavior') }
  local name = 'ghost ' .. tostring(ghost.by):gsub('[^%w_%- ]', '')
  -- spawn now: not into BeamMP's spawn queue (it waits for us to stand still), not swapped for a simple car
  local raw, get = rawget(st, 'getValue'), st.getValue
  rawset(st, 'getValue', function(k, ...)
    if k == 'enableSpawnQueue' or k == 'simplifyRemoteVehicles' then return false end
    return get(k, ...)
  end)
  local ok, err = pcall(g('MPVehicleGE').handle, 's:USER:' .. name .. ':' .. SID .. ':' .. jsonEncode(v))
  rawset(st, 'getValue', raw)
  if not ok then
    ghostMode = 'box'
    pushUi()
    return msg('BeamRace: the ghost car failed (' .. tostring(err) .. '), showing the box', 8)
  end
  gc.spawned, gc.ii, gc.ri, gc.lastGt, gc.flagT = true, 1, 1, -1, 0
end

local function carUpdate(a, p, gt, dtReal, parked)
  if not (ghost and ghost.car and ghostMode == 'car' and mpOk()) then return carDespawn() end
  if a.rebasing and a.rebasing() then return end
  local ma = package.loaded['beamngEarth/mpanchor']
  if ma and ma.own and ma.setRemote then           -- (the ghost player's world origin: ours, kept so)
    local la, lo = ma.own()
    if la and (not ma.knows(FAKE) or la ~= gc.la or lo ~= gc.lo) then
      ma.setRemote(FAKE, la, lo)
      gc.la, gc.lo = la, lo
    end
  end
  gc.sendT = gc.sendT - dtReal
  if gc.sendT > 0 then return end
  gc.sendT = CAR_SEND
  local x, y, z, rot, vel, rvel = carPose(a, gt)
  if not x then return end
  if parked then z, vel, rvel = z + CAR_PARK, { 0, 0, 0 }, { 0, 0, 0 } end   -- (BeamMP teleports it down at GO)
  if parked ~= gc.parked then gc.parked, gc.flagT = parked, 0 end
  g('positionGE').handle('p:' .. SID .. ':' .. jsonEncode({ pos = { x, y, z }, rot = rot, vel = vel, rvel = rvel,
    tim = clock + 10, ping = 0 }))
  if not gc.spawned then
    local px, py = a.toGame(p.lat, p.lon, p.alt or 0)
    if not parked and px and (x - px) ^ 2 + (y - py) ^ 2 < CAR_CLEAR ^ 2 then return end
    carSpawn(x, y, z, rot)
    if not gc.spawned then return end
  end
  local c = ghost.car
  if parked then gc.lastGt, gc.ii, gc.ri = -1, 1, 1 end   -- (its inputs from GO on)
  if gt < gc.lastGt then gc.ii, gc.ri = 1, 1 end   -- (played again from the start: from its first, full input state)
  gc.lastGt = gt
  while not parked and c.i[gc.ii] and c.i[gc.ii][1] <= gt do
    if next(c.i[gc.ii][2]) then g('MPInputsGE').handle('i:' .. SID .. ':' .. jsonEncode(c.i[gc.ii][2])) end
    gc.ii = gc.ii + 1
  end
  -- (the run's car was reset there: BeamMP's reset of a remote car, onto its pose right after, repaired)
  while not parked and ghost.rs and ghost.rs[gc.ri] and ghost.rs[gc.ri] <= gt do
    local rx, ry, rz, rq = carPose(a, ghost.rs[gc.ri] + CAR_DT)
    if rx then
      g('MPVehicleGE').handle('r:' .. SID .. ':' .. jsonEncode({ pos = { x = rx, y = ry, z = rz },
        rot = { x = rq[1], y = rq[2], z = rq[3], w = rq[4] } }))
    end
    gc.ri, gc.flagT = gc.ri + 1, 0                  -- (and its ghost flag again: the reset turns it off)
  end
  gc.flagT = gc.flagT - dtReal
  if gc.flagT <= 0 then                             -- (the ghost flag again now and then: a reset turns it off)
    gc.flagT = 1
    local mv = g('MPVehicleGE').getVehicleByServerID(SID)
    local id = mv and mv.gameVehicleID
    if id and id >= 0 then
      g('be'):queueObjectFastLua(id, 'obj:setGhostEnabled(true)')
      local o = g('getObjectByID') and g('getObjectByID')(id)
      if o and o.setMeshAlpha then o:setMeshAlpha(parked and 0 or GHOST_ALPHA, '') end
    end
  end
end

-- the start: lined up behind the start line, held till the countdown ----------------------------------------------------

local function freeze(on)
  local veh = g('getPlayerVehicle') and g('getPlayerVehicle')(0)
  if veh then veh:queueLuaCommand('controller.setFreeze(' .. (on and 1 or 0) .. ')') end
end
local function held() return state == 'loading' or state == 'countdown' end

-- our place: in a straight line from the start line towards the spawn point (hacky: a bend there puts cars off road)
local function gridSpot(pts, slot)
  local sp, st = pts[1], pts[2]
  local k = (GRID_FIRST + ((slot or 1) - 1) * GRID_GAP) / math.max(1, dist(sp[1], sp[2], st[1], st[2]))
  return st[1] + (sp[1] - st[1]) * k, st[2] + (sp[2] - st[2]) * k
end

local function place(a)                     -- (safeTeleport also resets and repairs)
  local sp, veh, q = g('spawn'), g('getPlayerVehicle') and g('getPlayerVehicle')(0), g('quatFromDir')
  local lat, lon = gridSpot(route.points, route.slot)
  local pose = a.pose()
  local x, y, z = a.toGame(lat, lon, pose and pose.alt or 0)
  local x1, y1 = a.toGame(route.points[1][1], route.points[1][2], 0)
  local x2, y2 = a.toGame(route.points[2][1], route.points[2][2], 0)
  if not (sp and veh and q and x and x1 and x2) then return false end
  z = a.groundHeight and a.groundHeight(x, y) or z
  local m = math.max(1e-6, math.sqrt((x2 - x1) ^ 2 + (y2 - y1) ^ 2))
  sp.safeTeleport(veh, vec3(x, y, z), q(vec3((x2 - x1) / m, (y2 - y1) / m, 0), vec3(0, 0, 1)))
  freeze(true)
  return true
end

-- the ground, roads and buildings there? (BeamNG.Earth's own load progress; trees and far land do not matter)
local function roadsLoaded()
  local progress = package.loaded['beamngEarth/loadprogress']
  if not (progress and progress.active()) then return true end
  local ok, done = pcall(function()
    local st = g('beamngEarth_core')._state()
    local lp = st.loadProgress
    local roads = lp and lp.anchorId == st.anchorId and lp.roads
    local queued = package.loaded['beamngEarth/roads'].queued()
    return roads and roads[1] >= roads[2] and (tonumber(queued) or 0) == 0
  end)
  return ok and done
end

local function go()
  freeze(false)
  state, t, nextCp, splits, samples, clockT, driven, prevP = 'running', 0, 3, {}, {}, 0, 0, nil
  carS, carI, carLast, carBad, bucket, resets = {}, { { 0, {} } }, nil, false, nil, {}
  passed = nil
  for k, v in pairs(inputs) do carI[1][2][k] = v end     -- (the inputs as they are: BeamMP sends only changes)
  carVeh = spawnInfo()
  send('brcProgress', { route = route.name, rev = route.rev, id = route.id, cp = 0, t = 0 })
  pushUi()
  flash('GO!')
  sound('Missions>Checkpoint')
end

-- loading: placed once the world is there; "ready" to the server once it stayed loaded; then its go (brcGo)
local function loadingText()
  if grid.sent then return 'Waiting for the others ...' end
  local ok, roads = pcall(function() return g('beamngEarth_core')._state().loadProgress.roads end)
  if ok and roads and roads[2] > 0 then
    return string.format('Loading ... roads & buildings %d/%d', math.min(roads[1], roads[2]), roads[2])
  end
  return 'Loading ...'
end

local function updateStart(a, dtReal)
  grid.hold = grid.hold - dtReal
  if grid.placed and grid.hold <= 0 then grid.hold = 0.25 freeze(true) end   -- (a reset lets go: hold again)
  if state == 'loading' then
    grid.wait = grid.wait + dtReal
    flash(loadingText(), 0.5, 2)
    local busy = not (a and a.ready()) or (a.rebasing and a.rebasing()) or grid.needTp
    if not busy and not grid.sent and not (g('getPlayerVehicle') and g('getPlayerVehicle')(0)) then
      grid.sent = true                      -- (no car, e.g. spectating: nothing to load for, nobody to hold)
      send('brcReady', { id = route.id })
    end
    if not busy and not grid.placed then
      if grid.wait > 0.2 then grid.placed = place(a) end
    elseif not busy then
      grid.settled = roadsLoaded() and grid.settled + dtReal or 0
      if grid.settled >= SETTLE and not grid.sent then
        grid.sent = true
        place(a)                            -- (again: onto the finished road)
        send('brcReady', { id = route.id })
      end
    end
    -- (the server's go is final: also with our car never placed, or a teleport that never said it was done)
    if grid.go then
      if not grid.sent and not busy then place(a) end   -- (the server waited long enough)
      state, grid.count, grid.n = 'countdown', COUNT, COUNT + 1
      banner = nil
      pushUi()
    end
  else
    grid.count = grid.count - dtReal
    local n = math.ceil(grid.count)
    if n <= 0 then return go() end
    if n < grid.n then grid.n = n flash(tostring(n)) sound('Main>Click_Tonal_01') end
  end
end

-- events from the server -----------------------------------------------------------------------------------------

local STOPS = 'stop 1 the spawn point, stop 2 the start line, more stops checkpoints, the destination the finish'
-- the road line of the route just saved, for the app's map: the GPS's route, cut to start line .. finish, once it passes
-- every stop in order (a map-stops route is planned to its next stop only: onSave has the whole one planned)
local lineJob = nil      -- { name, stops = { { lat, lon }... } from the start line, left (s), wait }
local LINE_MAX = 400     -- points (the server's)
local function segDist(a, b, p)          -- m from p to the segment a - b
  local bx, by = enu(a[1], a[2], b[1], b[2])
  local x, y = enu(a[1], a[2], p[1], p[2])
  local k = math.max(0, math.min(1, (x * bx + y * by) / math.max(bx * bx + by * by, 1e-9)))
  return math.sqrt((x - k * bx) ^ 2 + (y - k * by) ^ 2)
end
local function thin(pl, tol)             -- Douglas-Peucker: the points farther than tol m off the line kept
  local keep, todo = { [1] = true, [#pl] = true }, { { 1, #pl } }
  while #todo > 0 do
    local s = table.remove(todo)
    local far, at = tol, nil
    for i = s[1] + 1, s[2] - 1 do
      local d = segDist(pl[s[1]], pl[s[2]], pl[i])
      if d > far then far, at = d, i end
    end
    if at then keep[at] = true todo[#todo + 1], todo[#todo + 2] = { s[1], at }, { at, s[2] } end
  end
  local out = {}
  for i = 1, #pl do if keep[i] then out[#out + 1] = pl[i] end end
  return out
end
-- the part of pl through the stops in order, from the first to the last, or nil (by the segments: the GPS's line has a
-- point every 100 m or so on a straight, a stop may lie between two)
local function roadLine(pl, stops)
  local from, first = 2, nil
  for _, st in ipairs(stops) do
    local best, bd = nil, 60
    for k = from, #pl do
      local d = segDist(pl[k - 1], pl[k], st)
      if d < bd then best, bd = k, d elseif best and d > 120 then break end   -- (the first pass, not a later lap's)
    end
    if not best then return end
    from, first = best, first or best
  end
  local a, b = stops[1], stops[#stops]
  local cut = { { a[1], a[2] } }
  for k = first, from - 1 do cut[#cut + 1] = { pl[k][1], pl[k][2] } end
  cut[#cut + 1] = { b[1], b[2] }
  local tol, out = 4, nil
  repeat out, tol = thin(cut, tol), tol * 2 until #out <= LINE_MAX
  return out
end
local function lineStep(a, dtReal)
  local j = lineJob
  j.left, j.wait = j.left - dtReal, j.wait - dtReal
  if j.left <= 0 then lineJob = nil return end
  if j.wait > 0 then return end
  j.wait = 1
  local r = a and a.gpsRoute and a.gpsRoute()
  local line = r and r.points and roadLine(r.points, j.stops)
  if not line then return end
  lineJob = nil
  send('brcLine', { name = j.name, line = line, dist = r.dist })
end

local draft = nil        -- the route generated last: { points (STOPS), line, len }, while it is the GPS's
local function onSave(name)            -- a route from the GPS's stops (STOPS)
  local a = api()
  local gp = a and a.ready() and a.gps()
  if not a then return msg('BeamRace: BeamNG.Earth is not ready') end
  if not gp then return msg('BeamRace: plan the route on the BeamNG.Earth map first: ' .. STOPS, 10) end
  local pts, f = {}, draft and draft.points[#draft.points]
  if f and dist(gp.lat, gp.lon, f[1], f[2]) < 1 then
    pts = draft.points                 -- (the GPS drops a stop it passed: an A to B's spawn point, the car's place, at once)
  else
    for _, w in ipairs(gp.waypoints or {}) do pts[#pts + 1] = { w.lat, w.lon } end
    pts[#pts + 1] = { gp.lat, gp.lon }
  end
  if #pts < 3 then return msg('BeamRace: a route needs 3 stops at least: ' .. STOPS, 10) end
  local r = a.gpsRoute and a.gpsRoute()
  selected = name
  send('brcRoute', { name = name, points = pts, dist = not gp.queue and r and r.dist or nil })
  local stops, plan = {}, {}
  for i, p in ipairs(pts) do
    plan[i] = { lat = p[1], lon = p[2] }
    if i > 1 then stops[#stops + 1] = p end
  end
  if gp.queue then a.gpsSetRoute(plan) end
  lineJob = { name = name, stops = stops, left = 30, wait = 1 }
end

-- generated routes (the app's Generate tab): random stops round the car, planned by BeamNG.Earth's GPS (OSRM). A plan
-- is kept when its road is about the asked length, never runs over itself (a dead end driven out and back), a circuit
-- comes back through its start line the right way, and (main roads) it runs mostly on numbered roads; else the next
-- try, and after GEN_PLANS the closest one. A try plans rough stops in a random direction (again at the distance the
-- road's length asks for, up to GEN_RESCALE times: roads round a canyon are 3 times the straight line), then the
-- route's own stops on that road (STOPS: spawn point the car, start line, checkpoints, finish): the GPS route.
local GEN_PLANS = 16     -- plans per click (each a request to the routing service BeamNG.Earth uses: fair use)
local GEN_RESCALE = 2
local GEN_TOL = 0.2      -- the road may be this much longer or shorter than asked
local GEN_TWICE = 0.03   -- this share of the road may run beside another part of it (a junction, a hairpin)
local GEN_MAIN = 0.7     -- main roads: this share of the road numbered (a ref: B 27, SS38, US 180) (calibration knob)
local GEN_SPAWN = 80     -- m of road from the spawn point (the car; a circuit's loop) to the start line (grid for 8 cars)
local GEN_CPS = 8        -- checkpoints at most (the server takes 11 stops)
local GEN_WAIT = 20      -- s a plan may take
local gen = nil          -- under way: { km, loop, main, try, plans, again, brg, turn (circle right 1, left -1), scale, rough,
                         -- last (road length), t, lat, lon, hdg, best }

local function pushDraft(text)
  local gh = g('guihooks')
  if not gh then return end
  local pts = draft and draft.points or {}
  gh.trigger('BeamRaceDraft', { busy = gen ~= nil, text = text, line = draft and draft.line,
    stops = { unpack(pts, 2) }, dist = draft and draft.len, cps = math.max(0, #pts - 3) })
end
local function lengths(pl)
  local cum = { 0 }
  for i = 2, #pl do cum[i] = cum[i - 1] + dist(pl[i - 1][1], pl[i - 1][2], pl[i][1], pl[i][2]) end
  return cum
end
local function pointAt(pl, cum, s)
  for i = 2, #pl do
    if cum[i] >= s then
      local k = (s - cum[i - 1]) / math.max(cum[i] - cum[i - 1], 1e-9)
      return { pl[i - 1][1] + k * (pl[i][1] - pl[i - 1][1]), pl[i - 1][2] + k * (pl[i][2] - pl[i - 1][2]) }
    end
  end
  return { pl[#pl][1], pl[#pl][2] }
end
local function offset(lat, lon, brg, m)   -- m away toward brg (degrees from north)
  local b = math.rad(brg)
  return { lat = lat + m * math.cos(b) / 111320, lon = lon + m * math.sin(b) / (111320 * math.cos(math.rad(lat))) }
end
local function genStops(pl, o)            -- the route's stops along a rough plan's road
  local cum = lengths(pl)
  local L = cum[#cum]
  -- a circuit from a side street comes back the way it went out: its spawn point and start line where the loop begins
  -- (else its finish was crossed the wrong way)
  local at = 0
  while o.loop and at < L / 4 do
    local p, q = pointAt(pl, cum, at), pointAt(pl, cum, L - at)
    if dist(p[1], p[2], q[1], q[2]) > 20 then break end
    at = at + 10
  end
  local len = L - 2 * at - GEN_SPAWN      -- (start line .. the loop's end, or the destination)
  if len < GEN_SPAWN * 3 then return end
  local st, n = pointAt(pl, cum, at + GEN_SPAWN), math.max(2, math.min(GEN_CPS, math.floor(o.km)))
  local pts = { pointAt(pl, cum, at), st }
  for k = 1, n do pts[#pts + 1] = pointAt(pl, cum, at + GEN_SPAWN + k * len / (n + 1)) end
  pts[#pts + 1] = o.loop and { st[1], st[2] } or { pl[#pl][1], pl[#pl][2] }
  return pts
end
-- how far a plan is off (0: it fits) and why, for its road line start .. finish and the GPS route r (steps: main roads)
local function genCheck(line, r, o)
  local cum = lengths(line)
  local L = cum[#cum]
  local off = math.abs(L / (o.km * 1000) - 1)
  -- over itself: the road sampled every 25 m, a sample within 20 m of one over 300 m of road away (a circuit's
  -- start and finish excepted)
  local C, cells, smp, twice = 25, {}, {}, 0
  for s = 0, L, C do
    local p = pointAt(line, cum, s)
    local x, y = enu(line[1][1], line[1][2], p[1], p[2])
    local key = math.floor(x / C) .. ',' .. math.floor(y / C)
    smp[#smp + 1] = { x, y, s }
    cells[key] = cells[key] or {}
    table.insert(cells[key], smp[#smp])
  end
  for _, q in ipairs(smp) do
    local cx, cy, hit = math.floor(q[1] / C), math.floor(q[2] / C), false
    for dx = -1, 1 do
      for dy = -1, 1 do
        for _, w in ipairs(cells[(cx + dx) .. ',' .. (cy + dy)] or {}) do
          local lo, hi = math.min(q[3], w[3]), math.max(q[3], w[3])
          if hi - lo > 300 and not (o.loop and lo < 300 and hi > L - 300)
            and (w[1] - q[1]) ^ 2 + (w[2] - q[2]) ^ 2 < 400 then hit = true end
        end
      end
    end
    if hit then twice = twice + 1 end
  end
  twice = twice / #smp
  local wrong = false                     -- (a circuit: through its start line the way it left it)
  if o.loop then
    local a, b = pointAt(line, cum, 50), pointAt(line, cum, L - 50)
    local x1, y1 = enu(line[1][1], line[1][2], a[1], a[2])
    local x2, y2 = enu(b[1], b[2], line[#line][1], line[#line][2])
    wrong = x1 * x2 + y1 * y2 <= 0
  end
  local main, on, all = 1, 0, 0           -- (an older BeamNG.Earth gives no steps: not checked)
  if o.main and type(r.steps) == 'table' then
    for _, st in ipairs(r.steps) do
      local d = tonumber(st.distance) or 0
      all = all + d
      if type(st.ref) == 'string' and st.ref ~= '' then on = on + d end
    end
    main = all > 0 and on / all or 0
  end
  local score = math.max(0, off - GEN_TOL) + math.max(0, twice - GEN_TWICE) * 5 + (wrong and 1 or 0)
    + math.max(0, GEN_MAIN - main)
  local why = off > GEN_TOL and string.format('%.1f km', L / 1000) or twice > GEN_TWICE and 'runs over itself'
    or wrong and 'comes back the wrong way' or main < GEN_MAIN and 'too few main roads' or nil
  return score, why, L
end
M._gen = { check = genCheck, stops = genStops }   -- (test.lua)

local function genPlan(a, pts)
  gen.t, gen.plans = 0, gen.plans + 1
  a.gpsSetRoute(pts)                      -- (refused: no route comes, the next try)
end
local function genTry(a, again)           -- rough stops from the car: a new random direction, or again farther / nearer
  local o, m = gen, gen.km * 1000 * gen.scale
  o.rough, o.again = true, again and o.again + 1 or 0
  if not again then
    o.try = o.try + 1
    -- (ahead: a destination behind turned the car round first; a circuit's circle to the left or right)
    o.brg = o.hdg + (o.loop and math.random(-30, 30) or math.random(-100, 100))
    o.turn = math.random() < 0.5 and -1 or 1
  end
  local pts
  if o.loop then         -- (round a circle the car is on, facing along it: back to the car from behind, not through its start)
    local r = m / 1.3 / (2 * math.pi)
    local c = offset(o.lat, o.lon, o.brg + 90 * o.turn, r)
    pts = {}
    for k = 1, 3 do pts[k] = offset(c.lat, c.lon, o.brg - 90 * o.turn + 90 * k * o.turn, r) end
    pts[4] = { lat = o.lat, lon = o.lon }
  else
    pts = { offset(o.lat, o.lon, o.brg, m / 1.3) }
  end
  pushDraft('try ' .. o.try)
  genPlan(a, pts)
end
local function genDone(a, text)
  local best, last, tries = gen.best, gen.points, gen.try
  gen = nil
  if best then
    draft = best
    if best.points ~= last then a.gpsSetRoute(best.points) end      -- (an earlier try's: planned again)
    if best.why then text = 'the closest of ' .. tries .. ' tries (' .. best.why .. ')' end
  end
  pushDraft(text)
end
local function genStep(a, dtReal)
  gen.t = gen.t + dtReal
  if gen.t < 1 then return end            -- (the GPS plans at its next update)
  local r = a.gpsRoute and a.gpsRoute()
  if not (r and type(r.points) == 'table' and #r.points > 1 and tonumber(r.dist)) then
    local gp = a.gps()
    if gp and gp.planning and gen.t < GEN_WAIT then return end
    if gen.plans >= GEN_PLANS then return genDone(a, 'no road route here') end
    return genTry(a)
  end
  if gen.rough then
    local off, same = math.abs(r.dist / (gen.km * 1000) - 1), math.abs(r.dist - (gen.last or -1)) < 50
    gen.scale, gen.last = math.max(0.1, math.min(3, gen.scale * gen.km * 1000 / r.dist)), r.dist
    local pts = off <= GEN_TOL and genStops(r.points, gen)
    if not pts then
      if gen.plans >= GEN_PLANS then return genDone(a, 'none of that length here: try another length or place') end
      -- (the same road length again: the stops snapped to the same roads, farther or nearer)
      return genTry(a, off > GEN_TOL and gen.again < GEN_RESCALE and not same)
    end
    gen.rough, gen.points = false, pts
    return genPlan(a, pts)
  end
  local stops = { unpack(gen.points, 2) }
  local line = roadLine(r.points, stops)
  if line then
    local score, why, len = genCheck(line, r, gen)
    if not gen.best or score < gen.best.score then
      gen.best = { points = gen.points, line = line, len = len, score = score, why = why }
    end
    if score == 0 then return genDone(a, nil) end
  end
  if gen.plans >= GEN_PLANS then return genDone(a, not gen.best and 'no road route here' or nil) end
  genTry(a)
end
local function planStep(a, dtReal)       -- (one name for onUpdate: it is at Lua's 60 upvalues)
  if lineJob then lineStep(a, dtReal) end
  if gen and a then genStep(a, dtReal) end
end
generate = function(o)
  local a = api()
  local p = a and a.ready() and a.pose()
  if gen then return end
  if held() or state == 'running' or replay then return pushDraft('not during a race or replay') end
  if not (p and p.heading) then return pushDraft('BeamNG.Earth is not ready (in a car)') end
  local km = math.max(1, math.min(300, tonumber(o.km) or 10))
  gen = { km = km, loop = o.loop == true, main = o.main == true, try = 0, plans = 0, scale = 1, lat = p.lat, lon = p.lon,
    hdg = p.heading }
  draft = nil
  genTry(a)
end

local function onLoad(data)
  local d = jsonDecode(data)
  if type(d) ~= 'table' or type(d.points) ~= 'table' or #d.points < 3 then return end
  endTail()
  endReplay(true)
  carDespawn()
  route, state, ghost, ghostIn, face, faceT = d, 'loading', nil, nil, nil, nil
  if gen then gen = nil pushDraft('stopped: a race started') end   -- (the race's stops are the GPS's now)
  grid = { wait = 0, settled = 0, hold = 0 }
  selected, finished = d.name, nil
  local pts = d.points
  -- (the finish line across the way from the last stop before it, till the GPS's planned road says better: tuneFinish)
  d.gStart, tuneT = gate(pts[2], pts[1]), 0
  d.gFin = finishGate(pts, d.gps, d.gStart)
  d.gCp = {}                                         -- (across the way from the point before)
  for i = 3, #pts - 1 do d.gCp[i] = gate(pts[i], pts[i - 1]) end
  if type(d.ghost) == 'table' then ghostIn = { meta = d.ghost, parts = {}, got = 0 } end
  setGps()
  local a = api()
  if a then
    local p, lat, lon = a.ready() and a.pose(), gridSpot(d.points, d.slot)
    if not p or dist(p.lat, p.lon, lat, lon) > FAR then
      local ok, why = a.teleport(lat, lon, 'BeamRace ' .. d.name)
      grid.needTp = ok and true
      if not ok then msg('BeamRace: teleport: ' .. tostring(why)) end
    end
  end
  pushUi()
  pushClock()
end

local function onGo(data)
  local d = jsonDecode(data)
  if type(d) == 'table' and route and d.id == route.id and state == 'loading' then grid.go = true end
end

-- a record run to replay: there first (our grid place), then driven (ours) or watched (the driver's car), updateReplay
local function onReplay(data)
  local d = jsonDecode(data)
  if type(d) ~= 'table' or type(d.points) ~= 'table' or #d.points < 2 or type(d.ghost) ~= 'table' then return end
  if held() or state == 'running' then return end
  endReplay(true)
  replay = { name = d.name, drive = d.drive, driver = d.driver, all = d.all, phase = 'load', wait = 0, t = 0,
    gStart = gate(d.points[2], d.points[1]) }
  replay.gFin = finishGate(d.points, d.gps, replay.gStart)
  ghostIn = { meta = d.ghost, parts = {}, got = 0, replay = true }
  local a = api()
  local lat, lon = gridSpot(d.points, d.slot)
  local ok, why = a and a.teleport(lat, lon, 'BeamRace replay ' .. tostring(d.name))
  if a and not ok then msg('BeamRace: teleport: ' .. tostring(why)) end
  msg('BeamRace: replay of ' .. tostring(d.name) .. ' (' .. tostring(d.ghost.by) .. ')' .. (d.drive and '' or ', watching'))
  pushUi()
end

local function onGhost(data)
  local d = jsonDecode(data)
  if not (ghostIn and type(d) == 'table' and type(d.d) == 'string') or ghostIn.parts[d.i] then return end
  ghostIn.parts[d.i], ghostIn.got = d.d, ghostIn.got + 1
  if ghostIn.got < ghostIn.meta.n then return end
  local all = jsonDecode(table.concat(ghostIn.parts))
  local meta, forReplay = ghostIn.meta, ghostIn.replay
  ghostIn = nil
  if type(all) ~= 'table' or type(all.d) ~= 'string' then return end
  local rs = {}
  for _, v in ipairs(type(all.rs) == 'table' and all.rs or {}) do if type(v) == 'number' then rs[#rs + 1] = v end end
  table.sort(rs)
  local s = {}
  for a, b, c, e in all.d:gmatch('([^,;]+),([^,;]+),([^,;]+),([^,;]+)') do
    s[#s + 1] = { tonumber(a), tonumber(b), tonumber(c), tonumber(e) }
  end
  if #s < 2 then return end
  if forReplay then
    if replay then
      local c = parseCar(all.car)
      replay.s, replay.car, replay.rs, replay.ri = s, c and c.v, rs, 1
    end
  else
    ghost = { by = meta.by, t = meta.t, splits = meta.splits, s = s, car = parseCar(all.car), rs = rs }
  end
end

local function onStop()
  endTail()
  endReplay(true)
  carDespawn()
  if held() then freeze(false) end
  route, state, ghost, ghostIn, banner = nil, 'idle', nil, nil, nil
  local a = api()
  if a then a.gpsClear() end
  pushUi()
  msg('BeamRace: race over')
end

local function onGhostToggle()
  ghostMode = MODES[ghostMode]
  pushUi()
  msg('BeamRace: ghost ' .. ghostMode)
end

local function onState(data)
  local d = jsonDecode(data)
  if type(d) ~= 'table' then return end
  server = d
  selected = selected or (d.race and d.race.name)      -- (joined while a race is on)
  local there = false
  for _, r in ipairs(d.routes or {}) do there = there or r.name == selected end
  if not there then selected = nil end                 -- (deleted, by anyone)
  pushUi()
end

local function onInfo(data)
  local d, gh = jsonDecode(data), g('guihooks')
  if gh and type(d) == 'table' then gh.trigger('BeamRaceInfo', d) end
end

local function register()
  local add = g('AddEventHandler')
  if not add then return end
  registered = true
  add('brcSave', onSave, 'beamrace')
  add('brcLoad', onLoad, 'beamrace')
  add('brcGhost', onGhost, 'beamrace')
  add('brcGo', onGo, 'beamrace')
  add('brcStop', onStop, 'beamrace')
  add('brcGhostToggle', onGhostToggle, 'beamrace')
  add('brcState', onState, 'beamrace')
  add('brcReplay', onReplay, 'beamrace')
  add('brcInfo', onInfo, 'beamrace')
  add('brcExport', onExport, 'beamrace')
  send('brcCmd', { c = 'hello' })
end

-- the run ----------------------------------------------------------------------------------------------------------

local function progress(cp, time) send('brcProgress', { route = route.name, rev = route.rev, id = route.id, cp = cp, t = time }) end

local function vsGhost(i, time)           -- s to the ghost at split i, and whose it is
  local s = ghost and ghost.splits and ghost.splits[i]
  if s then return time - s, ghost.by end
end

local function finish()
  send('brcResult', { route = route.name, rev = route.rev, id = route.id, t = t, splits = splits, dist = driven })
  -- the ghost goes up only when this run makes the scoreboard (the server keeps only those runs'): now, for a start
  -- right away, and again with the run past the finish (TAIL)
  if not route.cut or t < route.cut then
    tail = { route = route.name, rev = route.rev, t = t }
    sendGhost(tail)
  end
  flash('Finish! ' .. fmt(t), 4, 4, vsGhost(#splits, t))
  sound('Missions>Checkpoint')
  state, finished, lasts[route.name] = 'done', t, { rev = route.rev, t = t }
  local a = api()
  if a then a.gpsClear() end     -- (the route again would only have the GPS ask for a U-turn)
  pushUi()
  pushClock()
end

local function drawGhost(a, gt)
  local s = ghost.s
  local f = gt / GHOST_DT + 1
  local i = math.max(1, math.min(math.floor(f), #s))
  local j, u = math.min(i + 1, #s), math.max(0, math.min(f - i, 1))
  local A, B = s[i], s[j]
  local dh = (B[4] - A[4] + 540) % 360 - 180
  -- ponytail: heading taken as the game frame's (true north turns ~1 deg per 50 km off the origin), fine for a ghost
  local h = math.rad(A[4] + dh * u)
  local x, y, z = a.toGame(A[1] + (B[1] - A[1]) * u, A[2] + (B[2] - A[2]) * u, A[3] + (B[3] - A[3]) * u)
  if not x then return end
  local dx, dy = math.sin(h) * 2.2, math.cos(h) * 2.2
  z = z + GHOST_Z
  pcall(debugDrawer.drawSquarePrism, debugDrawer, vec3(x - dx, y - dy, z), vec3(x + dx, y + dy, z),
    Point2F(1.4, 1.9), Point2F(1.4, 1.9), ColorF(0.3, 0.8, 1, 0.4))
  pcall(debugDrawer.drawTextAdvanced, debugDrawer, vec3(x, y, z + 1.4), String('ghost ' .. tostring(ghost.by)),
    ColorF(1, 1, 1, 1), true, false, ColorI(0, 0, 0, 160))
end

-- a gate: feather flags at both roadsides (scenery: no collision) or a see-through box, and its name over the road
local flags = {}         -- key -> { obj, x, y, z, seen }
local function dropFlags(all)          -- those not drawn this frame, or all
  for key, f in pairs(flags) do
    if all or not f.seen then f.obj:delete() flags[key] = nil else f.seen = false end
  end
end
local function placeFlag(key, x, y, z, dx, dy)
  local create, quat = g('createObject'), g('quatFromDir')
  if not (create and quat) then return end
  local f = flags[key]
  if not f then
    local o = create('TSStatic')
    o:setField('shapeName', 0, FLAG)
    o:setField('collisionType', 0, 'None')
    o:setField('decalType', 0, 'None')
    o.canSave = false
    o:setScale(vec3(FLAG_SCALE, FLAG_SCALE, FLAG_SCALE))
    o:registerObject('')
    f = { obj = o }
    flags[key] = f
  end
  f.seen = true
  if f.x and math.abs(f.x - x) + math.abs(f.y - y) + math.abs(f.z - z) < 0.1 then return end   -- (ground loaded, a rebase)
  f.x, f.y, f.z = x, y, z
  local q = quat(vec3(dx, dy, 0), vec3(0, 0, 1))
  f.obj:setPosRot(x, y, z, q.x, q.y, q.z, q.w)
end
local function roadHalf(x, y, z)       -- m: half the road's width there
  local m = g('map')
  local n, _, d = nil, nil, nil
  if m and m.findClosestRoad then n, _, d = m.findClosestRoad(vec3(x, y, z)) end
  local node = n and d < 10 and m.getMap().nodes[n]
  return node and node.radius + 0.5 or FLAG_OFF
end
local function drawGate(a, gt, label, p, pairsN)
  local x, y = a.toGame(gt[1], gt[2], 0)
  if not x then return end
  local function ground(px, py) return (a.groundHeight and a.groundHeight(px, py)) or p.z or 0 end
  local z, ux, uy = ground(x, y), gt[3], gt[4]
  -- ponytail: east / north taken as the game frame's (as drawGhost), the line turns ~1 deg per 50 km off the origin
  if not useFlags then
    local dx, dy = ux * 0.5, uy * 0.5
    local k = GATE_COLOR[label == 'finish' and 'finish' or pairsN and 'start' or 'cp']
    pcall(debugDrawer.drawSquarePrism, debugDrawer, vec3(x - dx, y - dy, z + GATE_H / 2), vec3(x + dx, y + dy, z + GATE_H / 2),
      Point2F(GATE_H, GATE_W), Point2F(GATE_H, GATE_W), ColorF(k[1], k[2], k[3], k[4]))
  end
  local half = useFlags and roadHalf(x, y, z)
  for i = 1, useFlags and (pairsN or 1) or 0 do
    local along = (i - ((pairsN or 1) + 1) / 2) * 2
    for _, side in ipairs({ -1, 1 }) do
      local fx, fy = x + ux * along - uy * half * side, y + uy * along + ux * half * side
      placeFlag(string.format('%s %.6f %.6f %d %d', label, gt[1], gt[2], i, side), fx, fy, ground(fx, fy), ux, uy)
    end
  end
  pcall(debugDrawer.drawTextAdvanced, debugDrawer, vec3(x, y, z + 5), String(label:upper()),
    ColorF(1, 1, 1, 1), true, false, ColorI(0, 0, 0, 160))
end

local function drawGates(a, gs, gf, p)     -- (a loop's one line: one gate)
  drawGate(a, gs, gs == gf and 'start / finish' or 'start', p, 3)
  if gf ~= gs then drawGate(a, gf, 'finish', p, 3) end
end

-- the finish line across the road the GPS planned into it (gpsSetRoute plans the whole route at once), once it has
local function tuneFinish(a)
  local r = a.gpsRoute and a.gpsRoute()
  local rp, f = r and r.points, route.points[#route.points]
  if not (rp and #rp > 1) or dist(rp[#rp][1], rp[#rp][2], f[1], f[2]) > 30 then return end   -- (not planned yet)
  for i = #rp - 1, 1, -1 do
    if dist(rp[i][1], rp[i][2], rp[#rp][1], rp[#rp][2]) >= 15 then route.gFin = gate(f, rp[i]) break end
  end
  route.tuned = true
end

-- after a teleport to a spawn point: the car turned to face the start line
local function follow(a, from, reset)      -- our car along the replayed run from `from` s on (script AI, real physics)
  local path = {}
  for i, s in ipairs(replay.s) do
    local x, y, z = a.toGame(s[1], s[2], s[3])
    path[i] = { x = x, y = y, z = z, t = (i - 1) * GHOST_DT }
  end
  carLua(string.format('ai.startFollowing(%s, %s, 1, %q)', g('serialize')(path), from, reset and 'alwaysReset' or 'never'))
end

local function repairAt(a, tr)            -- (the replayed run's car was reset there: ours too, onto its pose right after)
  local s = replay.s[math.min(#replay.s, math.floor(tr / GHOST_DT) + 2)]
  local sp, veh, q = g('spawn'), g('getPlayerVehicle') and g('getPlayerVehicle')(0), g('quatFromDir')
  local x, y, z = a.toGame(s[1], s[2], s[3])
  if not (sp and veh and q and x) then return end
  local h = math.rad(s[4])                  -- (safeTeleport resets the car: repaired)
  pcall(sp.safeTeleport, veh, vec3(x, y, z), q(vec3(math.sin(h), math.cos(h), 0), vec3(0, 0, 1)))
end

local function watched(name)               -- the driver's car, once it is near (BeamNG.Earth keeps far cars away)
  local mv = g('MPVehicleGE')
  for _, v in pairs(mv and mv.getVehicles and mv.getVehicles() or {}) do
    if v.ownerName == name and not v.isLocal and (v.gameVehicleID or -1) >= 0 then return v.gameVehicleID end
  end
end

local function updateReplay(a, p, dt)
  local r = replay
  if r.all then                             -- (for everyone: all cars but the driven one pass-through, the parked
    r.ghostT = (r.ghostT or 0) - dt         --  watchers' cars in its way; again now and then, a reset clears it)
    local mv = g('MPVehicleGE')
    if r.ghostT <= 0 and mv and mv.getVehicles then
      r.ghostT, r.ghosted = 1, r.ghosted or {}
      for sid, v in pairs(mv.getVehicles()) do
        local id = v.gameVehicleID or -1
        if sid ~= SID and v.ownerName ~= r.driver and id >= 0 then
          g('be'):queueObjectFastLua(id, 'obj:setGhostEnabled(true)')
          r.ghosted[id] = true
        end
      end
    end
  end
  if r.phase == 'drive' then r.t = r.t + dt end     -- (script AI drives on, a BeamNG.Earth rebase or not)
  if not (a and a.ready() and p) or (a.rebasing and a.rebasing()) then
    r.rebased = r.rebased or r.phase == 'drive'
    return
  end
  drawGates(a, r.gStart, r.gFin, p)         -- (its start and finish lines, as in a race)
  if r.phase == 'load' then                 -- (there, its roads loaded, the run received)
    r.wait = roadsLoaded() and (r.s or not r.drive) and r.wait + dt or 0
    if r.wait < SETTLE then return end
    if r.drive and r.car and not r.mine then   -- (the record's car for ours, ours kept to come back to)
      local veh, ext = g('getPlayerVehicle')(0), g('extensions')
      local ok, cfg = pcall(function() return g('serialize')(ext.core_vehicle_manager.getVehicleData(veh:getID()).config) end)
      if veh and ok then
        r.mine = { model = veh:getJBeamFilename(), config = cfg }
        swapCar(r.car.jbm, g('serialize')(r.car.vcf))
        r.wait = 0                              -- (and it settled)
        return
      end
    end
    r.phase = r.drive and 'drive' or 'watch'
    if r.drive then follow(a, 0, true) end  -- (alwaysReset: script AI sets the car on the run's start)
  elseif r.phase == 'drive' then
    if r.rebased then r.rebased = false follow(a, r.t, false) end   -- (BeamNG.Earth moved the world: anew from now)
    while r.rs and r.rs[r.ri] and r.rs[r.ri] <= r.t do     -- (a crash there was reset: so is our car, then on)
      repairAt(a, r.rs[r.ri])
      r.ri = r.ri + 1
      follow(a, r.t, false)
    end
    if r.t > #r.s * GHOST_DT + 1 then endReplay() end
  elseif not r.out then                     -- (in the driver's car, again when it is spawned anew: its car swapped)
    local id, cur = watched(r.driver), g('be'):getPlayerVehicleID(0)
    if id and id == r.watching and cur ~= id then   -- (BeamMP switched us out: 'skip other players' vehicles' set)
      r.out = true
      return msg('BeamRace: BeamMP\'s "skip other players\' vehicles" keeps you out of ' .. tostring(r.driver) .. '\'s car', 8)
    end
    local o = id and id ~= cur and g('getObjectByID') and g('getObjectByID')(id)
    if o then r.own, r.watching = r.own or cur, id g('be'):enterVehicle(0, o) end
  end
end

local function faceStart(a, p)
  local f = face
  face = nil
  local sp, veh, q = g('spawn'), g('getPlayerVehicle') and g('getPlayerVehicle')(0), g('quatFromDir')
  local x1, y1 = a.toGame(f.s[1], f.s[2], 0)
  local x2, y2 = a.toGame(f.e[1], f.e[2], 0)
  if not (sp and veh and q and x1 and x2) or dist(p.lat, p.lon, f.s[1], f.s[2]) > 60 then return end
  local m = math.sqrt((x2 - x1) ^ 2 + (y2 - y1) ^ 2)
  if m < 1 then return end
  pcall(sp.safeTeleport, veh, veh:getPosition(), q(vec3((x2 - x1) / m, (y2 - y1) / m, 0)), nil, nil, nil, nil, false)
end

function M.onUpdate(dtReal, dtSim)
  if not registered then register() end
  hookBeamMP()
  clock = clock + dtSim
  local a = api()
  planStep(a, dtReal)
  local p = a and a.ready() and a.pose()
  if not (p and p.camera) then drawBanner(dtReal) end
  if faceT then
    faceT = faceT - dtReal
    if faceT <= 0 and p then faceT = nil faceStart(a, p) end
  end
  if held() then updateStart(a, dtReal) end
  if replay then updateReplay(a, p, dtSim) end
  if state == 'idle' and not replay then dropFlags(true) end
  if state == 'idle' or not p or p.camera then
    if replay and p then dropFlags() end
    return
  end
  local p0 = prevP or p
  prevP = p
  local pts = route.points

  if not route.tuned then
    tuneT = tuneT - dtReal
    if tuneT <= 0 then tuneT = 1 tuneFinish(a) end
  end

  if state == 'running' or state == 'done' then t = t + dtSim end    -- (done too: the ghost drives on past its finish)
  if state == 'running' or tail then
    while #samples * GHOST_DT <= t and #samples <= GHOST_MAX do     -- (a hitch: repeat the pose, the ghost keeps time)
      samples[#samples + 1] = string.format('%.6f,%.6f,%.1f,%d', p.lat, p.lon, p.alt or 0, math.floor(p.heading or 0))
    end
    while #carS * CAR_DT <= t and #carS <= CAR_MAX do carSample(a, p) end
  end
  if tail and t - tail.t >= TAIL then endTail() end
  if state == 'running' then
    driven = driven + dist(p0.lat, p0.lon, p.lat, p.lon)
    if nextCp == #pts then
      if crossed(route.gFin, p0, p) then
        splits[#splits + 1] = t
        return finish()
      end
    elseif dist(p.lat, p.lon, pts[nextCp][1], pts[nextCp][2]) <= R then
      splits[#splits + 1] = t
      flash(string.format('CP %d/%d  %s', nextCp - 2, #pts - 3, fmt(t)), 2, 3, vsGhost(#splits, t))
      sound('Missions>Checkpoint')
      progress(#splits, t)
      passed = nextCp
      nextCp = nextCp + 1
      if #pts - 1 > GPS_STOPS and (nextCp - 2) % (GPS_STOPS / 2) == 0 then setGps() end   -- (the window moved on)
    end
    clockT = clockT - dtReal
    if clockT <= 0 then
      clockT = 0.1
      msg(title(route.name) .. '  ' .. fmt(t), 1, 'beamraceClock')
      pushClock()
    end
  end

  if a.rebasing and a.rebasing() then return end
  drawGates(a, route.gStart, route.gFin, p)
  local gt = passed and route.gCp[passed]
  if gt then
    local x, y = enu(gt[1], gt[2], p.lat, p.lon)
    if x * gt[3] + y * gt[4] > 10 or dist(p.lat, p.lon, gt[1], gt[2]) > 2 * R then passed = nil
    else drawGate(a, gt, 'CP ' .. (passed - 2), p) end
  end
  if state ~= 'done' then                           -- (the next checkpoints: from the first till GO)
    local nx = state == 'running' and nextCp or 3
    for i = nx, math.min(nx + CP_AHEAD - 1, #route.points - 1) do drawGate(a, route.gCp[i], 'CP ' .. (i - 2), p) end
  end
  local gt = (state == 'running' or state == 'done') and t or 0
  if ghost then carUpdate(a, p, gt, dtReal, held()) end            -- (held: parked over the grid, see CAR_PARK)
  if ghost and (ghostMode == 'box' or ghostMode == 'car' and (not gc.spawned or gc.parked)) then drawGhost(a, gt) end
  dropFlags()
end

function M.onVehicleResetted(id)          -- (our car reset during a run: R, recovery, after a crash)
  if (state == 'running' or tail) and isMine(id) then resets[#resets + 1] = math.floor(t * 100) / 100 end
end

function M.onBeamNGEarthTeleported()
  endTail()
  if replay and replay.phase ~= 'load' then endReplay() end   -- (a teleport of our own ends it)
  prevP = nil                                       -- (no line crossed between where we were and where we are)
  if face then faceT = 1 end                        -- (a second for BeamNG.Earth to set the car down)
  if grid.needTp then grid.needTp, grid.wait = false, -0.8 end
  if route and state ~= 'done' then setGps() end
  if state == 'running' then
    state = 'done'
    progress(-1, 0)
    pushUi()
    pushClock()
    msg('BeamRace: run cancelled (teleport)')
  end
end

function M.onExtensionUnloaded()
  dropFlags(true)
  endReplay(true)
  carDespawn()
  if held() then freeze(false) end
end

return M
