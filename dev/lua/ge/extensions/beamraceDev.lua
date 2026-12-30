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

function M.onUpdate(dtReal)
  if inMP() then return end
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
