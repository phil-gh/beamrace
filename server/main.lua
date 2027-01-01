-- BeamRace (server plugin): shared routes, one race at a time for everyone, a scoreboard of the best runs and their ghosts.
-- Players use the BeamRace UI app or type /race commands in chat; the client mod (beamrace.zip in Resources/Client)
-- does the driving side. Data: data.json (routes and times) and ghosts/<route>.<run id>.json beside this file.
local DIR = 'Resources/Server/BeamRace'
local DATA = DIR .. '/data.json'
local CHUNK = 16000              -- bytes of ghost data per message (the client's too)
local GHOST_MAX_BYTES = 3000000  -- box track + real-car recording (~1.2 KB a second): ~35 min
local MAX_POINTS = 11            -- BeamNG.Earth's GPS takes 11 stops at most
local MAX_GATES = 64             -- a shipped route (the client gives the GPS its next stops, a window at a time)
local R = 25                     -- m: the client's checkpoint radius
local SPAWN_MAX = 200            -- m: the spawn point at most this far from the start line
local LOAD_MAX = 30              -- s: the countdown starts then, ready or not
local RUN_KEEP = 20              -- s: a run going longer is not thrown away by someone else's start
local MAX_LINE = 400             -- points of a route's road line, for the app's map
local DESC_MAX = 500             -- characters of a route's description
local TOP = 5                    -- runs on a route's scoreboard, each with its ghost (a driver may hold several)
local TIMING = 2                 -- times are from a standing start at GO (older ones ran from the start line: dropped)
-- a route's points: spawn point, start line, checkpoints..., finish line (v = 2; a route saved before has no spawn
-- point and is not raced: save it again)

local db = { routes = {}, timing = TIMING }
local shipped = {}               -- name -> { title, line, desc } of presets.json (never in data.json: an update changes them)
local pending = {}               -- pid -> the ghost being received { id, n, parts, got }
local active = nil               -- the race on now: { id, name, rev, by, waiting = { [pid] }, deadline, runs = {
local starts = 0                 --   [player] = { cp, t, run, best } } }
local up = {}                    -- pids whose client mod has talked to us: a start waits only for those
local replay = nil               -- a record run replayed for everyone now: { by = pid, name } (no race meanwhile)

local function encode(t) return Util.JsonEncode(t) end
local function decode(s)
  if type(s) ~= 'string' then return nil end
  local ok, d = pcall(Util.JsonDecode, s)
  return ok and type(d) == 'table' and d or nil
end
local function readFile(path)
  local f = io.open(path, 'rb')
  if not f then return nil end
  local t = f:read('*a')
  f:close()
  return t
end
local function writeFile(path, text)        -- (a tmp file and a rename: a crash never leaves half a file)
  local f = io.open(path .. '.tmp', 'wb')
  if not f then return print('[BeamRace] cannot write ' .. path) end
  f:write(text)
  f:close()
  os.remove(path)
  os.rename(path .. '.tmp', path)
end
local function save() writeFile(DATA, encode(db)) end
local function ghostPath(name, id) return DIR .. '/ghosts/' .. name .. (id and '.' .. id or '') .. '.json' end
local function dropGhosts(name, r)          -- (the route gone, replaced or its times dropped)
  for _, e in ipairs(r.top or {}) do os.remove(ghostPath(name, e.id)) end
  os.remove(ghostPath(name))                -- (a ghost from before the scoreboard)
  r.top = {}
end

