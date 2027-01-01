-- Offline check: the real server plugin and two copies of the client mod, wired through fake BeamMP events, a fake
-- BeamMP client (its vehicle / position / input entry points) and a fake beamngEarth_api, race a loop route.
-- Run: ./test.sh  (LuaJIT; it works in a temp dir)
local SRC = arg[1]
package.path = arg[2] .. '/?.lua;' .. package.path      -- BeamNG's own pure-Lua JSON decoder (lua/common/ljson.lua)
local ljson = require('ljson')

local function enc(v)
  local t = type(v)
  if t == 'string' then
    return '"' .. v:gsub('[%c"\\]', function(c)
      if c == '\n' then return '\\n' elseif c == '\r' then return '\\r' end      -- (ljson reads no \u escapes)
      return (c == '"' or c == '\\') and '\\' .. c or string.format('\\u%04x', c:byte())
    end) .. '"'
  end
  if t == 'number' then return string.format('%.14g', v) end
  if t == 'boolean' then return tostring(v) end
  if t ~= 'table' then return 'null' end
  local out = {}
  if next(v) == nil or v[1] ~= nil then
    for i = 1, #v do out[i] = enc(v[i]) end
    return '[' .. table.concat(out, ',') .. ']'
  end
  for k, x in pairs(v) do out[#out + 1] = enc(tostring(k)) .. ':' .. enc(x) end
  return '{' .. table.concat(out, ',') .. '}'
end
jsonEncode, jsonDecode = enc, ljson.decode
Util = { JsonEncode = enc, JsonDecode = ljson.decode }
local function mkdirp(d)                -- (Windows's cmd too: its mkdir makes the parents, wants backslashes)
  if package.config:sub(1, 1) == '\\' then os.execute('mkdir "' .. d:gsub('/', '\\') .. '" 2>nul')
  else os.execute('mkdir -p "' .. d .. '"') end
end
FS = { CreateDirectory = mkdirp }

local fails = 0
local function check(cond, what) print((cond and 'ok   ' or 'FAIL ') .. what) if not cond then fails = fails + 1 end end
local function readJson(path)      -- (closed at once: on Windows the server cannot replace a file still open)
  local f = io.open(path)
  local t = f:read('*a')
  f:close()
  return jsonDecode(t)
end
local function routes() return readJson('Resources/Server/BeamRace/data.json').routes end

-- the fake BeamMP server
local events, chats, clients = {}, {}, {}
MP = {
  RegisterEvent = function(e, fn) events[e] = fn end,
  GetPlayerName = function(pid) return clients[pid].name end,
  SendChatMessage = function(pid, m)
    for id, c in pairs(clients) do if pid == -1 or pid == id then c.chat[#c.chat + 1] = m end end
    chats[#chats + 1] = m
  end,
  GetPlayers = function()
    local t = {}
    for id, c in pairs(clients) do t[id] = c.name end
    return t
  end,
  CreateEventTimer = function() end,
  TriggerClientEvent = function(pid, e, data)
    for id, c in pairs(clients) do
      if (pid == -1 or pid == id) and c.handlers[e] then c.handlers[e](data) end
    end
  end,
}
local function serverEvent(e, ...) return _G[events[e]](...) end
local realTime, later = os.time, 0                   -- (the server's 30 s, without waiting them)
os.time = function() return realTime() + later end
-- a route saved by the version before spawn points (no v): listed, not raced
mkdirp('Resources/Server/BeamRace')
local f = io.open('Resources/Server/BeamRace/data.json', 'w')
f:write(enc({ routes = { old1 = { by = 'X', rev = 1, times = { X = { t = 9 } }, best = { by = 'X', t = 9 }, points = { { 50.85, 7.22 }, { 50.86, 7.22 } } } } }))   -- (times from before the standing start: dropped)
f:close()
-- a route shipped with the plugin (presets.json): a closed circuit the GPS cannot route (gps = false)
local RING = { { 50.8490, 7.2300 }, { 50.8492, 7.2300 }, { 50.8510, 7.2300 }, { 50.8510, 7.2330 }, { 50.8470, 7.2330 },
  { 50.8470, 7.2300 }, { 50.8492, 7.2300 } }
f = io.open('Resources/Server/BeamRace/presets.json', 'w')
local LONG = {}                                     -- (14 points: past the GPS's 11)
for i = 1, 14 do LONG[i] = { 50.80 + i * 0.001, 7.20 } end
f:write(enc({ routes = { ['ring-x'] = { points = RING, dist = 1500, gps = false }, ['Bad Name!'] = { points = RING },
  ['long-x'] = { points = LONG, gps = false, kind = 'scenic' }, ['long-gps'] = { points = LONG } } }))
f:close()
dofile(SRC .. '/server/main.lua')

-- (the game's mime: base64)
local ABC = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
local function b64(s)
  local out = {}
  for i = 1, #s, 3 do
    local a, b, c = s:byte(i, i + 2)
    local n = a * 65536 + (b or 0) * 256 + (c or 0)
    for k = 0, 3 do
      local v = math.floor(n / 64 ^ (3 - k)) % 64
      out[#out + 1] = (k > (c and 3 or b and 2 or 1)) and '=' or ABC:sub(v + 1, v + 1)
    end
  end
  return table.concat(out)
end
local function unb64(s)
  local out, n, bits = {}, 0, 0
  for ch in s:gmatch('[%w+/]') do
    n, bits = n * 64 + ABC:find(ch, 1, true) - 1, bits + 6
    if bits >= 8 then
      bits = bits - 8
      out[#out + 1] = string.char(math.floor(n / 2 ^ bits))
      n = n % 2 ^ bits
    end
  end
  return table.concat(out)
end

-- a fake player: its own copy of the client mod, of beamngEarth_api and of BeamMP's client side
local function newClient(pid, name, lat, lon)
  local c = { pid = pid, name = name, lat = lat, lon = lon, hdg = 0, speed = 0, handlers = {}, chat = {}, msgs = {},
    labels = {}, pos = {}, inp = {}, veh = {}, fast = {}, ui = {}, tps = {}, vlua = {}, entered = {}, swaps = {}, fastTo = {} }
  c.api = {
    version = function() return 1 end, ready = function() return true end, rebasing = function() return false end,
    pose = function() return { lat = c.lat, lon = c.lon, alt = 100, heading = c.hdg, speed = c.speed } end,
    teleport = function(la, lo) c.lat, c.lon, c.speed, c.teleported = la, lo, 0, true return true end,
    gps = function() return c.gpsState end,
    gpsRoute = function() return c.gpsState and { dist = 2000, points = c.road } end,
    gpsSetRoute = function(pts)
      c.gpsSet = pts
      local w = {}                                 -- (as BeamNG.Earth's routeStops: { lat, lon } or { lat = , lon = })
      for i = 1, #pts do w[i] = { lat = pts[i].lat or pts[i][1], lon = pts[i].lon or pts[i][2] } end
      local f = table.remove(w)
      c.gpsState = { lat = f.lat, lon = f.lon, waypoints = w }
      return true
    end,
    gpsClear = function() c.gpsState, c.gpsSet = nil, nil end,
    toGame = function(la, lo, h) return (lo - 7.22) * 70000, (la - 50.85) * 111000, h end,
    toGeo = function(x, y, z) return y / 111000 + 50.85, x / 70000 + 7.22, z end,
  }
  local env = setmetatable({}, { __index = _G })
  env._G = env
  env.beamngEarth_api = c.api
  env.ui_message = function(m) c.msgs[#c.msgs + 1] = m end
  c.banners, c.sounds = {}, {}                -- the big text mid screen, as drawn
  local function draw(s) if c.banners[#c.banners] ~= s then c.banners[#c.banners + 1] = s end end
  env.ui_imgui = setmetatable({
    GetMainViewport = function() return { Pos = { x = 0, y = 0 }, Size = { x = 1920, y = 1080 } } end,
    ImVec2 = function() end, ImVec4 = function(r) return r end,
    TextUnformatted = draw,
    TextColored = function(red, s) draw((red == 1 and 'red ' or 'green ') .. s) end,
  }, { __index = function(_, k) return k:find('^Cond') or k:find('^WindowFlags') and 0 or function() end end })
  env.bit = { bor = function() return 0 end }
  env.Engine = { Audio = { playOnce = function(_, s) c.sounds[#c.sounds + 1] = s end } }
  env.TriggerServerEvent = function(e, data) serverEvent(e, pid, data) end
  env.AddEventHandler = function(e, fn) c.handlers[e] = fn end
  c.flags = {}                                -- the gates' flag objects alive
  env.createObject = function()
    local o = { setField = function() end, setScale = function() end, setPosRot = function() end }
    function o:registerObject() c.flags[self] = true end
    function o:delete() c.flags[self] = nil end
    return o
  end
  env.debugDrawer = {
    drawTextAdvanced = function(_, _, label) c.labels[label] = (c.labels[label] or 0) + 1 end }
  env.vec3 = function(x, y, z) return { x, y, z } end
  env.Point2F, env.ColorF, env.ColorI, env.String = env.vec3, env.vec3, env.vec3, tostring
  env.guihooks = { trigger = function(n, d) c.ui[n] = d end }
  env.mime = { b64 = b64, unb64 = unb64 }
  env.ui_imgui.SetClipboardText = function(s) c.clip = s end
  env.ui_imgui.GetClipboardText = function() return c.clip end
  -- BeamMP's client, as far as the ghost car uses it
  env.be = { getPlayerVehicleID = function() return c.inVeh or 1 end,
    queueObjectFastLua = function(_, id, s) c.fast[#c.fast + 1], c.fastTo[#c.fastTo + 1] = s, id end,
    enterVehicle = function(_, _, o) c.entered[#c.entered + 1], c.inVeh = o.id, o.id end }
  env.serialize = enc
  env.positionGE = { handle = function(raw) c.pos[#c.pos + 1] = raw end, sendVehiclePosRot = function() end }
  env.MPInputsGE = { handle = function(raw) c.inp[#c.inp + 1] = raw end, sendInputs = function() end }
  env.MPVehicleGE = {
    handle = function(raw)
      c.veh[#c.veh + 1] = raw
      c.spawned = raw:sub(1, 1) == 's'
      if c.spawned then c.queueAtSpawn = env.settings.getValue('enableSpawnQueue') end
    end,
    getVehicleByServerID = function() return c.spawned and { gameVehicleID = 99 } or nil end,
    getVehicles = function() return c.others or {} end,
  }
  env.settings = { getValue = function(k) return k == 'enableSpawnQueue' end }
  env.MPHelpers = { simplifyVehConfig = function(x) return x end, getColorsFromVehObj = function() return { 1 } end }
  env.MPCoreNetwork = { isMPSession = function() return true end }
  env.MPConfig = { getNickname = function() return name end }
  env.getPlayerVehicle = function()
    return { getID = function() return 1 end, getJBeamFilename = function() return 'pickup' end,
      getPosition = function() return 'here' end,
      queueLuaCommand = function(_, s)
        c.vlua[#c.vlua + 1] = s
        if s:find('^controller.setFreeze') then c.frozen = s == 'controller.setFreeze(1)' end
      end }
  end
  env.spawn = { safeTeleport = function(veh, pos, rot, _, _, _, _, reset)
    c.tps[#c.tps + 1] = { pos, rot, reset }
    if type(pos) == 'table' then c.lat, c.lon, c.speed = pos[2] / 111000 + 50.85, pos[1] / 70000 + 7.22, 0 end
  end }
  env.quatFromDir = function(d) return d end
  env.getObjectByID = function(id) return { id = id, setMeshAlpha = function(_, al, mesh) c.alpha = { id, al, mesh } end } end
  env.core_vehicles = { replaceVehicle = function(m) c.swaps[#c.swaps + 1] = m end }
  env.extensions = { core_vehicle_manager = { getVehicleData = function() return { config = { parts = { a = 'b' } } } end } }
  env.deepcopy = function(x) return x end
  local chunk = assert(loadfile(SRC .. '/client/lua/ge/extensions/beamrace.lua'))
  setfenv(chunk, env)
  c.M = chunk()
  env.beamrace = c.M
  c.env = env
  function c:say(text) return serverEvent('onChatMessage', pid, name, text) end
  function c:drive(path, speed)        -- along { {lat, lon}... } at speed m/s, 30 frames a second, BeamMP sending
    local dt = 1 / 30
    for k = 2, #path do
      local la0, lo0, la1, lo1 = path[k - 1][1], path[k - 1][2], path[k][1], path[k][2]
      local m = math.sqrt(((la1 - la0) * 111000) ^ 2 + ((lo1 - lo0) * 70000) ^ 2)
      local steps = math.max(1, math.floor(m / (speed * dt)))
      c.speed = speed
      for s = 1, steps do
        c.lat, c.lon = la0 + (la1 - la0) * s / steps, lo0 + (lo1 - lo0) * s / steps
        local x, y = c.api.toGame(c.lat, c.lon)
        env.positionGE.sendVehiclePosRot(enc({ pos = { x, y, 100 }, rot = { 0, 0, 0, 1 }, vel = { 0, speed, 0 },
          rvel = { 0, 0, 0 }, tim = 0, ping = 0 }), 1)
        if s % 10 == 0 then env.MPInputsGE.sendInputs(enc({ t = 0.5 + s % 20 / 100 }), 1) end
        c.M.onUpdate(dt, dt)
      end
    end
  end
  function c:stop()                     -- stand still a moment
    c.speed = 0
    for _ = 1, 5 do c.M.onUpdate(1 / 30, 1 / 30) end
  end
  clients[pid] = c
  c.M.onUpdate(0, 0)                      -- registers its BeamMP handlers (and says hello to the server)
  return c
end

local A, B = { 50.85, 7.22 }, { 50.859, 7.22 }      -- B ~1 km north of A
local S = { A[1] - 20 / 111000, A[2] }              -- the spawn point: 20 m south of the start line at A
local alice = newClient(0, 'Alice', A[1], A[2])
local friend = newClient(1, 'Friend', A[1] + 0.001, A[2])
local function last(c) return c.chat[#c.chat] or '' end
local function lastMsg(c) return c.msgs[#c.msgs] or '' end
local function uiState(c) return c.ui.BeamRaceState or {} end
local function gpsStops(stops)                       -- the map's stops: waypoints, the last one the destination
  local w = {}
  for i = 1, #stops - 1 do w[i] = { lat = stops[i][1], lon = stops[i][2] } end
  return { lat = stops[#stops][1], lon = stops[#stops][2], waypoints = w, queue = true }
end

-- an old route (no spawn point): listed as old, not raced
local old1
for _, r in ipairs(uiState(alice).routes) do if r.name == 'old1' then old1 = r end end
check(old1 and old1.old == true, 'an old route shows as old')
alice:say('/race old1')
check(last(alice):find('save it again'), 'an old route is not raced: ' .. last(alice))

-- save a loop from Alice's GPS stops: spawn S, start line A, checkpoint B, finish A
alice.gpsState = gpsStops({ A, B })
alice:say('/race save short')
check(lastMsg(alice):find('3 stops at least'), 'two stops are not a route')
alice.gpsState = gpsStops({ { A[1] - 0.003, A[2] }, A, B, A })
alice:say('/race save far')
check(last(alice):find('spawn point %(stop 1%) must be'), 'a spawn point far from the start line is refused')
alice.gpsState = gpsStops({ S, A, B, A })
check(alice:say('/race save Loop-1') == 1, 'a /race command is kept out of the chat')
local r = routes()['loop-1']
check(r and r.v == 2 and #r.points == 4 and r.by == 'Alice', 'route saved: spawn, start, B, finish')
check(last(friend):find('new route: loop%-1 %(1 checkpoints'), 'everyone hears of the new route: ' .. last(friend))
local ur = (uiState(friend).routes or {})[1]
for _, x in ipairs(uiState(friend).routes or {}) do if x.name == 'loop-1' then ur = x end end
check(ur and ur.name == 'loop-1' and math.abs(ur.spawn[1] - S[1]) < 1e-9 and math.abs(ur.start[1] - A[1]) < 1e-9, 'the route in Friend\'s UI app, with its spawn')
check(alice:say('hello') == nil, 'plain chat passes through')
alice:say('/race save ../etc')
check(last(alice):find('a name of'), 'a path is refused')
alice:say('/race save COM1')
check(last(alice):find('a name of'), 'a bad name is refused')

-- times from before the standing start are dropped, the routes kept
check(routes().old1 and not next(routes().old1.times) and not routes().old1.best, 'old times dropped, the route kept')

local function frames(list, seconds)
  for _ = 1, math.floor(seconds * 30) do
    for _, c in ipairs(list) do
      if c.teleported then c.teleported = false c.M.onBeamNGEarthTeleported({}) end
      local x, y = c.api.toGame(c.lat, c.lon)          -- (BeamMP sends positions standing still too)
      c.env.positionGE.sendVehiclePosRot(enc({ pos = { x, y, 100 }, rot = { 0, 0, 0, 1 }, vel = { 0, 0, 0 },
        rvel = { 0, 0, 0 }, tim = 0, ping = 0 }), 1)
      c.M.onUpdate(1 / 30, 1 / 30)
    end
  end
end
local function launch(list)                          -- till GO, not a frame longer (the clock runs from there)
  for _ = 1, 600 do
    local all = true
    for _, c in ipairs(list) do all = all and uiState(c).state == 'running' end
    if all then return end
    frames(list, 1 / 30)
  end
end
local function running(c) return uiState(c).state == 'running' end
local function shown(c, pattern)                     -- was that drawn mid screen?
  for _, s in ipairs(c.banners) do if s:find(pattern) then return s end end
end
local function back(c) return (A[1] - c.lat) * 111000 end      -- m behind the start line

-- Alice starts a race: everyone is lined up and held; the countdown once all have loaded
friend.lat = A[1] + 0.01                                       -- (far off: BeamNG.Earth loads the start first)
alice.M.ui('start', 'loop-1')
check(friend.teleported, 'a far player is teleported by BeamNG.Earth first')
check(alice.gpsSet and #alice.gpsSet == 3 and alice.gpsSet[1].name == 'Start' and alice.gpsSet[2].name == 'CP 1'
  and alice.gpsSet[3].name == 'Finish', 'GPS set from the start line on')
check(uiState(friend).race and uiState(friend).race.name == 'loop-1', 'the race in Friend\'s UI app')
check(uiState(friend).selected == 'loop-1', 'a start selects its route for everyone')
frames({ alice }, 4)
check(alice.frozen and uiState(alice).state == 'loading', 'held, waiting for Friend')
check(shown(alice, '^Loading') and alice.banners[#alice.banners] == 'Waiting for the others ...',
  'mid screen: loading, then waiting for the others')
frames({ alice, friend }, 4)
check(uiState(alice).state == 'countdown' and uiState(friend).state == 'countdown' and alice.frozen and friend.frozen,
  'all loaded: countdown, both held')
launch({ alice, friend })
check(running(alice) and running(friend) and not alice.frozen and not friend.frozen, 'GO: both let go')
frames({ alice, friend }, 0.1)
check(table.concat(alice.banners, '|'):find('3|2|1|GO!$') and #alice.sounds == 4, 'mid screen: 3 2 1 GO, with sounds')
local b1, b2 = back(alice), back(friend)
check(math.abs(math.min(b1, b2) - 5) < 0.05 and math.abs(math.max(b1, b2) - 13) < 0.05,
  string.format('lined up 5 and 13 m behind the line: %.1f, %.1f', b1, b2))
local tp = alice.tps[#alice.tps]
check(math.abs(tp[2][1]) < 1e-6 and math.abs(tp[2][2] - 1) < 1e-6 and tp[3] == nil, 'facing the start line, reset')
check((alice.labels.START or 0) > 0 and (alice.labels.FINISH or 0) > 0, 'start and finish lines drawn')

-- the order is drawn anew each time
local first = {}
for _ = 1, 30 do
  alice.M.ui('start', 'loop-1')
  launch({ alice, friend })
  first[back(alice) < back(friend) and 'alice' or 'friend'] = true
end
check(first.alice and first.friend, 'the grid order is random')

-- Alice drives (8 m/s): the clock ran from GO
alice.M.ui('start', 'loop-1')
launch({ alice, friend })
local expect = (2000 + back(alice)) / 8
local M200 = { A[1] + 200 / 111000, A[2] }            -- 200 m on: there her car is reset (a crash, say)
local tReset = (200 + back(alice)) / 8
alice:drive({ { alice.lat, alice.lon }, A, M200 }, 8)
alice.M.onVehicleResetted(1)
alice.M.onVehicleResetted(5)                          -- (another car's reset: not hers)
alice:drive({ M200, B, A, { A[1] - 0.0002, A[2] } }, 8)
local t1 = routes()['loop-1'].times.Alice
check(t1 and math.abs(t1.t - expect) < 0.5, string.format('Alice timed from GO: %.2f s (~%.1f)', t1 and t1.t or -1, expect))
check(last(friend):find('Alice: loop%-1 in 4:1%d%.%d+ %(new record!%)'), 'record announced to everyone: ' .. last(friend))
local g = readJson('Resources/Server/BeamRace/ghosts/loop-1.1.json')
check(math.abs(routes()['loop-1'].dist - 2000) < 20, string.format('route distance from the run: %.0f m', routes()['loop-1'].dist))
check(g and g.by == 'Alice' and #g.d > 1000, string.format('box ghost stored (%d bytes)', g and #g.d or 0))
check(g.car and g.car.v.jbm == 'pickup' and #g.car.p > 16000 and #g.car.i > 10,
  string.format('car ghost stored (%d bytes of samples, %d input changes)', g.car and #g.car.p or 0, g.car and #g.car.i or 0))
check(g.rs and #g.rs == 1 and math.abs(g.rs[1] - tReset) < 0.5,
  string.format('her car\'s reset stored with the ghost: %.2f s in (~%.1f)', g.rs and g.rs[1] or -1, tReset))

-- the run past the finish: recorded on TAIL s (the ghost drives on, or crashes), then the ghost again, longer
local function count(s) return select(2, s:gsub(';', '')) + 1 end
local n0, b0 = count(g.car.p), count(g.d)
alice:drive({ { alice.lat, alice.lon }, { A[1] - 0.002, A[2] } }, 8)   -- (~200 m on: 25 s)
frames({ alice }, 6)
local g2 = readJson('Resources/Server/BeamRace/ghosts/loop-1.1.json')
check(g2.t == t1.t and count(g2.car.p) - n0 >= 290 and count(g2.d) - b0 >= 145,
  string.format('the ghost again, 30 s past the finish: +%d car samples, +%d box', count(g2.car.p) - n0, count(g2.d) - b0))
check(tonumber(g2.d:match('([%d%.%-]+),[^;]*$')) < A[1] - 0.0015, 'its tail drives on past the finish line')
serverEvent('brcGhost', 1, enc({ id = 'x', i = 1, n = 1, route = 'loop-1', rev = routes()['loop-1'].rev, t = t1.t,
  d = enc({ d = '1,2,3,4;5,6,7,8' }) }))
check(#readJson('Resources/Server/BeamRace/ghosts/loop-1.1.json').d == #g2.d, 'a ghost not of a scoreboard run of theirs: not kept')
local st = uiState(friend).race.standings
check(st[1] and st[1].name == 'Alice' and st[1].best > 250, 'standings: Alice finished')
check(uiState(alice).last and uiState(alice).finished == uiState(alice).last and not uiState(friend).last,
  'the last time is our own')

-- a player who joins during the race waits for the next start
local late = newClient(2, 'Late', A[1], A[2])
serverEvent('onPlayerJoin', 2)
check(not late.gpsSet and uiState(late).race and last(late):find('next start'), 'a late joiner is in at the next start')
check(uiState(late).selected == 'loop-1', 'a late joiner has the race\'s route selected')
clients[2] = nil

-- Start again (anyone, nobody else far into a run): Friend gets Alice's ghost; its car loads parked over the grid, hidden
local vehs = #friend.veh
friend:say('/race loop-1')
check(#uiState(alice).race.standings == 0 and uiState(alice).state == 'loading', 'a new start resets the race')
frames({ alice, friend }, 3)
local function lastZ() return jsonDecode(friend.pos[#friend.pos]:match('^p:250%-0:(.*)$')).pos[3] end
check(#friend.veh == vehs + 1 and friend.veh[#friend.veh]:find('^s:USER:ghost Alice:'), 'ghost car loading before GO')
check(friend.alpha and friend.alpha[2] == 0, 'hidden while we are held')
local parkedZ = lastZ()
check(#friend.inp == 0, 'no inputs to it before GO')
launch({ alice, friend })
check(lastZ() < parkedZ - 40, 'down from its parking at GO')
expect = (2000 + back(friend)) / 20
friend.pos, friend.inp, friend.fast = {}, {}, {}
friend:drive({ { friend.lat, friend.lon }, A, B, A, { A[1] - 0.0002, A[2] } }, 20)
local spawn = ''
for _, v in ipairs(friend.veh) do if v:sub(1, 1) == 's' then spawn = v end end
check(spawn:find('^s:USER:ghost Alice:250%-0:{') and spawn:find('"jbm":"pickup"'), 'ghost car spawned as a virtual player')
check(friend.fast[1] == 'obj:setGhostEnabled(true)', 'its ghost flag on')
check(friend.alpha and friend.alpha[1] == 99 and friend.alpha[2] == 0.5 and friend.alpha[3] == '', 'the ghost car half transparent')
check(friend.queueAtSpawn == false and friend.env.settings.getValue('enableSpawnQueue') == true,
  'spawned past BeamMP\'s spawn queue, the setting put back')
check(#friend.pos > 100 and friend.pos[#friend.pos]:find('^p:250%-0:{'), #friend.pos .. ' position packets to it')
check(#friend.inp > 5 and friend.inp[1]:find('^i:250%-0:{'), #friend.inp .. ' input packets to it')
local resetPkts = 0
for _, v in ipairs(friend.veh) do if v:find('^r:250%-0:{') and v:find('"pos":{') and v:find('"rot":{') then resetPkts = resetPkts + 1 end end
check(resetPkts == 1, 'the ghost car reset where Alice\'s car was (BeamMP\'s reset of a remote car): ' .. resetPkts)
check(last(alice):find('Friend: loop%-1 in 1:4%d%.%d+ %(new record!%)'), 'Friend\'s record: ' .. last(alice))
check(shown(friend, '^CP 1/1 ') and shown(friend, '^green %-.* s vs Alice'), 'checkpoint mid screen, green: ahead of the ghost')
check(shown(friend, '^Finish! '), 'finish time mid screen')
check(friend.gpsSet == nil, 'GPS cleared at the finish')
for _, m in ipairs(friend.msgs) do assert(not m:find('^CP ') and not m:find('^Finish') and m ~= 'Go!', 'toast: ' .. m) end
st = uiState(alice).race.standings
check(st[1].name == 'Friend', 'standings: Friend 1st')

-- another run, slower than Friend's best
friend:say('/race loop-1')
launch({ alice, friend })
friend:drive({ { friend.lat, friend.lon }, A, B, A, { A[1] - 0.0002, A[2] } }, 19)
check(last(alice):find('%+%d%.%d+ on their best'), 'slower run: ' .. last(alice))

-- another route may be started: it replaces the race on
alice.gpsState = gpsStops({ { B[1] + 0.0002, B[2] }, B, A })
alice:say('/race save ab-1')
alice:say('/race ab-1')
check(uiState(friend).race.name == 'ab-1', 'another route started over the race on')
alice:say('/race loop-1')
launch({ alice, friend })
frames({ alice, friend }, 2)

-- the same scoreboard for everyone
alice:say('/race top loop-1')
local n = #alice.chat
check(alice.chat[n - 2]:find('^%[race%] 1%. 1:4.* Friend$') and alice.chat[n - 1]:find('^%[race%] 2%. 1:4.* Friend$')
  and alice.chat[n]:find('^%[race%] 3%. 4:1.* Alice$'), 'scoreboard: the best runs, Friend 1st and 2nd, Alice 3rd')
local top = {}
for _, x in ipairs(uiState(friend).routes) do if x.name == 'loop-1' then top = x.top end end
check(#top == 3 and top[1].by == 'Friend' and top[3].by == 'Alice' and top[1].t < top[2].t and top[3].date,
  'the scoreboard in the UI app, with dates')

-- anyone ends the race: everyone's GPS cleared, the ghost car removed
friend:say('/race stop')
check(alice.gpsState == nil and friend.gpsState == nil, 'race over for everyone')
check(friend.veh[#friend.veh] == 'd:250-0', 'ghost car removed')
check(uiState(alice).race == nil, 'no race in the UI app')

-- a replay of the record run (no race on): Alice's car driven by script AI along it, from her grid place
local function follows(c)
  local n, last = 0, nil
  for _, v in ipairs(c.vlua) do if v:find('^ai.startFollowing') then n, last = n + 1, v end end
  return n, last
end
alice.vlua, friend.vlua, alice.labels = {}, {}, {}
alice.M.ui('replay', 'loop-1')
check(alice.teleported and not friend.teleported and uiState(alice).replay == 'loop-1', 'replay: Alice to the start, alone')
frames({ alice }, 5)                      -- (settled, the car swapped, settled again)
local n, cmd = follows(alice)
check(alice.swaps[1] == 'pickup' and n == 1 and cmd:find('"alwaysReset"%)$') and cmd:find('"t":0'),
  'script AI drives the record\'s car (hers swapped for it) along the record run')
check((alice.labels.START or 0) > 0 and (alice.labels.FINISH or 0) > 0, 'its start and finish lines drawn')
alice.api.rebasing = function() return true end
frames({ alice }, 0.5)
alice.api.rebasing = function() return false end
frames({ alice }, 0.2)
n, cmd = follows(alice)
local off = tonumber(cmd and cmd:match(', ([%d%.]+), 1, "never"%)$'))
check(n == 2 and off and math.abs(off - 1.53) < 0.1,     -- (driven 5 - 4 s settling, 0.5 s while it moved, a frame)
  string.format('after BeamNG.Earth moved the world: on from %.2f s in', off or -1))
alice:say('/race loop-1')
check(not last(alice):find('replay') and uiState(alice).state == 'loading', 'a race start ends a replay of one\'s own')
check(#alice.swaps == 2, 'and gives her own car back')
local letGo = false
for _, v in ipairs(alice.vlua) do letGo = letGo or v == 'ai.setMode("disabled")' end
check(letGo, 'and lets go of her car')
alice:say('/race stop')
alice.M.ui('replay', 'loop-1')
frames({ alice }, 200)                    -- (the record run with its 30 s past the finish)
check(uiState(alice).replay == nil and alice.vlua[#alice.vlua] == 'ai.setMode("disabled")' and #alice.swaps == 4,
  'replay over: the car let go, her own car back')

-- a scoreboard run of one's choice: Alice's (3rd), whose car was reset 200 m on: so is the replaying car there
alice.tps, alice.vlua = {}, {}
alice.M.ui('replay', 'loop-1 3')
frames({ alice }, 5 + tReset + 1)
local repaired
for _, tp in ipairs(alice.tps) do if tp[3] == nil and type(tp[1]) == 'table' then repaired = tp end end
n, cmd = follows(alice)
off = tonumber(cmd and cmd:match(', ([%d%.]+), 1, "never"%)$'))
check(repaired and math.abs(repaired[1][2] / 111000 + 50.85 - M200[1]) < 30 / 111000 and n == 2 and off
  and math.abs(off - tReset) < 0.2, string.format('replay of run #3: the car reset and repaired where hers was, on from %.2f s', off or -1))
alice:say('/race stop')

-- for everyone (the option): Friend's car drives, Alice is brought behind it and watches from it; no race meanwhile
friend.M.ui('everyone')
check(uiState(friend).everyone == true, 'the option on')
alice.teleported, alice.entered, alice.vlua, friend.vlua = false, {}, {}, {}
friend.M.ui('replay', 'loop-1')
check(alice.teleported and uiState(alice).replay == 'loop-1' and last(alice):find('replays the record run on loop%-1 for everyone'),
  'replay for everyone: Alice brought there')
frames({ alice, friend }, 5)
check(#alice.entered == 0, 'the driver\'s car not near yet: not watched yet')
alice.others = { ['1-0'] = { ownerName = 'Friend', isLocal = false, gameVehicleID = 77 },
  ['0-0'] = { ownerName = 'Alice', isLocal = true, gameVehicleID = 1 } }
friend.others = { ['0-0'] = { ownerName = 'Alice', isLocal = false, gameVehicleID = 55 },
  ['1-0'] = { ownerName = 'Friend', isLocal = true, gameVehicleID = 1 } }
alice.fast, alice.fastTo, friend.fast, friend.fastTo = {}, {}, {}, {}
frames({ alice, friend }, 0.2)
alice.others['1-0'].gameVehicleID = 78                    -- (spawned anew: Friend's car swapped for the record's)
frames({ alice, friend }, 0.1)
local function ghosted(c, on)
  local ids = {}
  for i, s in ipairs(c.fast) do if s == 'obj:setGhostEnabled(' .. tostring(on) .. ')' then ids[c.fastTo[i]] = true end end
  return ids
end
check(ghosted(alice, true)[1] and not ghosted(alice, true)[77] and ghosted(friend, true)[55] and not ghosted(friend, true)[1],
  'all cars but the driven one pass-through: the parked ones not in its way')
check(alice.entered[1] == 77 and alice.entered[2] == 78 and #alice.entered == 2 and select(1, follows(alice)) == 0
  and select(1, follows(friend)) == 1,
  'Alice watches from Friend\'s car (again once it is respawned), which script AI drives')
alice:say('/race loop-1')
check(last(alice):find('replay for everyone is on'), 'no race during a replay for everyone')
alice.M.ui('replay', 'loop-1')
check(lastMsg(alice):find('a replay when no race or replay is on'), 'no second replay')
alice:say('/race stop')
check(uiState(alice).replay == nil and uiState(friend).replay == nil and alice.entered[3] == 1, 'Stop ends it for everyone, Alice back in her car')
check(ghosted(alice, false)[1] and ghosted(alice, false)[78] == nil and ghosted(friend, false)[55], 'and the cars solid again')
-- BeamMP's 'skip other players' vehicles' switches a watcher straight out again: no fight over it
friend.M.ui('replay', 'loop-1')
alice.entered, alice.inVeh = {}, nil
frames({ alice, friend }, 5)
alice.inVeh = 1                           -- (switched out)
frames({ alice, friend }, 1)
check(#alice.entered == 1 and lastMsg(alice):find('keeps you out'), 'switched out by BeamMP: left so, told why')
alice:say('/race stop')
friend.M.ui('everyone')
alice.others, friend.others = nil, nil

-- the shipped circuit: added by BeamRace, raced with gates only (no GPS route), the finish its start line
check(routes()['ring-x'] and routes()['ring-x'].by == 'BeamRace' and routes()['ring-x'].gps == false
  and not routes()['Bad Name!'], 'a preset added (a bad one not)')
check(routes()['long-x'] and routes()['long-gps'], 'a shipped route takes more than the GPS\'s 11 points')
local kinds = {}                                    -- (as the UI app gets them: its tabs)
for _, r in ipairs(uiState(alice).routes) do kinds[r.name] = r.kind or 'user' end
check(kinds['ring-x'] == 'road' and kinds['long-x'] == 'scenic' and kinds.old1 == 'user',
  'a preset\'s kind (its tab): road by default, scenic if it says so; a player\'s route none')
alice.M.ui('start', 'ring-x')
check(alice.gpsSet == nil and alice.gpsState == nil, 'no GPS route for it')
launch({ alice, friend })
alice.labels = {}
frames({ alice }, 0.1)
check(alice.labels['CP 1'] and alice.labels['CP 2'] and not alice.labels['CP 3'], 'the next 2 checkpoints drawn')
check(alice.labels['START / FINISH'] and not alice.labels['FINISH'], 'a loop: one start / finish gate')
local function flagCount(c) local n = 0 for _ in pairs(c.flags) do n = n + 1 end return n end
check(flagCount(alice) == 10, 'flags: 3 a side at start / finish, a pair at each drawn checkpoint: ' .. flagCount(alice))
alice:drive({ { alice.lat, alice.lon }, RING[2], RING[3] }, 20)
alice.labels = {}
frames({ alice }, 0.1)
check(alice.labels['CP 1'] and alice.labels['CP 3'], 'CP 1 counted (25 m before it): its flags stay till we are past')
alice:drive({ { alice.lat, alice.lon }, { RING[3][1] + 15 / 111000, RING[3][2] } }, 20)
alice.labels = {}
frames({ alice }, 0.1)
check(not alice.labels['CP 1'] and alice.labels['CP 2'] and alice.labels['CP 3'] and not alice.labels['CP 4'],
  'CP 1 passed: CP 2 and 3 drawn')
alice:drive({ { alice.lat, alice.lon }, RING[2], RING[3], RING[4], RING[5], RING[6], RING[2], { 50.8500, 7.2300 } }, 20)
local rt = routes()['ring-x'].times.Alice
check(rt and rt.t > 0 and #rt.splits == 5, 'a lap of it timed at its start line, its 4 checkpoints and the finish: ' .. enc(rt))
alice:say('/race stop')
alice:say('/race delete ring-x')
check(routes()['ring-x'] and last(alice):find('cannot be deleted'), 'a shipped route cannot be deleted')
serverEvent('brcRoute', 0, enc({ name = 'ring-x', points = { { 50.80, 7.20 }, { 50.8001, 7.20 }, { 50.81, 7.20 } } }))
check(routes()['ring-x'].by == 'BeamRace' and last(alice):find('another name'), 'nor overwritten by a saved route')

-- a shipped route past the GPS's 10 stops: the GPS gets the next 10, moved on when half of them are passed
alice.M.ui('start', 'long-gps')
check(alice.gpsSet and #alice.gpsSet == 10 and alice.gpsSet[1].name == 'Start' and alice.gpsSet[10].name == 'CP 9',
  'the GPS: the start and the next 9 stops')
launch({ alice, friend })
alice:drive({ { alice.lat, alice.lon }, LONG[3], LONG[4], LONG[5], LONG[6], LONG[7] }, 20)
check(alice.gpsSet[1].name == 'CP 5' and alice.gpsSet[#alice.gpsSet].name == 'Finish' and #alice.gpsSet == 8,
  'CP 4 passed: from CP 5 on to the finish')
alice:drive({ { alice.lat, alice.lon }, LONG[8], LONG[9], LONG[10], LONG[11], LONG[12], LONG[13], LONG[14],
  { LONG[14][1] + 0.0005, LONG[14][2] } }, 20)
check(routes()['long-gps'].times.Alice and #routes()['long-gps'].times.Alice.splits == 12, 'and timed through all 12')
alice:say('/race stop')

-- the UI app's buttons: start, ghost mode, delete (the race on it ends)
alice.M.ui('start', 'ab-1')
check(uiState(friend).race and uiState(friend).race.name == 'ab-1', 'started from the UI app')
alice.M.ui('ghost')
check(uiState(alice).mode == 'box', 'ghost mode cycles to box')
alice.M.ui('delete', 'ab-1')
check(routes()['ab-1'] == nil and friend.gpsState == nil and uiState(friend).race == nil, 'deleted from the UI app, its race ended')

-- forged results are refused
local before = #chats
serverEvent('brcResult', 0, enc({ route = 'loop-1', rev = 99, t = 1, splits = { 0.5, 1 } }))
serverEvent('brcResult', 0, enc({ route = 'loop-1', rev = 1, t = -5, splits = { 1, 2 } }))
serverEvent('brcResult', 0, enc({ route = 'loop-1', rev = 1, t = 50, splits = { 40, 30 } }))
serverEvent('brcResult', 0, enc({ route = 'loop-1', rev = 1, t = 50, splits = { 40 } }))
serverEvent('brcResult', 0, enc({ route = 'old1', rev = 1, t = 50, splits = { 40 } }))
serverEvent('brcGhost', 0, 'not json')
serverEvent('brcCmd', 0, 'not json')
local best = routes()['loop-1'].best
check(best.by == 'Friend' and #chats == before + 1 and not next(routes().old1.times), 'bad results change nothing')

-- the scoreboard keeps the best 5 runs: a run pushed off it loses its ghost
for _, t in ipairs({ 200, 201, 202 }) do
  serverEvent('brcResult', 0, enc({ route = 'loop-1', rev = routes()['loop-1'].rev, t = t, splits = { t / 2, t } }))
end
local tl = routes()['loop-1'].top
check(#tl == 5 and tl[1].by == 'Friend' and tl[5].t == 202 and last(alice):find('#5 of the top 5'),
  'the best 5 runs kept: ' .. last(alice))
check(io.open('Resources/Server/BeamRace/ghosts/loop-1.1.json') == nil, 'the run pushed off: its ghost gone')
alice:say('/race replay loop-1 9')
check(last(alice):find('no run #9 to replay'), 'no such run: ' .. last(alice))

-- the UI app's teleport: to the spawn point, turned to face the start line
alice.M.ui('teleport', 'loop-1')
check(math.abs(alice.lat - S[1]) < 1e-9 and math.abs(alice.lon - S[2]) < 1e-9, 'teleported to the spawn point')
frames({ alice }, 1.5)
check(alice.tps[#alice.tps][3] == false, 'turned to face the start line, not reset')

-- a start waits only for players whose client mod is up: not for one still joining, nor for one without a car
clients[3] = { name = 'Joining', handlers = {}, chat = {} }      -- (connected, the mod not yet running)
local carOf = friend.env.getPlayerVehicle
friend.env.getPlayerVehicle = function() end                     -- (spectating)
alice.M.ui('start', 'loop-1')
frames({ alice, friend }, 4)
check(uiState(alice).state == 'countdown', 'no wait for a joining player or one without a car')
clients[3], friend.env.getPlayerVehicle = nil, carOf
launch({ alice, friend })

-- a teleport that never says it is done (BeamNG.Earth fires the event only on a world-ready change): the server's
-- go releases that player all the same
friend.lat = A[1] + 0.01
alice.M.ui('start', 'loop-1')
friend.teleported = false
frames({ alice, friend }, 4)
check(uiState(friend).state == 'loading', 'teleport unconfirmed: still loading')
later = later + 31
serverEvent('brcTick')
frames({ alice, friend }, 3.5)
check(running(friend), 'the server\'s go releases a player whose teleport never finished')

-- a player who never reports: the countdown after 30 s
alice.M.ui('start', 'loop-1')
frames({ alice }, 4)
check(uiState(alice).state == 'loading', 'waiting for Friend')
later = later + 31
serverEvent('brcTick')
frames({ alice }, 0.1)
check(uiState(alice).state == 'countdown', '30 s over: countdown without them')
friend.labels = {}
local spawns = #friend.veh
frames({ alice, friend }, 3.2)
check(running(alice), 'GO')
frames({ friend }, 1.5)          -- (far off: teleported first)
check(running(friend), 'the slow player gets their own countdown')

-- the ghost car is there at GO (it loaded parked during the countdown), not the box
check(friend.veh[#friend.veh]:find('^s:USER:ghost Friend:') and friend.alpha[2] == 0.5, 'ghost car there right after GO')

-- a teleport cancels a run
alice.M.onBeamNGEarthTeleported({})
check(lastMsg(alice):find('cancelled'), 'teleport cancels the run')
for _, e in ipairs(uiState(friend).race.standings) do
  if e.name == 'Alice' then check(e.run == false, 'and it shows as not running') end
end

-- a start does not throw away another player's run under way (a short one is fine: the restarts above)
later = later + 25
alice:say('/race loop-1')
check(last(alice):find('Friend is still driving'), 'no start over a run under way: ' .. last(alice))
check(running(friend), 'Friend drives on')
friend.M.onBeamNGEarthTeleported({})                -- (Friend gives up: starting is fine again)

-- stop while held lets the car go
alice.M.ui('start', 'loop-1')
frames({ alice }, 1)
check(alice.frozen, 'held on the grid')
alice.M.ui('stop')
check(not alice.frozen and uiState(alice).state == 'idle', 'race stopped on the grid: let go')
alice.M.ui('start', 'loop-1')

-- progress and a result from the start before (still on their way at a new start): times kept, standings untouched
local rev = routes()['loop-1'].rev
serverEvent('brcProgress', 0, enc({ route = 'loop-1', rev = rev, id = 0, cp = 1, t = 5 }))
serverEvent('brcResult', 0, enc({ route = 'loop-1', rev = rev, id = 0, t = 999, splits = { 500, 999 } }))
check(last(alice):find('Alice: loop%-1 in 16:39'), 'a late result still counts as a time')
check(#uiState(friend).race.standings == 0, 'but not in the new start\'s standings')

-- the data survives a server restart; data from before the scoreboard: its record becomes the first run, ghost kept
local raw = readJson('Resources/Server/BeamRace/data.json')
raw.routes['loop-1'].top, raw.routes['loop-1'].seq = nil, nil
f = io.open('Resources/Server/BeamRace/data.json', 'w') f:write(enc(raw)) f:close()
f = io.open('Resources/Server/BeamRace/ghosts/loop-1.json', 'w') f:write(enc({ by = 'Friend', d = 'old' })) f:close()
-- a shipped route changed by BeamRace (a higher rev) replaces our copy and its times; one not changed keeps them
check(next(routes()['ring-x'].times) and next(routes()['long-gps'].times), '(times on the shipped routes before)')
f = io.open('Resources/Server/BeamRace/presets.json', 'w')
f:write(enc({ routes = { ['ring-x'] = { title = 'Ring X', points = RING, dist = 1600, gps = false, rev = 2, desc = 'a ring', line = { RING[2], RING[4], RING[7] } }, ['long-gps'] = { points = LONG },
  ['loop-1'] = { points = RING, rev = 9 } } }))
f:close()
dofile(SRC .. '/server/main.lua')
check(routes()['ring-x'].rev == 2 and routes()['ring-x'].dist == 1600 and not next(routes()['ring-x'].times)
  and next(routes()['long-gps'].times) and routes()['loop-1'].by == 'Alice',
  'a shipped route of a higher rev replaces ours, its times gone; the others kept, a player\'s route never')
tl = routes()['loop-1'].top
check(#tl == 1 and tl[1].by == 'Friend' and tl[1].id == 1 and io.open('Resources/Server/BeamRace/ghosts/loop-1.json') == nil
  and readJson('Resources/Server/BeamRace/ghosts/loop-1.1.json').d == 'old', 'an old record: the first run, its ghost kept')
alice:say('/race list')
local l = ''
for _, c in ipairs(alice.chat) do if c:find('loop%-1 %(') then l = c end end
check(l:find('loop%-1 %(2%.0 km, 1 checkpoints, by Alice, best 1:4.* by Friend%)'), 'after a restart: ' .. l)

-- stop clears the GPS
alice:say('/race stop')
check(alice.gpsState == nil, '/race stop clears the GPS')

-- dev mode (dev/): the server plugin inside one game, no BeamMP server; a saved file reloads both sides
local d = newClient(3, 'Dev', A[1], A[2])
clients[3] = nil
local mtime, broken = 1, false
local paths = { ['/beamraceServer/main.lua'] = '/server/main.lua',
  ['/lua/ge/extensions/beamrace.lua'] = '/client/lua/ge/extensions/beamrace.lua',
  ['/ui/modules/apps/BeamRace/app.js'] = '/client/ui/modules/apps/BeamRace/app.js' }
local e = d.env
e.MPCoreNetwork = { isMPSession = function() return false end }
e.log, e.loadstring = function() end, function(src, name) local f, err = loadstring(src, name) return f, err end
e.readFile = function(p) return broken and 'not lua (' or io.open(SRC .. paths[p], 'rb'):read('*a') end
e.FS = { stat = function() return { modtime = mtime, filesize = 1 } end,
  directoryCreate = function(_, dir) mkdirp(dir) end,
  removeFile = function(_, p) os.remove(p) end, renameFile = function(_, a, b) os.rename(a, b) end }
local reloads = 0
e.setExtensionUnloadMode = function() end
e.extensions.reload = function()
  reloads = reloads + 1
  local chunk = assert(loadfile(SRC .. '/client/lua/ge/extensions/beamrace.lua'))
  setfenv(chunk, e)
  d.M = chunk()
  e.beamrace = d.M
end
local chunk = assert(loadfile(SRC .. '/dev/lua/ge/extensions/beamraceDev.lua'))
setfenv(chunk, e)
local dev = chunk()
for k in pairs(d.handlers) do d.handlers[k] = nil end    -- (in the game the dev extension is there before the client)
dev.onExtensionLoaded()
local function devFrames(seconds)
  for _ = 1, math.floor(seconds * 30) do
    if d.teleported then d.teleported = false d.M.onBeamNGEarthTeleported({}) end
    dev.onUpdate(1 / 30)
    d.M.onUpdate(1 / 30, 1 / 30)
  end
end
devFrames(0.2)
d.gpsState = gpsStops({ S, A, B, A })
d.M.ui('save', 'dev-1')
d.M.ui('start', 'dev-1')
devFrames(7)
check(uiState(d).state == 'running', 'dev: saved and started without a BeamMP server: ' .. tostring(uiState(d).state))
check(type(d.handlers.brcLoad) == 'function', 'dev: the client\'s handlers reach BeamMP too (a session joined later: a race there loads)')
local was = reloads
mtime = 2
devFrames(1)
check(reloads == was + 1 and uiState(d).race == nil and uiState(d).routes[1].name == 'dev-1',
  'dev: a saved file reloads both sides, the route kept')
mtime, broken = 3, true
devFrames(1)
check(reloads == was + 1 and uiState(d).routes[1].name == 'dev-1', 'dev: a file that does not compile: the old one stays')

-- the route overview: its road line, its stops and its description
do
  local got = {}
  alice.env.guihooks.trigger = function(n, d) alice.ui[n] = d got[n] = d end
  local function info(c, name) c.ui.BeamRaceInfo = nil c.M.ui('info', name) return c.ui.BeamRaceInfo end
  local i = info(alice, 'ring-x')
  local title
  alice.M.ui('refresh')
  for _, x in ipairs(uiState(alice).routes) do if x.name == 'ring-x' then title = x.title end end
  check(title == 'Ring X', 'a shipped route shows its title')
  check(i and i.desc == 'a ring' and #i.line == 3 and #i.stops == 6 and not i.mine, 'a shipped route: its own line and description')
  alice.M.ui('desc', { name = 'ring-x', desc = 'mine now' })
  check(info(alice, 'ring-x').desc == 'a ring', 'a shipped route keeps its description')

  -- saved from map stops: the whole route planned, the road line cut to start .. finish
  alice.M.ui('stop')
  friend.env.guihooks.trigger = function(n, d) friend.ui[n] = d end
  alice.gpsState = gpsStops({ S, A, B, A })
  local mid = { (A[1] + B[1]) / 2, A[2] + 0.002 }
  alice.road = { { S[1] - 0.001, S[2] }, S, A, mid, B, { mid[1], A[2] - 0.002 }, A, { A[1] - 0.001, A[2] } }
  alice.M.ui('save', 'desc-1')
  i = info(alice, 'desc-1')
  check(i and #i.line == #i.stops and i.mine, 'before the GPS has planned it: the stops joined straight')
  for _ = 1, 3 * 30 do alice.M.onUpdate(1 / 30, 1 / 30) end
  i = info(alice, 'desc-1')
  check(i and #i.line == 5 and math.abs(i.line[1][1] - A[1]) < 1e-9 and math.abs(i.line[5][1] - A[1]) < 1e-9,
    'the road line stored, from the start line to the finish: ' .. tostring(i and #i.line))
  alice.road = nil

  alice.M.ui('desc', { name = 'desc-1', desc = '  twisty\r\nand fast  ' })
  check(info(alice, 'desc-1').desc == 'twisty\nand fast', 'the creator describes it: ' .. tostring(info(alice, 'desc-1').desc))
  check(info(friend, 'desc-1').desc == 'twisty\nand fast' and not info(friend, 'desc-1').mine, 'others read it')
  friend.M.ui('desc', { name = 'desc-1', desc = 'hijacked' })
  alice.M.ui('desc', { name = 'desc-1', desc = string.rep('\195\164', 501) })
  check(info(alice, 'desc-1').desc == 'twisty\nand fast', 'not by others, nor past 500 characters')
  alice.M.ui('desc', { name = 'desc-1', desc = string.rep('\195\164', 500) })
  check(#info(alice, 'desc-1').desc == 1000, '500 characters, umlauts counting once')
  alice.gpsState = gpsStops({ S, A, B, A })
  alice.M.ui('save', 'desc-1')
  check(#info(alice, 'desc-1').desc == 1000 and #routes()['desc-1'].top == 0, 'saved again: the description kept')

  -- export to the clipboard, import it again
  alice.env.TriggerServerEvent('brcLine', enc({ name = 'desc-1', line = { A, B, A } }))
  alice.M.ui('desc', { name = 'desc-1', desc = 'a "loop"\nfast' })
  alice.M.ui('export', 'desc-1')
  check(alice.clip and alice.clip:find('^BR1:[%w+/=]+$') and alice.ui.BeamRaceShare.copied == 'desc-1',
    'export: a BR1: string on the clipboard')
  alice.clip = nil
  alice.M.ui('export', 'ring-x')
  check(alice.clip == nil, 'a shipped route is not exported')
  alice.M.ui('export', 'desc-1')
  friend.clip = '  ' .. alice.clip:sub(1, 40) .. '\r\n' .. alice.clip:sub(41) .. '\n'
  friend.M.ui('paste')
  local p = friend.ui.BeamRaceShare
  check(p.name == 'desc-1' and p.cps == #routes()['desc-1'].points - 3, 'paste: what it holds, wrapped lines or not')
  check(not routes()['desc-1-2'], 'nothing saved before Import')
  friend.M.ui('import')
  local a, b = routes()['desc-1'], routes()['desc-1-2']
  check(b and b.by == friend.name and a.by == alice.name, 'imported under a free name, as the importer\'s')
  local same = b and #a.points == #b.points and #a.line == #b.line
  for i, pt in ipairs(same and a.points or {}) do
    same = same and math.abs(pt[1] - b.points[i][1]) < 1e-5 and math.abs(pt[2] - b.points[i][2]) < 1e-5
  end
  check(same and b.desc == a.desc and b.dist == (a.dist and math.floor(a.dist)) and #b.top == 0, 'the same course, no times')
  friend.M.ui('paste')
  friend.M.ui('import')
  check(routes()['desc-1-3'], 'again: the next free name')
  for _, bad in ipairs({ '', 'hello', 'BR1:', 'BR1:!!!!', 'BR1:' .. b64('[1]'), 'BR1:' .. b64('{"n":"x","p":"??"}') }) do
    friend.clip = bad
    friend.M.ui('paste')
    check(friend.ui.BeamRaceShare.error, 'not a route: ' .. bad)
  end
  local before = 0
  for _ in pairs(routes()) do before = before + 1 end
  friend.M.ui('import')
  friend.env.TriggerServerEvent('brcImport', enc({ name = '../x', points = a.points }))
  friend.env.TriggerServerEvent('brcImport', enc({ name = 'far', points = { { 99, 0 }, { 0, 0 }, { 1, 1 } } }))
  local after = 0
  for _ in pairs(routes()) do after = after + 1 end
  check(after == before, 'the server checks an import as a save')
  for _, n in ipairs({ 'desc-1-2', 'desc-1-3' }) do alice.env.TriggerServerEvent('brcCmd', enc({ c = 'delete', a = n })) end

  -- the map's tiles: BeamNG.Earth's world map
  check(next(alice.M.tiles({ { 3, 4, 2 } })) == nil, 'no BeamNG.Earth map: no tiles')
  alice.env.beamngEarth_settings = { mapTiles = function(l) return { l[1][4] .. '/3/4/2' } end,
    mapTilePath = function(layer, z, x, y) return '/temp/' .. layer .. '/' .. z .. '/' .. x .. '/' .. y .. '.jpg' end }
  check(alice.M.tiles({ { 3, 4, 2 }, { 3, 5, 2 } })['3/4/2'] == '/temp/map/3/4/2.jpg', 'tiles that are there: their files')
end

do      -- (BeamNG's JSON decoder reads no \u escapes: the shipped texts are plain UTF-8)
  local f = io.open(SRC .. '/server/presets.json', 'rb')
  check(not f:read('*a'):find('\\u%x%x%x%x'), 'presets.json: no \\u escapes')
  f:close()
end

alice.M.ui('stop')
alice.M.onUpdate(1 / 30, 1 / 30)
check(next(alice.flags) == nil, 'race stopped: the flags gone')

alice.M.ui('flags')
alice.M.ui('start', 'long-x')
alice.M.ui('refresh')
check(uiState(alice).flags == false, 'the flags option off (on by default)')
alice.M.ui('stop')

do      -- a generated route: the fake GPS drives straight from the car through its stops
  local gen = newClient(2, 'Gen', 50.9, 7.3)
  local ref = 'B 1'
  gen.api.gpsRoute = function()
    if not gen.gpsSet then return end
    local pts, d = { { gen.lat, gen.lon } }, 0
    for _, p in ipairs(gen.gpsSet) do                  -- (as BeamNG.Earth's routeStops: { lat, lon } or { lat = , lon = })
      local q, la, lo = pts[#pts], p.lat or p[1], p.lon or p[2]
      d = d + math.sqrt(((la - q[1]) * 111320) ^ 2 + ((lo - q[2]) * 111320 * math.cos(math.rad(q[1]))) ^ 2)
      pts[#pts + 1] = { la, lo }
    end
    return { points = pts, dist = d, steps = { { distance = d, ref = ref } } }
  end
  local function run(o)
    gen.M.ui('generate', o)
    for _ = 1, 80 do gen.M.onUpdate(0.5, 0.5) end
    return gen.ui.BeamRaceDraft or {}
  end
  local d = run({ km = 5 })
  check(not d.busy and d.line and #d.line > 1 and math.abs(d.dist / 5000 - 1) <= 0.2 and d.text == nil,
    'generate: an A to B route of about the asked length')
  local pts = gen.gpsSet
  check(#pts == d.cps + 3 and d.cps >= 2 and math.abs(pts[1][1] - 50.9) < 1e-9, 'generate: the GPS route, the car its spawn point')
  table.remove(gen.gpsState.waypoints, 1)               -- (the GPS passed the spawn point at once)
  gen.M.ui('save', 'gen-ab')
  local r = routes()['gen-ab']
  check(r and #r.points == #pts and r.by == 'Gen', 'generate: saved with its spawn point, as a planned route')
  d = run({ km = 4, loop = true })
  pts = gen.gpsSet
  check(d.line and pts[2][1] == pts[#pts][1] and pts[2][2] == pts[#pts][2], 'generate: a circuit ends on its start line')
  ref = nil
  d = run({ km = 4, main = true })
  check(d.line and (d.text or ''):find('closest') and d.text:find('main roads'), 'generate: without main roads the closest try, and why')
  local o = { km = 3 }
  local line = { { 50.9, 7.3 }, { 50.9 + 2000 / 111320, 7.3 }, { 50.9 + 1000 / 111320, 7.3 } }
  check(select(2, gen.M._gen.check(line, {}, o)) == 'runs over itself', 'generate: a road driven out and back is refused')
  line = { { 50.9, 7.3 }, { 50.9 + 3000 / 111320, 7.3 } }
  check(gen.M._gen.check(line, {}, o) == 0, 'generate: a straight road of the length fits')
  local function at(e, n) return { 50.9 + n / 111320, 7.3 + e / (111320 * math.cos(math.rad(50.9))) } end
  line = { at(0, 0), at(40, 0), at(40, -1000), at(1040, -1000), at(1040, 0), at(40, 0), at(0, 0) }   -- (from a side street)
  pts = gen.M._gen.stops(line, { km = 4, loop = true })
  check(pts[1][2] > at(35, 0)[2] and pts[2][1] == pts[#pts][1], 'generate: a circuit from a side street starts on its loop')
  gen.env.TriggerServerEvent('brcCmd', enc({ c = 'delete', a = 'gen-ab' }))
end

print(fails == 0 and 'ALL PASS' or (fails .. ' FAILED'))
os.exit(fails == 0 and 0 or 1)
