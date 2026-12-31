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
mine.AddEventHandler = function(name, fn, ...)
  if not ours(name) then return orig.AddEventHandler and orig.AddEventHandler(name, fn, ...) end
  handlers[name] = fn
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
  env.io = { open = function(path, mode) return io.open(DATA .. path, mode) end }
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
-- single player; beamraceDev.e2eResult then says running / PASS / FAIL. A real race on a real road (Tenerife, ~1 min):
-- saved from GPS stops, started, lined up, GO, the checkpoint, the finish, the ghost and its 30 s past the finish.
local E2E = 'e2e'
local FROM = { 28.21301, -16.66124 }      -- (on the road, 60 m before the spawn point: the GPS drops a stop within 40 m)
local STOPS = { { 28.213221, -16.661804 }, { 28.213429, -16.662368 }, { 28.214052, -16.664061 }, { 28.214744, -16.665943 } }
local e2e, seen, trigger                  -- the run (a coroutine resumed each frame), the app's last state, guihooks'
M.e2eResult = nil

local function dist(la1, lo1, la2, lo2)
  return math.sqrt(((la2 - la1) * 111320) ^ 2 + ((lo2 - lo1) * 111320 * math.cos(math.rad(la1))) ^ 2)
end
local function stored(file)
  local src = readFile(DATA .. 'Resources/Server/BeamRace/' .. file)
  return src and jsonDecode(src)
end
local function ghostLen()                 -- box samples (5 a second)
  local g = stored('ghosts/' .. E2E .. '.json')
  return g and type(g.d) == 'string' and select(2, g.d:gsub(';', '')) + 1 or 0
end
local function input(event, value)
  local id = be:getPlayerVehicleID(0)
  if id and id >= 0 then be:queueObjectLua(id, string.format('input.event(%q, %s, 2)', event, value)) end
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
  local a, br, gps = rawget(_G, 'beamngEarth_api'), rawget(_G, 'beamrace'), package.loaded['beamngEarth/gps']
  if not (a and a.ready() and br and gps and gps.setAutodrive) then error('BeamNG.Earth loaded, in single player', 0) end
  br.ui('stop')
  br.ui('delete', E2E)                    -- (a fresh route: the first run is its record, with a ghost)
  a.teleport(FROM[1], FROM[2], 'BeamRace e2e')
  wait('the road loaded', function()
    local p, lp = a.pose(), package.loaded['beamngEarth/loadprogress']
    return p and dist(p.lat, p.lon, FROM[1], FROM[2]) < 30 and not (a.rebasing and a.rebasing()) and not (lp and lp.active())
  end, 90)
  local pts = { { lat = FROM[1], lon = FROM[2] } }
  for i, s in ipairs(STOPS) do pts[i + 1] = { lat = s[1], lon = s[2] } end
  a.gpsSetRoute(pts)
  wait('the GPS stops', function() local g = a.gps() return g and #(g.waypoints or {}) == #STOPS - 1 end, 10)
  br.ui('save', E2E)
  wait('the route saved', function()
    local d = stored('data.json')
    local r = d and d.routes and d.routes[E2E]
    return r and r.v == 2 and #r.points == #STOPS
  end, 10)
  br.ui('start', E2E)
  wait('lined up', function() return state() == 'loading' or state() == 'countdown' end, 10)
  wait('the countdown', function() return state() == 'countdown' or state() == 'running' end, 60)
  wait('GO', function() return state() == 'running' end, 10)
  gps.setAutodrive(true)
  -- ponytail: autodrive stops ~30 m before the destination (BeamNG.Earth's arrival), so the last bit on the throttle
  wait('autodrive near the finish', function() local g = a.gps() return not g or (g.remaining or 0) < 90 end, 120)
  gps.setAutodrive(false)
  input('parkingbrake', 0) input('brake', 0) input('throttle', 0.6)
  wait('the finish', function() return state() == 'done' end, 30)
  local r = stored('data.json').routes[E2E]
  local t = r.best and r.best.by == NAME and r.best.t
  if not (t and #r.best.splits == #STOPS - 2) then error('no record with its checkpoint: ' .. jsonEncode(r.best), 0) end
  local atFinish = ghostLen()
  if math.abs(atFinish - t / 0.2) > 5 then error(string.format('ghost at the finish: %d samples for %.1f s', atFinish, t), 0) end
  wait('the ghost again, 30 s past the finish', function() return ghostLen() >= (t + 30) / 0.2 - 5 end, 45)
  local tail = ghostLen()
  input('throttle', 0) input('brake', 1)
  local left = 3
  while left > 0 do left = left - coroutine.yield() end
  input('brake', 0)
  br.ui('stop')
  br.ui('delete', E2E)
  return string.format('PASS: %.2f s, ghost %d samples at the finish, %d with the tail', t, atFinish, tail)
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
    local gps = package.loaded['beamngEarth/gps']
    if gps and gps.setAutodrive then gps.setAutodrive(false) end
    input('throttle', 0)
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