local function say(pid, text) MP.SendChatMessage(pid, '[race] ' .. text) end
local function fmt(s) return string.format('%d:%06.3f', math.floor(s / 60), s % 60) end
-- (a route's name is its ghost's file name: none of Windows's device names, which no file may have)
local DEVICES = { con = true, prn = true, aux = true, nul = true }
local function validName(s)
  if not (type(s) == 'string' and #s >= 1 and #s <= 24 and s:match('^[%w_%-]+$')) then return false end
  local l = s:lower()
  return not (DEVICES[l] or l:match('^com%d$') or l:match('^lpt%d$'))
end
local function num(x, lo, hi) return type(x) == 'number' and x == x and x >= lo and x <= hi end
local function dist(lat1, lon1, lat2, lon2)
  local k = math.pi / 180
  local x = (lon2 - lon1) * k * math.cos((lat1 + lat2) * 0.5 * k)
  local y = (lat2 - lat1) * k
  return 6371000 * math.sqrt(x * x + y * y)
end

local function describe(name, r)
  local km = r.dist and string.format('%.1f km, ', r.dist / 1000) or ''
  local best = r.best and string.format(', best %s by %s', fmt(r.best.t), r.best.by) or ', no times yet'
  if r.v ~= 2 then return name .. ' (old: save it again with a spawn point and a start line)' end
  return string.format('%s (%s%d checkpoints, by %s%s)', name, km, #r.points - 3, r.by, best)
end

-- what the UI app shows: the routes, and the race on now with its standings (finished by best time, then the others
-- by checkpoints passed and the time at the last one)
local function stateMsg()
  local routes = {}
  for name, r in pairs(db.routes) do
    local v2, top = r.v == 2, {}
    for i, e in ipairs(r.top) do top[i] = { by = e.by, t = e.t, date = e.date } end
    routes[#routes + 1] = { name = name, title = r.kind and shipped[name] and shipped[name].title, rev = r.rev, by = r.by, cps = #r.points - 3, dist = r.dist, old = not v2,
      spawn = v2 and r.points[1] or nil, start = v2 and r.points[2] or nil,
      best = r.best and { by = r.best.by, t = r.best.t }, kind = r.kind, top = top }
  end
  table.sort(routes, function(a, b) return a.name < b.name end)
  local race
  if active then
    local list = {}
    for who, e in pairs(active.runs) do list[#list + 1] = { name = who, cp = e.cp, t = e.t, run = e.run, best = e.best } end
    table.sort(list, function(a, b)
      if (a.best ~= nil) ~= (b.best ~= nil) then return a.best ~= nil end
      if a.best then return a.best < b.best end
      if a.cp ~= b.cp then return a.cp > b.cp end
      return a.t < b.t
    end)
    race = { name = active.name, by = active.by, cps = #db.routes[active.name].points - 3, standings = list }
  end
  return encode({ routes = routes, race = race })
end
local function broadcast(pid) MP.TriggerClientEvent(pid or -1, 'brcState', stateMsg()) end

-- what the app's route overview shows of one route, asked for one at a time (too big for every brcState): its road line
-- (none stored: the stops joined straight), the stops from the start line on, its description, whether pid may edit it
local function sendInfo(pid, name)
  local r = db.routes[name]
  if not r then return end
  local own = r.kind and shipped[name] or r
  local stops = {}
  for i = r.v == 2 and 2 or 1, #r.points do stops[#stops + 1] = r.points[i] end
  MP.TriggerClientEvent(pid, 'brcInfo', encode({ name = name, rev = r.rev, stops = stops, line = own.line or stops,
    desc = own.desc or '', mine = not r.kind and r.by == MP.GetPlayerName(pid) }))
end

-- the description, by the route's creator
local function onDesc(pid, d)
  local r = d and type(d.name) == 'string' and db.routes[d.name]
  if not (r and type(d.desc) == 'string' and #d.desc <= DESC_MAX * 4) then return end
  if r.kind or r.by ~= MP.GetPlayerName(pid) then return say(pid, 'only its creator describes ' .. d.name) end
  local text = d.desc:gsub('\r', ''):gsub('%c', function(c) if c ~= '\n' then return ' ' end end):match('^%s*(.-)%s*$')
  if select(2, text:gsub('[^\128-\191]', '')) > DESC_MAX then
    return say(pid, 'a description has ' .. DESC_MAX .. ' characters at most')
  end
  r.desc = text ~= '' and text or nil
  save()
  for id in pairs(MP.GetPlayers() or {}) do sendInfo(id, d.name) end
end

-- the road the creator's GPS planned for the route just saved: from the start line to the finish
local function onLine(pid, d)
  local r = d and type(d.name) == 'string' and db.routes[d.name]
  if not (r and not r.kind and r.by == MP.GetPlayerName(pid) and type(d.line) == 'table' and #d.line >= 2
          and #d.line <= MAX_LINE) then return end
  local line = {}
  for i, p in ipairs(d.line) do
    if not (type(p) == 'table' and num(p[1], -90, 90) and num(p[2], -180, 180)) then return end
    line[i] = { p[1], p[2] }
  end
  local a, b, start, finish = line[1], line[#line], r.points[2], r.points[#r.points]
  if dist(a[1], a[2], start[1], start[2]) > 100 or dist(b[1], b[2], finish[1], finish[2]) > 100 then return end
  r.line = line
  if not r.dist and num(d.dist, 0, 1e7) then r.dist = d.dist end
  save()
  broadcast()
  for id in pairs(MP.GetPlayers() or {}) do sendInfo(id, d.name) end
end

-- a scoreboard run's ghost as sent (k: its place, 1 the record): its data, the number of chunks and their meta, or nil
local function ghostData(name, r, k)
  local e = r.top[k or 1]
  local g = e and decode(readFile(ghostPath(name, e.id)))
  local data = g and type(g.d) == 'string' and #g.d > 0 and encode({ d = g.d, car = g.car, rs = g.rs })
  if not data then return nil, 0 end
  local n = math.ceil(#data / CHUNK)
  return data, n, { by = g.by, t = g.t, splits = g.splits, n = n }
end
local function sendGhost(pid, data, n)
  for i = 1, n do
    MP.TriggerClientEvent(pid, 'brcGhost', encode({ i = i, n = n, d = data:sub((i - 1) * CHUNK + 1, i * CHUNK) }))
  end
end

-- everyone to the start: in a random order behind the start line; each gets the route and the record run's ghost
local function lineUp(name, r, by)
  starts = starts + 1
  active = { id = starts, name = name, rev = r.rev, by = by, runs = {}, waiting = {}, deadline = os.time() + LOAD_MAX }
  local order = {}
  for pid in pairs(MP.GetPlayers() or {}) do order[#order + 1] = pid end
  for i = #order, 2, -1 do
    local j = math.random(i)
    order[i], order[j] = order[j], order[i]
  end
  local data, n, meta = ghostData(name, r)
  -- (cut: a run must beat it for the scoreboard, so only then is its ghost sent up)
  local load = { id = starts, name = name, rev = r.rev, points = r.points, cut = #r.top >= TOP and r.top[TOP].t or nil,
    ghost = meta, gps = r.gps }
  for slot, pid in ipairs(order) do
    -- (not one still loading the mods, or without them: it would hold everyone for LOAD_MAX)
    active.waiting[pid] = up[pid]
    load.slot = slot
    MP.TriggerClientEvent(pid, 'brcLoad', encode(load))
    sendGhost(pid, data, n)
  end
end

-- a scoreboard run replayed (k: its place): script AI drives it in the asking player's car (swapped for the run's); for
-- everyone, the others are brought there to watch from that car
local function replayRun(pid, name, r, all, k)
  if active then return say(pid, 'a race is on: replays are for when there is none') end
  if replay then return say(pid, 'a replay for everyone is on (/race stop ends it)') end
  local data, n, meta = ghostData(name, r, k)
  if not data then return say(pid, name .. ' has no run ' .. (k and '#' .. k .. ' ' or '') .. 'to replay') end
  local me = MP.GetPlayerName(pid)
  local msg, slot = { name = name, points = r.points, ghost = meta, driver = me, all = all, gps = r.gps }, 1
  for p in pairs(all and MP.GetPlayers() or { [pid] = me }) do
    msg.drive = p == pid
    if not msg.drive then slot = slot + 1 end
    msg.slot = msg.drive and 1 or slot           -- (behind the driven car, as on the grid)
    MP.TriggerClientEvent(p, 'brcReplay', encode(msg))
    sendGhost(p, data, n)
  end
  if all then
    replay = { by = pid, name = name }
    local which = (k or 1) == 1 and 'the record run' or string.format('run #%d (%s)', k, meta.by)
    say(-1, me .. ' replays ' .. which .. ' on ' .. name .. ' for everyone (/race stop ends it)')
  end
end
local function endReplay()
  replay = nil
  MP.TriggerClientEvent(-1, 'brcStop', '')
end

-- the countdown, once all have loaded or LOAD_MAX is over
local function checkGo()
  if not (active and active.waiting) then return end
  if next(active.waiting) and os.time() < active.deadline then return end
  active.waiting = nil
  MP.TriggerClientEvent(-1, 'brcGo', encode({ id = active.id }))
end
local function onReady(pid, d)
  if not (active and active.waiting and d and d.id == active.id) then return end
  active.waiting[pid] = nil
  checkGo()
end

local function endRace(why)
  if not active then return end
  active = nil
  MP.TriggerClientEvent(-1, 'brcStop', '')
  say(-1, why)
end

local HELP = {
  '/race list - the routes;  /race top NAME - a scoreboard',
  '/race save NAME - plan it on the map first: stop 1 the spawn point, stop 2 the start line, more stops checkpoints,',
  '  the destination the finish (save before driving there: a stop reached is gone)',
  '/race NAME - everyone is lined up behind the start line, held till 3-2-1-GO (again: a new start)',
  '/race stop - end the race (or a replay);  /race ghost - ghost car / box / off;  /race delete NAME',
  '/race replay NAME [N] - the record run (or the scoreboard\'s Nth), driven again by script AI;',
  '  /race replayall NAME [N] - the same, everyone watching',
  'or use the BeamRace UI app (UI apps: add "BeamRace")',
}

local function command(pid, cmd, arg)
  local name, k = arg:lower(), nil
  if cmd == 'replay' or cmd == 'replayall' then      -- (NAME N: the scoreboard's Nth run)
    local nm, place = name:match('^(%S+)%s+(%d+)$')
    if nm then name, k = nm, tonumber(place) end
  end
  if cmd == '' or cmd == 'help' then
    for _, l in ipairs(HELP) do say(pid, l) end
  elseif cmd == 'state' then
    broadcast(pid)
  elseif cmd == 'hello' then                         -- (a client mod that just started; a race on: in at the next start)
    broadcast(pid)
  elseif cmd == 'info' then                          -- (the app's route overview)
    sendInfo(pid, name)
  elseif cmd == 'export' then                        -- (the app's Export: the client makes the string)
    local r = db.routes[name]
    if r and not r.kind and r.v == 2 then
      MP.TriggerClientEvent(pid, 'brcExport', encode({ name = name, points = r.points, line = r.line, dist = r.dist,
        desc = r.desc }))
    end
  elseif cmd == 'list' then
    local names = {}
    for n in pairs(db.routes) do names[#names + 1] = n end
    table.sort(names)
    if #names == 0 then say(pid, 'no routes yet: /race save NAME') end
    for _, n in ipairs(names) do say(pid, describe(n, db.routes[n])) end
  elseif cmd == 'save' then
    if not validName(name) then return say(pid, 'a name of letters, digits, - and _ (24 at most), e.g. /race save ring-1') end
    MP.TriggerClientEvent(pid, 'brcSave', name)
  elseif cmd == 'replayend' then                     -- (the driver's client: the replayed run is over)
    if replay and replay.by == pid then endReplay() end
  elseif cmd == 'stop' or cmd == 'cancel' then
    if replay then
      say(-1, MP.GetPlayerName(pid) .. ' ended the replay')
      endReplay()
    elseif active then
      endRace(MP.GetPlayerName(pid) .. ' ended the race on ' .. active.name)
      broadcast()
    else
      MP.TriggerClientEvent(pid, 'brcStop', '')
    end
  elseif cmd == 'ghost' then
    MP.TriggerClientEvent(pid, 'brcGhostToggle', '')
  elseif cmd == 'go' or cmd == 'start' or cmd == 'all' or cmd == 'top' or cmd == 'delete' or cmd == 'replay'
      or cmd == 'replayall' then
    local r = db.routes[name]
    if not r then return say(pid, 'no route "' .. arg .. '" (/race list)') end
    if cmd == 'top' then
      say(pid, describe(name, r))
      for i, e in ipairs(r.top) do say(pid, string.format('%d. %s  %s', i, fmt(e.t), e.by)) end
    elseif cmd == 'delete' and r.kind then
      say(pid, name .. ' ships with BeamRace: it cannot be deleted')
    elseif cmd == 'delete' then
      if active and active.name == name then endRace('the race on ' .. name .. ' ended: its route was deleted') end
      dropGhosts(name, r)
      db.routes[name] = nil
      save()
      say(-1, MP.GetPlayerName(pid) .. ' deleted ' .. name)
      broadcast()
    elseif r.v ~= 2 then
      say(pid, name .. ' was saved before spawn points: save it again')
    elseif cmd == 'replay' or cmd == 'replayall' then
      replayRun(pid, name, r, cmd == 'replayall', k)
    elseif replay then
      say(pid, 'a replay for everyone is on: /race stop ends it')
    else                                             -- (a race on or not: a new start, whoever asks ...)
      local me = MP.GetPlayerName(pid)
      for who, e in pairs(active and active.runs or {}) do   -- (... unless it would throw away another's run)
        if e.run and who ~= me and os.time() - (e.since or 0) > RUN_KEEP then
          return say(pid, who .. ' is still driving: wait for their finish (or /race stop ends the race for everyone)')
        end
      end
      lineUp(name, r, me)
      say(-1, active.by .. ' started a race on ' .. name .. ' for everyone')
      broadcast()
      checkGo()
    end
  elseif db.routes[cmd] then
    command(pid, 'go', cmd)
  else
    say(pid, 'unknown: /race ' .. cmd .. ' (/race help)')
  end
end

-- a route from a player's GPS (after /race save)
local function onRoute(pid, d)
  if not (d and validName(d.name) and type(d.points) == 'table') then return end
  if db.routes[d.name] and db.routes[d.name].kind then
    return say(pid, d.name .. ' ships with BeamRace: save yours under another name')
  end
  local pts = d.points
  if #pts < 3 or #pts > MAX_POINTS then
    return say(pid, string.format('a route has 3 to %d stops (spawn point, start line, checkpoints, finish)', MAX_POINTS))
  end
  local far = false
  for i, p in ipairs(pts) do
    if not (type(p) == 'table' and num(p[1], -90, 90) and num(p[2], -180, 180)) then return end
    pts[i] = { p[1], p[2] }
  end
  for i = 3, #pts do
    if dist(pts[i][1], pts[i][2], pts[2][1], pts[2][2]) > 2 * R then far = true end
  end
  if not far then return say(pid, 'that route never leaves the start line: add a stop or a destination further away') end
  local ds = dist(pts[1][1], pts[1][2], pts[2][1], pts[2][2])
  if ds < 3 or ds > SPAWN_MAX then
    return say(pid, string.format('the spawn point (stop 1) must be 3 to %d m before the start line (stop 2), not %.0f m',
      SPAWN_MAX, ds))
  end
  if active and active.name == d.name then endRace('the race on ' .. d.name .. ' ended: its route was replaced') end
  local old = db.routes[d.name]
  if old then dropGhosts(d.name, old) end
  db.routes[d.name] = { v = 2, by = MP.GetPlayerName(pid), rev = (old and old.rev or 0) + 1, points = pts,
    dist = num(d.dist, 0, 1e7) and d.dist or nil, desc = old and old.desc, times = {}, top = {} }
  save()
  say(-1, (old and 'replaced: ' or 'new route: ') .. describe(d.name, db.routes[d.name]) .. '  (/race ' .. d.name .. ')')
  broadcast()
  return true
end

-- a route from another player's export string: checked as a saved one is; never over an existing route (its times)
local function onImport(pid, d)
  if not (d and validName(d.name)) then return end
  local base = d.name:lower()
  local name, i = base, 1
  while db.routes[name] do
    i = i + 1
    name = base:sub(1, 23 - #tostring(i)) .. '-' .. i
  end
  if not onRoute(pid, { name = name, points = d.points, dist = d.dist }) then return end
  if d.desc then onDesc(pid, { name = name, desc = d.desc }) end
  if d.line then onLine(pid, { name = name, line = d.line }) end
end

-- a player's run in the race on: left the start (cp 0), passed checkpoint cp, or gave up (cp -1); only from this
-- start (id): one still on its way from the start before must not land in the new standings
local function onProgress(pid, d)
  if not (active and d and d.id == active.id and d.route == active.name and d.rev == active.rev and num(d.cp, -1, MAX_GATES)
          and num(d.t, 0, 86400)) then return end
  local who = MP.GetPlayerName(pid)
  local e = active.runs[who] or {}
  active.runs[who] = e
  e.cp, e.t, e.run = math.max(d.cp, 0), d.cp < 0 and 0 or d.t, d.cp >= 0
  if d.cp == 0 then e.since = os.time() end
  broadcast()
end

-- a scoreboard run's ghost, after its result: at the finish, and again with the run past it (the client's TAIL)
-- { d = box track "lat,lon,alt,hdg;...", car = real-car recording or nil, rs = s into the run the car was reset }
local function onGhost(pid, d)
  if not (d and type(d.id) == 'string' and num(d.n, 1, math.ceil(GHOST_MAX_BYTES / CHUNK)) and num(d.i, 1, d.n)
          and d.i % 1 == 0 and d.n % 1 == 0 and type(d.d) == 'string' and #d.d <= CHUNK and type(d.route) == 'string'
          and num(d.t, 1, 86400)) then return end
  local p = pending[pid]
  if not p or p.id ~= d.id then p = { id = d.id, n = d.n, parts = {}, got = 0 } pending[pid] = p end
  if not p.parts[d.i] then p.parts[d.i], p.got = d.d, p.got + 1 end
  if p.got < p.n then return end
  pending[pid] = nil
  local r, who, g = db.routes[d.route], MP.GetPlayerName(pid), decode(table.concat(p.parts))
  local e                                   -- (a run on the scoreboard only: by them, of that time)
  for _, x in ipairs(r and d.rev == r.rev and r.top or {}) do if x.by == who and x.t == d.t then e = x end end
  if not (e and type(g) == 'table' and type(g.d) == 'string' and g.d:match('^[%d%.,;%-]*$')) then return end
  local rs = type(g.rs) == 'table' and #g.rs <= 1000 and g.rs or nil
  for _, v in ipairs(rs or {}) do if not num(v, 0, 86400) then rs = nil break end end
  writeFile(ghostPath(d.route, e.id), encode({ by = who, t = d.t, splits = e.splits, d = g.d,
    car = type(g.car) == 'table' and g.car or nil, rs = rs }))
end

local function onResult(pid, d)
  local r = d and type(d.route) == 'string' and db.routes[d.route]
  if not r or d.rev ~= r.rev then return say(pid, 'that route changed while you drove: result not counted') end
  local s = d.splits
  if not (r.v == 2 and num(d.t, 1, 86400) and type(s) == 'table' and #s == #r.points - 2) then return end
  for i, v in ipairs(s) do
    if not (num(v, 0, d.t + 0.001) and (i == 1 or v >= s[i - 1])) then return end
  end
  local who = MP.GetPlayerName(pid)
  local prev, record, place = r.times[who], not r.best or d.t < r.best.t, nil
  if not prev or d.t < prev.t then r.times[who] = { t = d.t, splits = s, date = os.time() } end
  if #r.top < TOP or d.t < r.top[#r.top].t then          -- (onto the scoreboard: its ghost follows, onGhost)
    r.seq = (r.seq or 0) + 1
    local e = { id = r.seq, by = who, t = d.t, splits = s, date = os.time() }
    r.top[#r.top + 1] = e
    table.sort(r.top, function(a, b) return a.t < b.t end)
    while #r.top > TOP do os.remove(ghostPath(d.route, table.remove(r.top).id)) end
    for i, x in ipairs(r.top) do if x == e then place = i end end
  end
  if record then
    r.best = { by = who, t = d.t, splits = s }
    r.dist = num(d.dist, 0, 1e7) and d.dist or r.dist     -- (the record run's distance driven)
  end
  save()
  if active and active.id == d.id and active.name == d.route and active.rev == r.rev then   -- (the time counts anyway)
    local e = active.runs[who] or {}
    active.runs[who] = e
    e.cp, e.t, e.run, e.best = #r.points - 2, d.t, false, math.min(e.best or d.t, d.t)
  end
  local note = record and 'new record!' or (prev and d.t < prev.t) and 'personal best'
    or prev and string.format('+%.3f on their best', d.t - prev.t) or 'first time'
  if place and not record then note = note .. ', #' .. place .. ' of the top ' .. TOP end
  say(-1, string.format('%s: %s in %s (%s)', who, d.route, fmt(d.t), note))
  broadcast()
end

-- BeamMP wiring -----------------------------------------------------------------------------------------------------

local function guard(fn, pid, data)
  local ok, err = pcall(fn, pid, decode(data))
  if not ok then print('[BeamRace] ' .. tostring(err)) end
end
function BR_onRoute(pid, data) guard(onRoute, pid, data) end
function BR_onGhost(pid, data) guard(onGhost, pid, data) end
function BR_onResult(pid, data) guard(onResult, pid, data) end
function BR_onProgress(pid, data) guard(onProgress, pid, data) end
function BR_onCmd(pid, data)                         -- (the UI app: { c = command, a = argument }, as /race c a)
  up[pid] = true                                     -- (hello at the mod's start, state from the app)
  guard(function(p, d)
    if d and type(d.c) == 'string' then command(p, d.c:lower(), type(d.a) == 'string' and d.a or '') end
  end, pid, data)
end
function BR_onImport(pid, data) guard(onImport, pid, data) end
function BR_onDesc(pid, data) guard(onDesc, pid, data) end
function BR_onLine(pid, data) guard(onLine, pid, data) end
function BR_onReady(pid, data) up[pid] = true guard(onReady, pid, data) end
function BR_onTick() checkGo() end
function BR_onLeave(pid)
  local e = active and active.runs[MP.GetPlayerName(pid)]
  if e then e.run = false end                        -- (gone: no longer a run in the way of a start)
  pending[pid], up[pid] = nil, nil
  if active and active.waiting then active.waiting[pid] = nil checkGo() end
  if replay and replay.by == pid then endReplay() end
end
function BR_onJoin(pid)
  local n = 0
  for _ in pairs(db.routes) do n = n + 1 end
  say(pid, string.format('BeamRace: %d route%s. /race help', n, n == 1 and '' or 's'))
  if active then
    say(pid, 'a race on ' .. active.name .. ' is on: you are in at the next start')
    broadcast(pid)
  end
end
function BR_onChat(pid, name, message)
  if type(message) ~= 'string' or not (message == '/race' or message:sub(1, 6) == '/race ') then return end
  local cmd, arg = message:match('^/race%s*(%S*)%s*(.-)%s*$')
  local ok, err = pcall(command, pid, cmd:lower(), arg)
  if not ok then print('[BeamRace] ' .. tostring(err)) say(pid, 'that went wrong, see the server log') end
  return 1                                           -- (not shown in chat)
end

pcall(FS.CreateDirectory, DIR .. '/ghosts')
do
  local d = decode(readFile(DATA))
  if d and type(d.routes) == 'table' then db = d end
end
if db.timing ~= TIMING then                           -- (the routes stay)
  for name, r in pairs(db.routes) do
    r.times, r.best = {}, nil
    dropGhosts(name, r)
  end
  db.timing = TIMING
  save()
end
local moved = false
for name, r in pairs(db.routes) do                    -- (from before the scoreboard: the record its first run)
  if not r.top then
    r.top, moved = {}, true
    if r.best then
      r.seq, r.top[1] = 1, { id = 1, by = r.best.by, t = r.best.t, splits = r.best.splits,
        date = r.times[r.best.by] and r.times[r.best.by].date }
      os.rename(ghostPath(name), ghostPath(name, 1))
    end
  end
end
if moved then save() end
-- the routes shipped beside this file (presets.json): added if missing, never deleted nor overwritten by players (kind
-- set); one BeamRace changed (a higher rev) replaces our copy, its times and ghosts with it (they were of another course)
do
  local p, added = decode(readFile(DIR .. '/presets.json')), false
  for name, r in pairs(p and type(p.routes) == 'table' and p.routes or {}) do
    local old, rev = db.routes[name], num(r.rev, 1, 1e6) and r.rev or 1
    shipped[name] = { title = r.title, line = r.line, desc = r.desc }
    if (not old or old.kind and rev > old.rev) and validName(name) and type(r.points) == 'table'
        and #r.points >= 3 and #r.points <= MAX_GATES then
      if old then dropGhosts(name, old) end
      db.routes[name] = { v = 2, by = 'BeamRace', rev = rev, points = r.points, dist = r.dist, gps = r.gps, times = {}, top = {},
        kind = r.kind == 'scenic' and 'scenic' or 'road' }    -- (the routes menu's tab; the players' own: none)
      added = true
    end
  end
  if added then save() end
end
math.randomseed(os.time())
MP.RegisterEvent('onChatMessage', 'BR_onChat')
MP.RegisterEvent('onPlayerJoin', 'BR_onJoin')
MP.RegisterEvent('onPlayerDisconnect', 'BR_onLeave')
MP.RegisterEvent('brcRoute', 'BR_onRoute')
MP.RegisterEvent('brcGhost', 'BR_onGhost')
MP.RegisterEvent('brcResult', 'BR_onResult')
MP.RegisterEvent('brcProgress', 'BR_onProgress')
MP.RegisterEvent('brcCmd', 'BR_onCmd')
MP.RegisterEvent('brcReady', 'BR_onReady')
MP.RegisterEvent('brcTick', 'BR_onTick')
MP.RegisterEvent('brcDesc', 'BR_onDesc')
MP.RegisterEvent('brcImport', 'BR_onImport')
MP.RegisterEvent('brcLine', 'BR_onLine')
MP.CreateEventTimer('brcTick', 500)
local n = 0
for _ in pairs(db.routes) do n = n + 1 end
print(string.format('[BeamRace] loaded: %d routes', n))
