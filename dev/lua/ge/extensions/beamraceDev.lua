-- Dev only, never in beamrace.zip (dev.sh / dev.ps1 link it into the game): server/main.lua runs inside the game, so single
-- player needs no BeamMP server, and both sides reload when their file is saved. The race on is lost then; routes and
-- times stay (in the user folder, settings/beamraceDev/).
local M = {}

local SERVER = '/beamraceServer/main.lua'
local CLIENT = '/lua/ge/extensions/beamrace.lua'
local APP = '/ui/modules/apps/BeamRace/app.js'
local DATA = 'settings/beamraceDev/'
local NAME = 'Dev'

local server                      -- { env, events = { [event] = function name }, timer = { event, every, left } }
local handlers = {}               -- the client's brc* event handlers
local orig, mine = {}, {}         -- BeamMP's globals, and ours over them
local stamps, poll = {}, 0

local function msg(text)
  log('I', 'beamraceDev', text)
  if ui_message then ui_message(text, 6, 'beamraceDev', 'flag') end
end

local function inMP()             -- (a real session has a real server: hands off)
  local net = rawget(_G, 'MPCoreNetwork')
  return net and net.isMPSession and net.isMPSession()
end
local function ours(name) return type(name) == 'string' and name:sub(1, 3) == 'brc' and not inMP() end

mine.TriggerServerEvent = function(name, data)
  if not ours(name) then return orig.TriggerServerEvent and orig.TriggerServerEvent(name, data) end
  local fn = server and server.env[server.events[name]]
  if fn then fn(0, data) end
