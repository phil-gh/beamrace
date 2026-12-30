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
local function readJson(path) return jsonDecode(io.open(path):read('*a')) end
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
  TriggerClientEvent = function(pid, e, data)
    for id, c in pairs(clients) do
      if (pid == -1 or pid == id) and c.handlers[e] then c.handlers[e](data) end
    end
  end,
}
local function serverEvent(e, ...) return _G[events[e]](...) end
-- a route saved by the version before spawn points (no v): listed, not raced
mkdirp('Resources/Server/BeamRace')
local f = io.open('Resources/Server/BeamRace/data.json', 'w')
f:write(enc({ routes = { old1 = { by = 'X', rev = 1, times = {}, points = { { 50.85, 7.22 }, { 50.86, 7.22 } } } } }))
f:close()
dofile(SRC .. '/server/main.lua')

-- a fake player: its own copy of the client mod, of beamngEarth_api and of BeamMP's client side
local function newClient(pid, name, lat, lon)
  local c = { pid = pid, name = name, lat = lat, lon = lon, hdg = 0, speed = 0, handlers = {}, chat = {}, msgs = {},
    labels = {}, pos = {}, inp = {}, veh = {}, fast = {}, ui = {}, tps = {} }
  c.api = {
    version = function() return 1 end, ready = function() return true end, rebasing = function() return false end,
    pose = function() return { lat = c.lat, lon = c.lon, alt = 100, heading = c.hdg, speed = c.speed } end,
    teleport = function(la, lo) c.lat, c.lon, c.speed = la, lo, 0 return true end,
    gps = function() return c.gpsState end,
    gpsRoute = function() return c.gpsState and { dist = 2000 } end,
    gpsSetRoute = function(pts)
      c.gpsSet = pts
      local w = {}
      for i = 1, #pts - 1 do w[i] = pts[i] end
      c.gpsState = { lat = pts[#pts].lat, lon = pts[#pts].lon, waypoints = w }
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
  env.TriggerServerEvent = function(e, data) serverEvent(e, pid, data) end
  env.AddEventHandler = function(e, fn) c.handlers[e] = fn end
  env.debugDrawer = { drawSquarePrism = function() end,
    drawTextAdvanced = function(_, _, label) c.labels[label] = (c.labels[label] or 0) + 1 end }
  env.vec3 = function(x, y, z) return { x, y, z } end
  env.Point2F, env.ColorF, env.ColorI, env.String = env.vec3, env.vec3, env.vec3, tostring
  env.guihooks = { trigger = function(n, d) c.ui[n] = d end }
  -- BeamMP's client, as far as the ghost car uses it
  env.be = { getPlayerVehicleID = function() return 1 end, queueObjectFastLua = function(_, id, s) c.fast[#c.fast + 1] = s end }
  env.positionGE = { handle = function(raw) c.pos[#c.pos + 1] = raw end, sendVehiclePosRot = function() end }
  env.MPInputsGE = { handle = function(raw) c.inp[#c.inp + 1] = raw end, sendInputs = function() end }
  env.MPVehicleGE = {
    handle = function(raw)
      c.veh[#c.veh + 1] = raw
      c.spawned = raw:sub(1, 1) == 's'
      if c.spawned then c.queueAtSpawn = env.settings.getValue('enableSpawnQueue') end
    end,
    getVehicleByServerID = function() return c.spawned and { gameVehicleID = 99 } or nil end,
  }
  env.settings = { getValue = function(k) return k == 'enableSpawnQueue' end }
  env.MPHelpers = { simplifyVehConfig = function(x) return x end, getColorsFromVehObj = function() return { 1 } end }
  env.MPCoreNetwork = { isMPSession = function() return true end }
  env.MPConfig = { getNickname = function() return name end }
  env.getPlayerVehicle = function()
    return { getID = function() return 1 end, getJBeamFilename = function() return 'pickup' end,
      getPosition = function() return 'here' end }
  end
  env.spawn = { safeTeleport = function(veh, pos, rot, _, _, _, _, reset) c.tps[#c.tps + 1] = { pos, rot, reset } end }
  env.quatFromDir = function(d) return d end
  env.getObjectByID = function(id) return { setMeshAlpha = function(_, al, mesh) c.alpha = { id, al, mesh } end } end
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
check(uiState(alice).routes[1].name == 'old1' and uiState(alice).routes[1].old == true, 'an old route shows as old')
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

-- Alice starts a race: everyone gets it
alice:say('/race loop-1')
check(alice.gpsSet and #alice.gpsSet == 4 and alice.gpsSet[1].name == 'Spawn' and alice.gpsSet[2].name == 'Start'
  and alice.gpsSet[3].name == 'CP 1' and alice.gpsSet[4].name == 'Finish', 'GPS set through the route')
check(friend.gpsSet and #friend.gpsSet == 4, 'the race is Friend\'s too')
check(uiState(friend).race and uiState(friend).race.name == 'loop-1', 'the race in Friend\'s UI app')

-- no running start: through the start line without stopping at the spawn point is not timed
alice:drive({ { A[1] - 0.001, A[2] }, A, { A[1] + 0.0002, A[2] } }, 20)
check(lastMsg(alice):find('not timed'), 'a running start is not timed')
check(not uiState(friend).race.standings[1], 'and not in the standings')
check((alice.labels.START or 0) > 0 and (alice.labels.FINISH or 0) > 0, 'start and finish lines drawn')

-- Alice teleports to the spawn point (the app's button): there, turned to face the start line (north)
alice.M.ui('teleport', 'loop-1')
check(math.abs(alice.lat - S[1]) < 1e-9 and math.abs(alice.lon - S[2]) < 1e-9, 'teleported to the spawn point')
alice.M.onBeamNGEarthTeleported({})
for _ = 1, 40 do alice.M.onUpdate(1 / 30, 1 / 30) end
local tp = alice.tps[1]
check(tp and math.abs(tp[2][1]) < 1e-6 and math.abs(tp[2][2] - 1) < 1e-6 and tp[3] == false,
  'turned to face the start line, not reset')
check(lastMsg(alice):find('ready'), 'ready at the spawn point: ' .. lastMsg(alice))

-- Alice drives it slowly (8 m/s): start line to finish line is 2000 m
alice:drive({ S, A, B, A, { A[1] - 0.0002, A[2] } }, 8)
local t1 = routes()['loop-1'].times.Alice
check(t1 and math.abs(t1.t - 2000 / 8) < 0.5, string.format('Alice timed: %.2f s (~250)', t1 and t1.t or -1))
check(last(friend):find('Alice: loop%-1 in 4:09%.%d+ %(new record!%)'), 'record announced to everyone: ' .. last(friend))
local g = readJson('Resources/Server/BeamRace/ghosts/loop-1.json')
check(math.abs(routes()['loop-1'].dist - 2000) < 5, string.format('route distance from the run: %.0f m (~2000)', routes()['loop-1'].dist))
check(g and g.by == 'Alice' and #g.d > 1000, string.format('box ghost stored (%d bytes)', g and #g.d or 0))
check(g.car and g.car.v.jbm == 'pickup' and #g.car.p > 16000 and #g.car.i > 10,
  string.format('car ghost stored (%d bytes of samples, %d input changes)', g.car and #g.car.p or 0, g.car and #g.car.i or 0))
local st = uiState(friend).race.standings
check(st[1] and st[1].name == 'Alice' and math.abs(st[1].best - 250) < 0.5, 'standings: Alice finished')

-- another race may not start while this one is on
alice.gpsState = gpsStops({ { B[1] + 0.0002, B[2] }, B, A })
alice:say('/race save ab-1')
alice:say('/race ab-1')
check(last(alice):find('the race on loop%-1 is on'), 'one race at a time: ' .. last(alice))

-- Friend (re)joins the race and gets Alice's ghost, stops at the spawn point, drives faster (20 m/s)
friend:say('/race loop-1')
friend:drive({ { A[1] + 0.001, A[2] }, { A[1] + 0.001, A[2] + 0.001 }, S }, 20)   -- (round the start line)
friend:stop()
check(#friend.veh == 1 and friend.fast[1] == 'obj:setGhostEnabled(true)' and not friend.labels['ghost Alice'],
  'the ghost car waits at the start line, its ghost flag on, no box')
check(friend.alpha and friend.alpha[1] == 99 and friend.alpha[2] == 0.5 and friend.alpha[3] == '', 'the ghost car half transparent')
friend:drive({ S, A, B, A, { A[1] - 0.0002, A[2] } }, 20)
local spawn = friend.veh[1] or ''
check(spawn:find('^s:USER:ghost Alice:250%-0:{') and spawn:find('"jbm":"pickup"'), 'ghost car spawned as a virtual player')
check(friend.queueAtSpawn == false and friend.env.settings.getValue('enableSpawnQueue') == true,
  'spawned past BeamMP\'s spawn queue, the setting put back')
check(#friend.pos > 100 and friend.pos[#friend.pos]:find('^p:250%-0:{'), #friend.pos .. ' position packets to it')
check(#friend.inp > 5 and friend.inp[1]:find('^i:250%-0:{'), #friend.inp .. ' input packets to it')
check(last(alice):find('Friend: loop%-1 in 1:39%.%d+ %(new record!%)'), 'Friend\'s record: ' .. last(alice))
local cpMsg = false
for _, m in ipairs(friend.msgs) do if m:find('CP 1/1 .*%(%-.*vs Alice%)') then cpMsg = true end end
check(cpMsg, 'checkpoint split compared with the ghost')
st = uiState(alice).race.standings
check(st[1].name == 'Friend' and st[2].name == 'Alice', 'standings: Friend 1st, Alice 2nd')

-- another lap: back to the spawn point and stop first, slower than Friend's best
friend:drive({ { A[1] - 0.0002, A[2] }, S }, 10)
friend:stop()
friend:drive({ S, A, B, A, { A[1] - 0.0002, A[2] } }, 19)
check(last(alice):find('%+%d%.%d+ on their best'), 'slower lap: ' .. last(alice))

-- the same scoreboard for everyone
alice:say('/race top loop-1')
local n = #alice.chat
check(alice.chat[n - 1]:find('^%[race%] 1%. 1:39.* Friend$') and alice.chat[n]:find('^%[race%] 2%. 4:09.* Alice$'), 'scoreboard: Friend 1st, Alice 2nd')

-- anyone ends the race: everyone's GPS cleared, the ghost car removed
friend:say('/race stop')
check(alice.gpsState == nil and friend.gpsState == nil, 'race over for everyone')
check(friend.veh[#friend.veh] == 'd:250-0', 'ghost car removed')
check(uiState(alice).race == nil, 'no race in the UI app')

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

-- a race started while we stand on its start line: the box until we are clear of the ghost car's place
alice.M.ui('start', 'loop-1')
local spawns = #friend.veh
friend.labels, friend.lat, friend.lon = {}, A[1] + 5 / 111000, A[2]
for _ = 1, 30 do friend.M.onUpdate(1 / 30, 1 / 30) end
check(#friend.veh == spawns and (friend.labels['ghost Friend'] or 0) > 0, 'no ghost car spawned on top of us: the box meanwhile')

-- a teleport cancels a run
alice:drive({ { A[1] - 0.0005, A[2] }, S }, 20)
alice:stop()
alice:drive({ S, A, B }, 20)
alice.M.onBeamNGEarthTeleported({})
check(lastMsg(alice):find('cancelled'), 'teleport cancels the run')
check(uiState(friend).race.standings[1].run == false, 'and it shows as not running')

-- the data survives a server restart
dofile(SRC .. '/server/main.lua')
alice:say('/race list')
local l = alice.chat[#alice.chat - 1]
check(l:find('loop%-1 %(2%.0 km, 1 checkpoints, by Alice, best 1:39.* by Friend%)'), 'after a restart: ' .. l)

-- stop clears the GPS
alice:say('/race stop')
check(alice.gpsState == nil, '/race stop clears the GPS')

print(fails == 0 and 'ALL PASS' or (fails .. ' FAILED'))
os.exit(fails == 0 and 0 or 1)
