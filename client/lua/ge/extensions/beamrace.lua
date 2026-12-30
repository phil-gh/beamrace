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
local SPAWN_R = 20       -- m: "at the spawn point" (stop there to be ready)
local STOP_V = 1         -- m/s: stopped
local GATE_W = 24        -- m: the start / finish line's width (a crossing counts within it)
local GATE_H = 4         -- m: the drawn gate's height
local GATE_COLOR = { start = { 0.2, 1, 0.3, 0.2 }, finish = { 1, 0.25, 0.2, 0.2 } }   -- (80 % transparent)
local GHOST_ALPHA = 0.5  -- the ghost car's mesh alpha
local GHOST_DT = 0.2     -- s between box-ghost samples
local GHOST_MAX = 9000   -- samples (30 min); a longer run is still timed, without a ghost
local GHOST_Z = 0.75     -- m: the ghost box's centre over the recorded position (calibration knob)
local CAR_DT = 0.1       -- s between real-car samples
local CAR_MAX = 18000    -- samples (30 min)
local CAR_SEND = 1 / 30  -- s between position packets to the ghost car (BeamMP sends 50 a second)
local CAR_CLEAR = 15     -- m: the ghost car spawns only this far from us (it is solid until its ghost flag is on)
local FAKE = 250         -- the ghost car's BeamMP player id (the server's start at 0)
local SID = FAKE .. '-0'
local CHUNK = 16000      -- bytes of ghost data per message (BeamNG.Earth itself sends 24 KB ones)
local MODES = { car = 'box', box = 'off', off = 'car' }