end
-- (BeamMP gets every handler too: the client registers once, in single player, and a BeamMP session joined later has to
-- reach it; else the real server's events went nowhere and a race started there never loaded)
mine.AddEventHandler = function(name, fn, ...)
  if type(name) == 'string' and name:sub(1, 3) == 'brc' then handlers[name] = fn end
  if orig.AddEventHandler then return orig.AddEventHandler(name, fn, ...) end
end

-- (again if BeamMP set its own after us; true: the client has to register anew)
local function install()
  local changed = false
  for name, fn in pairs(mine) do
    local now = rawget(_G, name)
    if now ~= fn then
      orig[name] = now
      rawset(_G, name, fn)
      changed = true
    end
  end
  return changed
end

-- the file's chunk, or nil (and the version running stays) if it does not compile
local function compile(path)
  local src = readFile(path)
  local chunk, err = loadstring(src or '', '@' .. path)
  if not (src and chunk) then return msg('BeamRace dev: ' .. path .. ': ' .. tostring(err or 'not found')) end
  return chunk
end

local function loadServer()
  local chunk = compile(SERVER)
  if not chunk then return end
  local s = { events = {} }
  local env = setmetatable({}, { __index = _G })
  s.env = env
  env.MP = {
    RegisterEvent = function(e, fn) s.events[e] = fn end,
    CreateEventTimer = function(e, ms) s.timer = { event = e, every = ms / 1000, left = 0 } end,
    GetPlayerName = function() return NAME end,
    GetPlayers = function() return { [0] = NAME } end,
    SendChatMessage = function(_, text) msg(text) end,
    TriggerClientEvent = function(_, e, data) if handlers[e] then handlers[e](data) end end,
  }
  env.Util = { JsonEncode = jsonEncode, JsonDecode = jsonDecode }
  env.FS = { CreateDirectory = function(d) FS:directoryCreate(DATA .. d, true) end }
  env.io = { open = function(path, mode)       -- (the shipped presets from the linked plugin folder, the rest our store)
    return io.open(path:match('/presets%.json$') and '/beamraceServer/presets.json' or DATA .. path, mode)
  end }
  env.os = {
    time = os.time,
    remove = function(path) return FS:removeFile(DATA .. path) end,
    rename = function(a, b) return FS:renameFile(DATA .. a, DATA .. b) end,
  }
  setfenv(chunk, env)
  local ok, err = pcall(chunk)
  if not ok then return msg('BeamRace dev: server: ' .. tostring(err)) end
  server = s
end

local function loadClient()
  if not compile(CLIENT) then return end
  extensions.reload('beamrace')
  setExtensionUnloadMode('beamrace', 'manual')
end

-- (size too: the modification time counts whole seconds)
local function changed(path)
  local st = FS:stat(path)
  local now = st and (tostring(st.modtime) .. ':' .. tostring(st.filesize))
  local before = stamps[path]
  stamps[path] = now
  return before ~= nil and now ~= nil and now ~= before
end

function M.onExtensionLoaded()
  install()
  FS:directoryCreate(DATA .. 'Resources/Server/BeamRace', true)
  for _, path in ipairs({ SERVER, CLIENT, APP }) do changed(path) end
  loadServer()
  loadClient()
end

-- the end-to-end check, on demand: beamraceDev.e2e() from the game's Lua console or its MCP server, in BeamNG.Earth
-- single player; beamraceDev.e2eResult then says running / PASS / FAIL. A real race on a real road (Tenerife, ~1 min)
-- in the fixture's car (beamraceDev/e2e.json): saved from GPS stops, started, lined up, GO, then a human run replayed by
-- BeamNG's script AI (positions over time, real physics) over the checkpoint and the finish, its crash after the line,
-- Stop; checks the record, the ghost at the finish and again with the run past it.
local E2E = 'e2e'
local FIXTURE = '/beamraceDev/e2e.json'
local e2e, seen, trigger                  -- the run (a coroutine resumed each frame), the app's last state, guihooks'
M.e2eResult = nil

local function dist(la1, lo1, la2, lo2)
  return math.sqrt(((la2 - la1) * 111320) ^ 2 + ((lo2 - lo1) * 111320 * math.cos(math.rad(la1))) ^ 2)
end
local function stored(file)
  local src = readFile(DATA .. 'Resources/Server/BeamRace/' .. file)
  return src and jsonDecode(src)
end
local function ghostLen()                 -- box samples (5 a second) of the record run's ghost
  local d = stored('data.json')
  local e = d and d.routes[E2E] and d.routes[E2E].top and d.routes[E2E].top[1]
  local g = e and stored('ghosts/' .. E2E .. '.' .. e.id .. '.json')
  return g and type(g.d) == 'string' and select(2, g.d:gsub(';', '')) + 1 or 0
end
local function car(cmd)                   -- a Lua command to our car
  local id = be:getPlayerVehicleID(0)
  if id and id >= 0 then be:queueObjectLua(id, cmd) end
end
local function pause(seconds)
  while seconds > 0 do seconds = seconds - coroutine.yield() end
end
local function wait(what, cond, seconds)  -- (a timeout fails the run, named by what it waited for)
  msg('BeamRace e2e: ' .. what .. ' ...')
  while not cond() do
    seconds = seconds - coroutine.yield()
    if seconds <= 0 then error('timed out waiting for: ' .. what, 0) end
  end
end
local function state() return seen and seen.state end

local function run()
  local a, br = rawget(_G, 'beamngEarth_api'), rawget(_G, 'beamrace')
  local fx = jsonDecode(readFile(FIXTURE) or 'null')
  if not (a and a.ready() and br) then error('BeamNG.Earth loaded, in single player', 0) end
  if type(fx) ~= 'table' then error('no fixture at ' .. FIXTURE, 0) end
  br.ui('stop')
  br.ui('delete', E2E)                    -- (a fresh route: the first run is its record, with a ghost)
  core_vehicles.replaceVehicle(fx.car.model, { config = fx.car.config })
  wait('the car', function()
    local v = getPlayerVehicle(0)
    return v and v:getJBeamFilename() == fx.car.model
  end, 30)
  a.teleport(fx.from[1], fx.from[2], 'BeamRace e2e')
  wait('the road loaded', function()
    local p, lp = a.pose(), package.loaded['beamngEarth/loadprogress']
    return p and dist(p.lat, p.lon, fx.from[1], fx.from[2]) < 30 and not (a.rebasing and a.rebasing())
      and not (lp and lp.active())
  end, 90)
  -- (from: where the car is, the GPS's start; it drops that stop within 40 m of the car, a frame later)
  local pts = { { lat = fx.from[1], lon = fx.from[2] } }
  for i, s in ipairs(fx.stops) do pts[i + 1] = { lat = s[1], lon = s[2] } end
  a.gpsSetRoute(pts)
  wait('the GPS stops', function() local g = a.gps() return g and #(g.waypoints or {}) == #fx.stops - 1 end, 10)
  br.ui('save', E2E)
  wait('the route saved', function()
    local d = stored('data.json')
    local r = d and d.routes and d.routes[E2E]
    return r and r.v == 2 and #r.points == #fx.stops
  end, 10)
  br.ui('start', E2E)
  wait('lined up', function() return state() == 'loading' or state() == 'countdown' end, 10)
  wait('the countdown', function() return state() == 'countdown' or state() == 'running' end, 60)
  wait('GO', function() return state() == 'running' end, 10)
  -- the human run from GO (the fixture's box ghost: lat, lon, alt every 0.2 s, from the same grid place)
  -- ponytail: game coordinates taken once; a BeamNG.Earth rebase during the run would move them (none on 500 m)
  local path = {}
  for la, lo, al in fx.d:gmatch('([^,;]+),([^,;]+),([^,;]+),[^;]+') do
    local x, y, z = a.toGame(tonumber(la), tonumber(lo), tonumber(al))
    path[#path + 1] = { x = x, y = y, z = z, t = #path * 0.2 }
  end
  car('ai.startFollowing(' .. serialize(path) .. ', 0, 1, "never")')
  wait('the finish', function() return state() == 'done' end, fx.t + 20)
  local r = stored('data.json').routes[E2E]
  local t = r.best and r.best.by == NAME and r.best.t
  if not (t and #r.best.splits == #fx.stops - 2) then error('no record with its checkpoint: ' .. jsonEncode(r.best), 0) end
  if math.abs(t - fx.t) > 3 then error(string.format('%.2f s, the human run %.2f s: the replay went off', t, fx.t), 0) end
  local atFinish = ghostLen()
  if math.abs(atFinish - t / 0.2) > 5 then error(string.format('ghost at the finish: %d samples for %.1f s', atFinish, t), 0) end
  pause(#path * 0.2 - t + 1)              -- (the replay's run past the finish, its crash: then Stop, as the human did)
  car('ai.setMode("disabled")')
  br.ui('stop')
  local tail = ghostLen()
  if tail < atFinish + 25 then error(string.format('Stop sent no ghost past the finish: %d samples', tail), 0) end
  br.ui('delete', E2E)
  return string.format('PASS: %.2f s (the human run %.2f s), ghost %d samples at the finish, %d with the run past it',
    t, fx.t, atFinish, tail)
end

function M.e2e()
  if e2e then return 'already running' end
  trigger, seen = guihooks.trigger, nil
  guihooks.trigger = function(name, data, ...)
    if name == 'BeamRaceState' then seen = data end
    return trigger(name, data, ...)
  end
  e2e, M.e2eResult = coroutine.create(run), 'running'
  return 'started: see beamraceDev.e2eResult'
end

local function e2eStep(dt)
  local ok, res = coroutine.resume(e2e, dt)
  if ok and coroutine.status(e2e) ~= 'dead' then return end
  e2e, guihooks.trigger = nil, trigger
  if not ok then                          -- (let go of the car; the route stays to look at)
    car('ai.setMode("disabled")')
    if rawget(_G, 'beamrace') then beamrace.ui('stop') end
  end
  M.e2eResult = ok and res or ('FAIL: ' .. tostring(res))
  msg('BeamRace e2e: ' .. M.e2eResult)
end

function M.onUpdate(dtReal)
  if inMP() then return end
  if e2e then e2eStep(dtReal) end
  if install() then loadClient() end
  local t = server and server.timer
  if t then
    t.left = t.left - dtReal
    if t.left <= 0 then
      t.left = t.every
      local fn = server.env[server.events[t.event]]
      if fn then fn() end
    end
  end
  poll = poll - dtReal
  if poll > 0 then return end
  poll = 0.5
  -- polled: the game's own file watcher does not look through the links into the repo
  local s, c = changed(SERVER), changed(CLIENT)
  if s or c then
    loadServer()
    loadClient()
    msg('BeamRace dev: reloaded')
  end
  if changed(APP) and reloadUI then reloadUI() end
end

function M.onExtensionUnloaded()
  for name, fn in pairs(mine) do
    if rawget(_G, name) == fn then rawset(_G, name, orig[name]) end
  end
end

return M