-- a route's points: spawn point, start line, checkpoints..., finish line
local route              -- { name, rev, points = { { lat, lon }... }, best, gStart, gFin (gates, below) }
local state = 'idle'     -- idle | armed (waiting: ready once stopped at the spawn point) | running
local ready, warned, t, nextCp, splits, samples, clockT = false, false, 0, 3, {}, {}, 0
local driven, prevP = 0, nil   -- m driven this run (the GPS knows a map-stops route only to the next stop); last pose
local face, faceT, tuneT = nil, nil, 0   -- teleport to a spawn point: then turn to the start line; finish-line tuning
local ghost, ghostIn = nil, nil   -- ghost: { by, t, splits, s = { { lat, lon, alt, hdg }... }, car }
local ghostMode = 'car'
local registered = false
local server = {}        -- the server's last brcState: { routes, race }
local clock = 0          -- s of sim time (the ghost car's packet clock)
-- real-car recording: BeamMP's latest position packet of our car, our inputs, the run's samples
local lastPkt, inputs, bucket = nil, {}, nil
local carS, carI, carVeh, carLast, carBad = {}, {}, nil, nil, false
-- the ghost car now
local gc = { spawned = false, sendT = 0, flagT = 0, ii = 1, lastGt = -1 }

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
local function crossed(gt, p0, p)
  local x0, y0 = enu(gt[1], gt[2], p0.lat, p0.lon)
  local x1, y1 = enu(gt[1], gt[2], p.lat, p.lon)
  return x0 * gt[3] + y0 * gt[4] < 0 and x1 * gt[3] + y1 * gt[4] >= 0 and math.abs(y1 * gt[3] - x1 * gt[4]) <= GATE_W / 2
end

-- the UI app ---------------------------------------------------------------------------------------------------------

local function pushUi()
  local gh = g('guihooks')
  if not gh then return end
  local cfg = g('MPConfig')
  gh.trigger('BeamRaceState', { routes = server.routes or {}, race = server.race, mode = ghostMode,
    me = cfg and cfg.getNickname and cfg.getNickname() or '', state = state, ready = ready, route = route and route.name })
end
local function pushClock()
  local gh = g('guihooks')
  if gh then
    gh.trigger('BeamRaceClock', { t = t, cp = #splits, n = route and #route.points - 2 or 0, state = state, ready = ready })
  end
end

-- the app's buttons: refresh, ghost (cycle car / box / off), teleport NAME, save NAME, start NAME, delete NAME, stop
function M.ui(cmd, arg)
  if cmd == 'refresh' then
    pushUi()
    send('brcCmd', { c = 'state' })
  elseif cmd == 'ghost' then
    ghostMode = MODES[ghostMode]
    pushUi()
  elseif cmd == 'teleport' then             -- to the route's spawn point, then facing its start line (onUpdate)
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

local function setGps()
  local a = api()
  if not (a and route) then return end
  local pts, n = {}, #route.points
  for i, p in ipairs(route.points) do
    pts[i] = { lat = p[1], lon = p[2],
      name = i == 1 and 'Spawn' or i == 2 and 'Start' or i == n and 'Finish' or ('CP ' .. (i - 2)) }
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
    if state == 'running' then bucket = bucket or {} bucket[k] = v end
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
  gc.spawned, gc.ii, gc.lastGt, gc.flagT = true, 1, -1, 0
end

local function carUpdate(a, p, gt, dtReal)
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
  g('positionGE').handle('p:' .. SID .. ':' .. jsonEncode({ pos = { x, y, z }, rot = rot, vel = vel, rvel = rvel,
    tim = clock + 10, ping = 0 }))
  if not gc.spawned then
    local px, py = a.toGame(p.lat, p.lon, p.alt or 0)
    if px and (x - px) ^ 2 + (y - py) ^ 2 < CAR_CLEAR ^ 2 then return end
    carSpawn(x, y, z, rot)
    if not gc.spawned then return end
  end
  local c = ghost.car
  if gt < gc.lastGt then gc.ii = 1 end              -- (played again from the start: from its first, full input state)
  gc.lastGt = gt
  while c.i[gc.ii] and c.i[gc.ii][1] <= gt do
    if next(c.i[gc.ii][2]) then g('MPInputsGE').handle('i:' .. SID .. ':' .. jsonEncode(c.i[gc.ii][2])) end
    gc.ii = gc.ii + 1
  end
  gc.flagT = gc.flagT - dtReal
  if gc.flagT <= 0 then                             -- (the ghost flag again now and then: a reset turns it off)
    gc.flagT = 1
    local mv = g('MPVehicleGE').getVehicleByServerID(SID)
    local id = mv and mv.gameVehicleID
    if id and id >= 0 then
      g('be'):queueObjectFastLua(id, 'obj:setGhostEnabled(true)')
      local o = g('getObjectByID') and g('getObjectByID')(id)
      if o and o.setMeshAlpha then o:setMeshAlpha(GHOST_ALPHA, '') end
    end
  end
end

-- events from the server -----------------------------------------------------------------------------------------

local STOPS = 'stop 1 the spawn point, stop 2 the start line, more stops checkpoints, the destination the finish'
local function onSave(name)            -- a route from the GPS's stops (STOPS)
  local a = api()
  local gp = a and a.ready() and a.gps()
  if not a then return msg('BeamRace: BeamNG.Earth is not ready') end
  if not gp then return msg('BeamRace: plan the route on the BeamNG.Earth map first: ' .. STOPS, 10) end
  local pts = {}
  for _, w in ipairs(gp.waypoints or {}) do pts[#pts + 1] = { w.lat, w.lon } end
  pts[#pts + 1] = { gp.lat, gp.lon }
  if #pts < 3 then return msg('BeamRace: a route needs 3 stops at least: ' .. STOPS, 10) end
  local r = a.gpsRoute and a.gpsRoute()
  send('brcRoute', { name = name, points = pts, dist = not gp.queue and r and r.dist or nil })
end

local function onLoad(data)
  local d = jsonDecode(data)
  if type(d) ~= 'table' or type(d.points) ~= 'table' or #d.points < 3 then return end
  carDespawn()
  route, state, ready, warned, ghost, ghostIn = d, 'armed', false, false, nil, nil
  local pts = d.points
  -- (the finish line across the way from the last stop before it, till the GPS's planned road says better: tuneFinish)
  d.gStart, d.gFin, tuneT = gate(pts[2], pts[1]), gate(pts[#pts], pts[#pts - 1]), 0
  if type(d.ghost) == 'table' then ghostIn = { meta = d.ghost, parts = {}, got = 0 } end
  setGps()
  pushUi()
  msg('BeamRace: ' .. d.name .. ' loaded: to its spawn point (GPS, or Teleport in the BeamRace app), stop, go. '
    .. 'The clock starts at the start line.', 10)
end

local function onGhost(data)
  local d = jsonDecode(data)
  if not (ghostIn and type(d) == 'table' and type(d.d) == 'string') or ghostIn.parts[d.i] then return end
  ghostIn.parts[d.i], ghostIn.got = d.d, ghostIn.got + 1
  if ghostIn.got < ghostIn.meta.n then return end
  local all = jsonDecode(table.concat(ghostIn.parts))
  local meta = ghostIn.meta
  ghostIn = nil
  if type(all) ~= 'table' or type(all.d) ~= 'string' then return end
  local s = {}
  for a, b, c, e in all.d:gmatch('([^,;]+),([^,;]+),([^,;]+),([^,;]+)') do
    s[#s + 1] = { tonumber(a), tonumber(b), tonumber(c), tonumber(e) }
  end
  if #s > 1 then ghost = { by = meta.by, t = meta.t, splits = meta.splits, s = s, car = parseCar(all.car) } end
end

local function onStop()
  carDespawn()
  route, state, ghost, ghostIn = nil, 'idle', nil, nil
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
  if type(d) == 'table' then server = d pushUi() end
end

local function register()
  local add = g('AddEventHandler')
  if not add then return end
  registered = true
  add('brcSave', onSave, 'beamrace')
  add('brcLoad', onLoad, 'beamrace')
  add('brcGhost', onGhost, 'beamrace')
  add('brcStop', onStop, 'beamrace')
  add('brcGhostToggle', onGhostToggle, 'beamrace')
  add('brcState', onState, 'beamrace')
  send('brcCmd', { c = 'hello' })
end

-- the run ----------------------------------------------------------------------------------------------------------

local function progress(cp, time) send('brcProgress', { route = route.name, rev = route.rev, cp = cp, t = time }) end

local function vsGhost(i, time)
  local s = ghost and ghost.splits and ghost.splits[i]
  return s and (' (' .. delta(time - s) .. ' vs ' .. ghost.by .. ')') or ''
end

local function finish()
  -- the ghost goes up only when this run beats the best we were given (the server keeps only a record's)
  if not route.best or t < route.best then
    local car = not carBad and carVeh and #carS > 1 and #carS <= CAR_MAX
      and { v = carVeh, p = table.concat(carS, ';'), i = carI } or nil
    local box = #samples <= GHOST_MAX and table.concat(samples, ';') or nil
    local data = box and jsonEncode({ d = box, car = car })
    local id, n = nil, 0
    if data then
      id, n = tostring(os.time()) .. '-' .. tostring(math.random(1000000)), math.ceil(#data / CHUNK)
      for i = 1, n do send('brcGhost', { id = id, i = i, n = n, d = data:sub((i - 1) * CHUNK + 1, i * CHUNK) }) end
    end
    send('brcResult', { route = route.name, rev = route.rev, t = t, splits = splits, ghost = id, n = n, dist = driven })
    route.best = t
  else
    send('brcResult', { route = route.name, rev = route.rev, t = t, splits = splits, n = 0, dist = driven })
  end
  msg('Finish! ' .. fmt(t) .. vsGhost(#splits, t) .. '  (again: back to the spawn point)', 10)
  state, ready, warned = 'armed', false, false
  setGps()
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

local function drawGate(a, gt, label, p)
  local x, y = a.toGame(gt[1], gt[2], 0)
  if not x then return end
  local z = (a.groundHeight and a.groundHeight(x, y)) or p.z or 0
  -- ponytail: east / north taken as the game frame's (as drawGhost), the line turns ~1 deg per 50 km off the origin
  local dx, dy, c = gt[3] * 0.5, gt[4] * 0.5, GATE_COLOR[label]
  z = z + GATE_H / 2
  pcall(debugDrawer.drawSquarePrism, debugDrawer, vec3(x - dx, y - dy, z), vec3(x + dx, y + dy, z),
    Point2F(GATE_H, GATE_W), Point2F(GATE_H, GATE_W), ColorF(c[1], c[2], c[3], c[4]))
  pcall(debugDrawer.drawTextAdvanced, debugDrawer, vec3(x, y, z + GATE_H / 2 + 0.5), String(label:upper()),
    ColorF(1, 1, 1, 1), true, false, ColorI(0, 0, 0, 160))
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
  local p = a and a.ready() and a.pose()
  if faceT then
    faceT = faceT - dtReal
    if faceT <= 0 and p then faceT = nil faceStart(a, p) end
  end
  if state == 'idle' or not p or p.camera then return end
  local p0 = prevP or p
  prevP = p
  local pts = route.points

  if not route.tuned then
    tuneT = tuneT - dtReal
    if tuneT <= 0 then tuneT = 1 tuneFinish(a) end
  end

  if state == 'armed' then
    -- ready: stopped at the spawn point (no running starts), till too far from it
    local ds = dist(p.lat, p.lon, pts[1][1], pts[1][2])
    if ds <= SPAWN_R and (p.speed or 0) < STOP_V then
      if not ready then ready, warned = true, false msg('BeamRace: ready, the clock starts at the start line', 5) pushClock() pushUi() end
    elseif ready and ds > dist(pts[1][1], pts[1][2], pts[2][1], pts[2][2]) + R then
      ready = false
      msg('BeamRace: too far from the spawn point: back there and stop')
      pushClock()
      pushUi()
    end
    if crossed(route.gStart, p0, p) then
      if ready then
        state, t, nextCp, splits, samples, clockT = 'running', 0, 3, {}, {}, 0
        driven, ready = 0, false
        carS, carI, carLast, carBad, bucket = {}, { { 0, {} } }, nil, false, nil
        for k, v in pairs(inputs) do carI[1][2][k] = v end     -- (the inputs as they are: BeamMP sends only changes)
        carVeh = spawnInfo()
        progress(0, 0)
        pushUi()
        msg('Go!', 2)
      elseif not warned then
        warned = true
        msg('BeamRace: not timed: stop at the spawn point first (or Teleport in the BeamRace app)', 6)
      end
    end
  end

  if state == 'running' then
    t = t + dtSim
    driven = driven + dist(p0.lat, p0.lon, p.lat, p.lon)
    while #samples * GHOST_DT <= t and #samples <= GHOST_MAX do     -- (a hitch: repeat the pose, the ghost keeps time)
      samples[#samples + 1] = string.format('%.6f,%.6f,%.1f,%d', p.lat, p.lon, p.alt or 0, math.floor(p.heading or 0))
    end
    while #carS * CAR_DT <= t and #carS <= CAR_MAX do carSample(a, p) end
    if nextCp == #pts then
      if crossed(route.gFin, p0, p) then
        splits[#splits + 1] = t
        return finish()
      end
    elseif dist(p.lat, p.lon, pts[nextCp][1], pts[nextCp][2]) <= R then
      splits[#splits + 1] = t
      msg(string.format('CP %d/%d  %s%s', nextCp - 2, #pts - 3, fmt(t), vsGhost(#splits, t)), 5)
      progress(#splits, t)
      nextCp = nextCp + 1
    end
    clockT = clockT - dtReal
    if clockT <= 0 then
      clockT = 0.1
      msg(route.name .. '  ' .. fmt(t), 1, 'beamraceClock')
      pushClock()
    end
  end

  if a.rebasing and a.rebasing() then return end
  drawGate(a, route.gStart, 'start', p)
  drawGate(a, route.gFin, 'finish', p)
  local gt = state == 'running' and t or 0
  if ghost then carUpdate(a, p, gt, dtReal) end
  if ghost and (ghostMode == 'box' or ghostMode == 'car' and not gc.spawned) then drawGhost(a, gt) end
end

function M.onBeamNGEarthTeleported()
  prevP = nil                                       -- (no line crossed between where we were and where we are)
  if face then faceT = 1 end                        -- (a second for BeamNG.Earth to set the car down)
  if route then setGps() end
  if state == 'running' then
    state = 'armed'
    progress(-1, 0)
    pushUi()
    pushClock()
    msg('BeamRace: run cancelled (teleport)')
  end
end

function M.onExtensionUnloaded() carDespawn() end

return M
