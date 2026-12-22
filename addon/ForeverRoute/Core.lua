-- Forever Route: reads your character (level, XP, quest log, completed quests, where you are), asks the planner for the
-- next steps and keeps them current. It plans again whenever something changes: a level up from a dungeon, a quest
-- accepted, finished or handed in, a new zone. Quests that went grey or give too little XP drop out by themselves.

local ADDON, ns = ...
_G.ForeverRoute = ns

local DEFAULT_OPTS = {
  minXpPct = 60, maxAbove = 3, steps = 40, dungeonQuests = false, groupQuests = false, arrow = true, mapPin = true,
  rows = 6, scale = 1, alpha = 0.92, locked = false, minimap = true, minimapAngle = 215, collapsed = false,
  flights = true, hearthstone = true,
  -- 0.4: companion
  townStops = true, learnPace = true, coach = true, eliteQuests = true, itemButton = true,
  autoAccept = false, autoTurnIn = false, autoSell = true, autoRepair = true,
}

ns.steps, ns.summary = {}, nil
local completed = {}
local lastPos = { map = nil, x = 50, y = 50 }
local lastPlanIds, lastLevel = nil, nil

local function msg(text)
  DEFAULT_CHAT_FRAME:AddMessage("|cff4fc3f7Forever Route|r: " .. text)
end
ns.msg = msg

-- Whole numbers for string.format's %d: the game's Lua refuses a number with a fraction there.
function ns.int(n) return math.floor((tonumber(n) or 0) + 0.5) end

-- Runs fn safely. A bug shows once in chat (with where it happened) instead of flooding the game's error counter,
-- and the rest of the addon keeps working.
local reported = {}
function ns.guard(where, fn)
  return function(...)
    local ok, err = pcall(fn, ...)
    if not ok and not reported[where] then
      reported[where] = true
      msg("|cffff6060error in " .. where .. "|r: " .. tostring(err) .. " (shown once; please send this line to the author)")
    end
    return ok
  end
end

local function bitOf(id) return id and id > 0 and 2 ^ (id - 1) or 0 end

-- Completed quests: the game's list, plus what we see handed in this session.
local function loadCompleted()
  completed = {}
  ns.doneScanned = false
  if C_QuestLog and C_QuestLog.GetAllCompletedQuestIDs then
    for _, id in ipairs(C_QuestLog.GetAllCompletedQuestIDs() or {}) do completed[id] = true end
  elseif GetQuestsCompleted then
    local t = GetQuestsCompleted() or {}
    for id in pairs(t) do completed[id] = true end
  end
end

local function isDone(id)
  if completed[id] then return true end
  if C_QuestLog and C_QuestLog.IsQuestFlaggedCompleted and C_QuestLog.IsQuestFlaggedCompleted(id) then
    completed[id] = true
    return true
  end
  return false
end

-- Your quest log: { [quest] = { complete = bool, index = log index } }
local function readLog()
  local log = {}
  local n = (C_QuestLog and C_QuestLog.GetNumQuestLogEntries and C_QuestLog.GetNumQuestLogEntries()) or (GetNumQuestLogEntries and GetNumQuestLogEntries()) or 0
  for i = 1, n do
    local id, header, complete
    if C_QuestLog and C_QuestLog.GetInfo then
      local info = C_QuestLog.GetInfo(i)
      if info then
        id, header = info.questID, info.isHeader
        complete = id and C_QuestLog.IsComplete and C_QuestLog.IsComplete(id)
      end
    else
      local _, _, _, isHeader, _, isComplete, _, questID = GetQuestLogTitle(i)
      id, header, complete = questID, isHeader, isComplete == 1
    end
    if id and id > 0 and not header then log[id] = { complete = complete and true or false, index = i } end
  end
  -- The objective lines of quests still to do: the planner goes to the ones that aren't finished.
  for id, e in pairs(log) do
    if not e.complete then e.objs = ns.objectives(id, e.index) end
  end
  return log
end
ns.readLog = readLog

local function position()
  local map = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
  if map then
    local pos = C_Map.GetPlayerMapPosition(map, "player")
    if pos then
      local x, y = pos:GetXY()
      if x and x > 0 then lastPos = { map = map, x = x * 100, y = y * 100 } end
    end
  end
  return lastPos
end
ns.position = position

-- Flight paths you know, read from the flight map whenever you open it (saved per character).
local function learnTaxi()
  local db = ns.charDB()
  local nodes = ns.data and ns.data.travel and ns.data.travel.nodes or {}
  local found = 0
  if C_TaxiMap and C_TaxiMap.GetAllTaxiNodes then
    local map = (GetTaxiMapID and GetTaxiMapID()) or (C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player"))
    for _, n in ipairs(map and C_TaxiMap.GetAllTaxiNodes(map) or {}) do
      -- state 2 is a flight path you haven't found yet
      if n.nodeID and nodes[n.nodeID] and n.state ~= 2 then db.taxi[n.nodeID] = true; found = found + 1 end
    end
  end
  if found == 0 and NumTaxiNodes and TaxiNodeName then
    for i = 1, NumTaxiNodes() do
      local kind = TaxiNodeGetType and TaxiNodeGetType(i)
      if kind == "CURRENT" or kind == "REACHABLE" then
        local name = (TaxiNodeName(i) or ""):match("^([^,]+)")
        for id, n in pairs(nodes) do if n[7] == name then db.taxi[id] = true; found = found + 1 end end
      end
    end
  end
  if found > 0 then db.taxiLearned = true end
  return found
end
ns.learnTaxi = learnTaxi

local function knownNodes()
  local db = ns.charDB()
  local known = {}
  for id in pairs(db.taxi) do known[id] = true end
  local home = ns.HOME_NODES and ns.HOME_NODES[select(3, UnitRace("player")) or 0]
  if home then known[home] = true end
  return known
end

-- Where your hearthstone takes you. Learned exactly when you bind at an inn or use the hearthstone; until then a flight
-- master with the inn's name stands in.
local HEARTHSTONE = 6948
local function bindName() return GetBindLocation and GetBindLocation() or nil end
local function hearthSpot()
  local db, name = ns.charDB(), bindName()
  if not name then return nil end
  if db.hearth and db.hearth.name == name then return db.hearth end
  local plainName = name:gsub("^The ", "")
  for _, n in pairs(ns.data and ns.data.travel and ns.data.travel.nodes or {}) do
    if n[7] == name or n[7] == plainName then return { map = n[4], x = n[5], y = n[6], name = name } end
  end
  return nil
end
local function rememberHearth()
  local name, p = bindName(), position()
  if name and p.map then ns.charDB().hearth = { map = p.map, x = p.x, y = p.y, name = name } end
end
ns.rememberHearth = rememberHearth
local function hearthCooldown()
  if GetItemCount and GetItemCount(HEARTHSTONE) == 0 then return nil end
  local getCd = GetItemCooldown or (C_Container and C_Container.GetItemCooldown)
  if not getCd then return 0 end
  local start, duration = getCd(HEARTHSTONE)
  if start and start > 0 and duration and duration > 1.5 then return math.max(0, start + duration - GetTime()) end
  return 0
end

-- Stops on the way (flag v): done once you've talked to that NPC, or stood next to the spot.
function ns.viaReached(id)
  local db = ns.charDB()
  if db.via[id] then return end
  db.via[id] = true
  local q = ns.Q and ns.Q[id]
  if q then msg("talked to " .. q.via .. ": now take " .. q.title .. " to " .. q.ender .. ".") end
  ns.RequestReplan("via")
end
local function checkViaTalk()
  local name = UnitName and UnitName("npc")
  if not name or not ns.Q or not ns.log then return end
  for id in pairs(ns.log) do
    local q = ns.Q[id]
    if q and q.via ~= "" and q.via == name then ns.viaReached(id) end
  end
end

function ns.onTaxi() return UnitOnTaxi and UnitOnTaxi("player") and true or false end

-- Taking a flight: remember where it lands (from the route's "Fly to" step). Landing: plan again.
local function controlChanged(lost)
  if lost and ns.onTaxi() then
    local s = ns.steps and ns.steps[1]
    if s and s.kind == "ride" and s.mode == "fly" and s.toMap and s.toX then
      ns.flyingTo = { map = s.toMap, x = s.toX, y = s.toY, name = s.toName }
    else
      ns.flyingTo = nil
    end
  elseif not lost then
    ns.flyingTo = nil
  end
  ns.RequestReplan(lost and "takeoff" or "landed")
end
ns.controlChanged = controlChanged

-- Walking (or riding a boat) away from where the route was planned also means planning again.
local mover = CreateFrame("Frame")
local moverAcc, wasOnTaxi = 0, false
mover:SetScript("OnUpdate", function(_, elapsed)
  moverAcc = moverAcc + elapsed
  if moverAcc < 2 then return end
  moverAcc = 0
  local ok = pcall(function()
    local taxi = ns.onTaxi()
    if wasOnTaxi and not taxi then ns.flyingTo = nil; ns.RequestReplan("landed") end
    wasOnTaxi = taxi
    if taxi or not ns.planPos or not ns.planPos.map or not ns.steps then return end
    local p = position()
    if p.map and ns.yards(ns.planPos.map, ns.planPos.x, ns.planPos.y, p.map, p.x, p.y) > 250 then ns.RequestReplan("moved") end
  end)
  if not ok then moverAcc = -60 end -- something's off with the position API: try again in a minute
end)

-- Your professions and secondary skills: { [skill id] = rank }, from the skill list (names, so English and German).
local SKILL_IDS = {
  Alchemy = 171, Blacksmithing = 164, Enchanting = 333, Engineering = 202, Herbalism = 182, Leatherworking = 165,
  Mining = 186, Skinning = 393, Tailoring = 197, Fishing = 356, Cooking = 185, ["First Aid"] = 129,
  ["Alchimie"] = 171, ["Schmiedekunst"] = 164, ["Verzauberkunst"] = 333, ["Ingenieurskunst"] = 202, ["Kräuterkunde"] = 182,
  ["Lederverarbeitung"] = 165, ["Bergbau"] = 186, ["Kürschnerei"] = 393, ["Schneiderei"] = 197, ["Angeln"] = 356,
  ["Kochkunst"] = 185, ["Erste Hilfe"] = 129,
}
-- Returns the skills, and how the list was read: "full", "partial" (a header is collapsed, so some are hidden) or nil.
local function scanSkills()
  if not (GetNumSkillLines and GetSkillLineInfo) then return nil end
  local skills, seen, collapsed = {}, 0, false
  for i = 1, GetNumSkillLines() or 0 do
    local name, header, expanded, rank = GetSkillLineInfo(i)
    if header then
      if not expanded then collapsed = true end
    else
      seen = seen + 1
      local id = name and SKILL_IDS[name]
      if id then skills[id] = rank or 1 end
    end
  end
  if seen == 0 then return nil end
  return skills, collapsed and "partial" or "full"
end

-- What the planner gets. A full skill list is remembered for this character; with part of the list hidden (a collapsed
-- header) the remembered skills fill the gaps; before the list has ever been read, profession quests are left out
-- (an empty list) rather than shown to someone who can't take them.
local function readSkills()
  local db = ns.charDB()
  local skills, how = scanSkills()
  if how == "full" then
    db.skills = skills
  elseif how == "partial" then
    for id, rank in pairs(db.skills or {}) do if not skills[id] then skills[id] = rank end end
    db.skills = skills
  else
    skills = db.skills or {}
  end
  return skills, how
end
ns.readSkills = readSkills

-- The game's objective lines for a quest in your log: { { text, finished }, ... }
function ns.objectives(questID, index)
  local out = {}
  if C_QuestLog and C_QuestLog.GetQuestObjectives then
    for _, o in ipairs(C_QuestLog.GetQuestObjectives(questID) or {}) do
      if o.text and o.text ~= "" then out[#out + 1] = { text = o.text, finished = o.finished } end
    end
  elseif GetNumQuestLeaderBoards and (index or (ns.log and ns.log[questID])) then
    local idx = index or ns.log[questID].index
    for j = 1, GetNumQuestLeaderBoards(idx) or 0 do
      local text, _, finished = GetQuestLogLeaderBoard(j, idx)
      if text and text ~= "" then out[#out + 1] = { text = text, finished = finished } end
    end
  end
  return out
end

function ns.opts()
  ForeverRouteDB = ForeverRouteDB or {}
  ForeverRouteDB.opts = ForeverRouteDB.opts or {}
  for k, v in pairs(DEFAULT_OPTS) do if ForeverRouteDB.opts[k] == nil then ForeverRouteDB.opts[k] = v end end
  return ForeverRouteDB.opts
end
function ns.charDB()
  ForeverRouteCharDB = ForeverRouteCharDB or {}
  ForeverRouteCharDB.skip = ForeverRouteCharDB.skip or {}
  ForeverRouteCharDB.taxi = ForeverRouteCharDB.taxi or {}
  ForeverRouteCharDB.via = ForeverRouteCharDB.via or {}
  return ForeverRouteCharDB
end
-- Skipping a step. A quest: left out until /fr unskip. Your hearthstone: the route walks or flies instead for the next
-- hour. Any other trip (a flight, boat or zeppelin, or a move to another zone): the route stays out of that zone for 30
-- minutes and finds something closer.
local HEARTH_SKIP, TRIP_SKIP = 3600, 1800
local function now() return (time and time()) or 0 end
function ns.avoidedMaps()
  local db, t, out = ns.charDB(), now(), {}
  for m, untilT in pairs(db.avoid or {}) do
    if untilT > t then out[m] = true else db.avoid[m] = nil end
  end
  return out
end
function ns.hearthSkipLeft()
  local left = (ns.charDB().noHearthUntil or 0) - now()
  return left > 0 and left or 0
end
function ns.SkipStep(s, i)
  if not s then return end
  local db = ns.charDB()
  if s.q then
    ns.skipList()[s.q.id] = true
    msg("skipping " .. s.q.title .. ". /fr unskip brings it back.")
  elseif s.kind == "ride" and s.mode == "hearth" then
    db.noHearthUntil = now() + HEARTH_SKIP
    msg("not using your hearthstone for the next hour. /fr unskip brings it back.")
  elseif s.kind == "ride" or s.kind == "travel" then
    -- Where the trip goes: the first step after the rides.
    local steps, k = ns.steps or {}, i or 1
    for j = 1, #steps do if steps[j] == s then k = j break end end
    local target = s.kind == "travel" and s or nil
    for j = k, #steps do
      if steps[j].kind ~= "ride" then target = steps[j] break end
    end
    local here = ns.position().map
    local m = target and target.map
    if m and m ~= here then
      db.avoid = db.avoid or {}
      db.avoid[m] = now() + TRIP_SKIP
      msg("staying out of " .. ns.mapName(m) .. " for 30 minutes. /fr unskip brings it back.")
    elseif target and target.q then
      ns.skipList()[target.q.id] = true
      msg("skipping " .. target.q.title .. ". /fr unskip brings it back.")
    else
      return
    end
  else
    return
  end
  ns.Replan("skip")
end

function ns.skipList()
  ForeverRouteCharDB = ForeverRouteCharDB or {}
  ForeverRouteCharDB.skip = ForeverRouteCharDB.skip or {}
  return ForeverRouteCharDB.skip
end

-- How many quests you can hold: the game's own number when it says more than 40, else Forever's 40.
local function logSize()
  local n = (C_QuestLog and C_QuestLog.GetMaxNumQuestsCanAccept and C_QuestLog.GetMaxNumQuestsCanAccept()) or MAX_QUESTS
  return math.max(tonumber(n) or 0, 40)
end

-- Planning runs a few milliseconds per frame, never all at once: a plan looks at hundreds of quests and trips, which
-- in one go is long enough to drop a frame. ns.planYield (called by the planner between pieces of work) hands the rest
-- of the work to the next frame once this frame's share is used. Fights pause it.
local job, jobReason, deadline, jobCpu = nil, nil, 0, 0
local inCombat = false
local clock = debugprofilestop
function ns.planYield()
  if job and clock and clock() > deadline and coroutine.running() == job then coroutine.yield() end
end

local function replanNow(reason)
  local Q = ns.LoadQuests()
  ns.LoadExtra()
  local log = readLog()
  -- Only the quests the planner knows about matter. Asking the game about all ~3,000 on every plan was slow, so they're
  -- checked once (at login and on /fr refresh) and kept up to date from hand-ins.
  if not ns.doneScanned then
    local n = 0
    for id in pairs(Q) do
      isDone(id)
      n = n + 1
      if n % 250 == 0 then ns.planYield() end
    end
    ns.doneScanned = true
  end
  local done = completed
  local pos = position()
  -- In flight: plan from where you'll land, not from the air.
  local flying = ns.onTaxi() and ns.flyingTo
  if flying then pos = { map = flying.map, x = flying.x, y = flying.y } end
  ns.planPos = { map = pos.map, x = pos.x, y = pos.y }
  local opts = {}
  for k, v in pairs(ns.opts()) do opts[k] = v end
  opts.skip = ns.skipList()
  opts.avoidMaps = ns.avoidedMaps()
  opts.dungeonRun = ns.charDB().dungeonRun
  local level = UnitLevel("player")
  local state = {
    level = level, xp = UnitXP("player"), xpMax = UnitXPMax("player"),
    classBit = bitOf(select(3, UnitClass("player"))), raceBit = bitOf(select(3, UnitRace("player"))),
    map = pos.map, x = pos.x, y = pos.y, done = done, log = log, opts = opts,
    logSize = logSize(), skills = readSkills(), viaDone = ns.charDB().via, knownNodes = knownNodes(), hearth = hearthSpot(), hearthCooldown = hearthCooldown(),
  }
  -- Your pace, rested XP, what you need in town and quest items in your bags (Coach.lua).
  if ns.CoachState then ns.CoachState(state) end
  -- A skipped hearthstone counts as being on cooldown until the skip runs out.
  if state.hearthCooldown and ns.hearthSkipLeft() > 0 then state.hearthCooldown = math.max(state.hearthCooldown, ns.hearthSkipLeft()) end
  -- The travel network only changes when you learn a flight path, bind your hearthstone, mount up or change a setting.
  local run = state.run or ns.pace(level).r or 7
  local known = {}
  for id in pairs(state.knownNodes or {}) do known[#known + 1] = id end
  table.sort(known)
  local h = state.hearth
  local routerKey = table.concat(known, ",") .. "|" .. (h and (h.map .. ":" .. h.x .. ":" .. h.y) or "") .. "|" .. tostring(opts.flights) .. tostring(opts.hearthstone) .. "|" .. run
  if ns.routerKey ~= routerKey or not ns.router then
    ns.router = ns.NewRouter({ run = run, known = state.knownNodes, hearth = state.hearth, flights = opts.flights, hearthstone = opts.hearthstone })
    ns.routerKey = routerKey
  end
  state.router = ns.router
  local steps, summary = ns.Plan(state)
  -- The best zones and dungeons for your level, shown beside the route. Only worked out again when your level changes
  -- or every few minutes, not on every step.
  local now = GetTime and GetTime() or 0
  if not ns.zones or ns.zonesLevel ~= level or now - (ns.zonesAt or 0) > 300 or reason == "settings" or reason == "opts" then
    ns.zones, ns.zonesLevel, ns.zonesAt = ns.RankZones(state, 5), level, now
    ns.dungeons = ns.DungeonAdvice(state, 3)
  elseif reason == "QUEST_ACCEPTED" or reason == "QUEST_TURNED_IN" or reason == "dungeon" then
    ns.dungeons = ns.DungeonAdvice(state, 3)
  end
  -- A planned dungeon run ends when none of its quests are left to do.
  local db = ns.charDB()
  if db.dungeonRun and summary.run then
    local left = false
    for _, id in ipairs(summary.run.quests) do if not done[id] then left = true break end end
    if not left then db.dungeonRun = nil; msg(summary.run.name .. ": all its quests are done, back to the normal route.") end
  end

  -- After a level up, say which planned quests dropped out (grey or too little XP now).
  local ids = {}
  for _, s in ipairs(steps) do if s.q then ids[s.q.id] = true end end
  if lastPlanIds and lastLevel and level > lastLevel then
    local dropped = {}
    for id in pairs(lastPlanIds) do
      local q = Q[id]
      if not ids[id] and not done[id] and not log[id] and q and not ns.worth(q, level, opts) then dropped[#dropped + 1] = q.title end
    end
    if #dropped > 0 then
      table.sort(dropped)
      msg(string.format("level %d: dropped %d quest%s that are too low now: %s", level, #dropped, #dropped == 1 and "" or "s",
        table.concat(dropped, ", ", 1, math.min(#dropped, 6)) .. (#dropped > 6 and ", ..." or "")))
      if ns.Toast then ns.Toast(string.format("Level %d: %d quest%s too low now, dropped from the route", level, #dropped, #dropped == 1 and "" or "s")) end
    end
  end
  lastPlanIds, lastLevel = ids, level
  ns.steps, ns.summary, ns.log, ns.routeIds = steps, summary, log, ids
  if ns.UpdateUI then ns.UpdateUI() end
  if ns.OnPlanned then ns.OnPlanned() end
end

-- Runs a slice of the plan: up to ns.planBudget milliseconds (default 4) per frame.
local runner = CreateFrame("Frame")
local function slice()
  local co = job
  if not co then runner:Hide() return end
  if inCombat then return end
  local t0 = clock and clock() or 0
  deadline = t0 + (ns.planBudget or 4)
  local ok, err = coroutine.resume(co)
  local ms = clock and (clock() - t0) or 0
  jobCpu = jobCpu + ms
  ns.perf = ns.perf or { n = 0, total = 0, max = 0, slice = 0 }
  local pf = ns.perf
  pf.slice = math.max(pf.slice or 0, ms)
  if not ok then
    if job == co then job = nil; runner:Hide() end
    msg("couldn't plan (" .. tostring(err) .. ")")
  elseif coroutine.status(co) == "dead" then
    if job == co then job = nil; runner:Hide() end
    pf.n, pf.total, pf.last, pf.max = pf.n + 1, pf.total + jobCpu, jobCpu, math.max(pf.max, jobCpu)
    pf.reasons = pf.reasons or {}
    pf.reasons[jobReason or "?"] = (pf.reasons[jobReason or "?"] or 0) + 1
  end
end
runner:SetScript("OnUpdate", slice)
runner:Hide()
ns.planRunner = runner

-- Plan again: starts a new plan (dropping one that's half done) and does this frame's share of it right away.
function ns.Replan(reason)
  if not ns.data then return end
  job, jobReason, jobCpu = coroutine.create(replanNow), reason, 0
  local co = job
  -- the first resume passes the reason in
  local t0 = clock and clock() or 0
  deadline = t0 + (ns.planBudget or 4)
  local ok, err = coroutine.resume(co, reason)
  jobCpu = clock and (clock() - t0) or 0
  ns.perf = ns.perf or { n = 0, total = 0, max = 0, slice = 0 }
  local pf = ns.perf
  pf.slice = math.max(pf.slice or 0, jobCpu)
  if not ok then
    job = nil
    msg("couldn't plan (" .. tostring(err) .. ")")
  elseif coroutine.status(co) == "dead" then
    job = nil
    pf.n, pf.total, pf.last, pf.max = pf.n + 1, pf.total + jobCpu, jobCpu, math.max(pf.max, jobCpu)
    pf.reasons = pf.reasons or {}
    pf.reasons[reason or "?"] = (pf.reasons[reason or "?"] or 0) + 1
  else
    runner:Show()
  end
end
function ns.Planning() return job ~= nil end

-- Several events often come together: plan once, a moment later.
local pending = false
local deferred = nil
function ns.RequestReplan(reason)
  -- Planning takes a few milliseconds of the game's time: never while you fight. It runs when the fight ends.
  if inCombat or (InCombatLockdown and InCombatLockdown()) then deferred = reason; return end
  if pending then return end
  pending = true
  C_Timer.After(0.4, function()
    pending = false
    ns.guard("planning", ns.Replan)(reason)
  end)
end

local f = CreateFrame("Frame")
f:RegisterEvent("PLAYER_LOGIN")
f:RegisterEvent("PLAYER_ENTERING_WORLD")
f:RegisterEvent("PLAYER_LEVEL_UP")
f:RegisterEvent("QUEST_ACCEPTED")
f:RegisterEvent("QUEST_TURNED_IN")
f:RegisterEvent("QUEST_REMOVED")
f:RegisterEvent("QUEST_LOG_UPDATE")
f:RegisterEvent("ZONE_CHANGED_NEW_AREA")
-- Travel: flight paths you know, and where your hearthstone goes. Some clients lack an event: register what exists.
for _, ev in ipairs({ "TAXIMAP_OPENED", "HEARTHSTONE_BOUND", "UNIT_SPELLCAST_SUCCEEDED", "GOSSIP_SHOW", "QUEST_GREETING", "QUEST_DETAIL",
  "PLAYER_CONTROL_LOST", "PLAYER_CONTROL_GAINED", "SKILL_LINES_CHANGED", "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED" }) do pcall(f.RegisterEvent, f, ev) end
local logThrottle, logLater = 0, false
-- The quest log fires an update on every kill and loot. Only a quest added, removed or finished, or one of its objectives
-- finished, changes the route, not "3/12 -> 4/12". Read at most once a second (and once more when a burst ends).
local function checkLog()
  local now = GetTime()
  if now - logThrottle < 1 then
    if not logLater then
      logLater = true
      C_Timer.After(1.1, function() logLater = false; ns.guard("quest log", checkLog)() end)
    end
    return
  end
  logThrottle = now
  local log = readLog()
  local ids = {}
  for id, e in pairs(log) do
    local o = ""
    for _, ob in ipairs(e.objs or {}) do o = o .. (ob.finished and "1" or "0") end
    ids[#ids + 1] = id .. (e.complete and "c" or o)
  end
  table.sort(ids)
  local sig = table.concat(ids, ",")
  if ns.OnLogRead then ns.OnLogRead(log) end
  if sig ~= ns.logSig then ns.logSig = sig; ns.RequestReplan("QUEST_LOG_UPDATE") end
end
f:SetScript("OnEvent", ns.guard("events", function(_, event, a1, ...)
  if event == "PLAYER_LOGIN" then
    ns.opts(); ns.skipList()
    if not ns.data then
      msg("no quest data found. Build the addon with its data (see the README), or download the release zip.")
      return
    end
    loadCompleted()
    if ns.CreateUI then ns.CreateUI() end
    msg(string.format("%d Horde quests from ForeverDB.net (built %s). Type /fr to show or hide the route.", ns.data.quests or 0, ns.data.built or "?"))
  elseif event == "TAXIMAP_OPENED" then
    local db = ns.charDB()
    local first = not db.taxiLearned
    local n = learnTaxi()
    if first and n > 0 then msg(string.format("learned your %d flight paths; the route uses them now.", n)) end
    ns.RequestReplan(event)
  elseif event == "GOSSIP_SHOW" or event == "QUEST_GREETING" or event == "QUEST_DETAIL" then
    checkViaTalk()
  elseif event == "PLAYER_CONTROL_LOST" or event == "PLAYER_CONTROL_GAINED" then
    controlChanged(event == "PLAYER_CONTROL_LOST")
  elseif event == "HEARTHSTONE_BOUND" then
    rememberHearth(); ns.RequestReplan(event)
  elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
    -- Hearthstone used: where you land is where it goes.
    if a1 == "player" and select(2, ...) == 8690 then
      C_Timer.After(5, function() rememberHearth(); ns.RequestReplan("hearth") end)
    end
  elseif event == "QUEST_TURNED_IN" then
    if a1 then completed[a1] = true end
    if a1 then ns.charDB().via[a1] = nil end
    ns.RequestReplan(event)
  elseif event == "QUEST_LOG_UPDATE" then
    checkLog()
  elseif event == "PLAYER_REGEN_DISABLED" then
    inCombat = true
  elseif event == "PLAYER_REGEN_ENABLED" then
    inCombat = false
    if deferred then local r = deferred; deferred = nil; ns.RequestReplan(r) end
  else
    ns.RequestReplan(event)
  end
end))

-- /fr commands
SLASH_FOREVERROUTE1, SLASH_FOREVERROUTE2 = "/fr", "/foreverroute"
SlashCmdList.FOREVERROUTE = ns.guard("/fr", function(input)
  local cmd, rest = (input or ""):lower():match("^%s*(%S*)%s*(.-)%s*$")
  local o = ns.opts()
  if cmd == "" or cmd == "show" or cmd == "hide" then
    if ns.ToggleUI then ns.ToggleUI(cmd) end
  elseif cmd == "skip" then
    if ns.steps[1] then ns.SkipStep(ns.steps[1], 1) else ns.Replan("skip") end
  elseif cmd == "unskip" then
    local db = ns.charDB()
    db.skip, db.avoid, db.noHearthUntil = {}, {}, nil
    msg("skipped quests, zones and your hearthstone are back in the route.")
    ns.Replan("unskip")
  elseif cmd == "minxp" and tonumber(rest) then
    o.minXpPct = math.max(10, math.min(100, tonumber(rest)))
    msg("leaving out quests worth less than " .. o.minXpPct .. "% of their XP (100% = up to 5 levels below you).")
    ns.Replan("opts")
  elseif cmd == "above" and tonumber(rest) then
    o.maxAbove = math.max(0, math.min(6, tonumber(rest)))
    msg("taking quests up to " .. o.maxAbove .. " levels above you.")
    ns.Replan("opts")
  elseif cmd == "dungeons" or cmd == "group" or cmd == "arrow" or cmd == "pin" then
    local key = ({ dungeons = "dungeonQuests", group = "groupQuests", arrow = "arrow", pin = "mapPin" })[cmd]
    o[key] = not o[key]
    msg(cmd .. " " .. (o[key] and "on" or "off"))
    ns.Replan("opts")
  elseif cmd == "options" or cmd == "settings" or cmd == "config" then
    if ns.ToggleSettings then ns.ToggleSettings() end
  elseif cmd == "room" then
    o.makeRoom = not (o.makeRoom ~= false)
    msg(o.makeRoom and "with a full quest log, far quests that pay less get an abandon step to make room for a hub's quests."
      or "never suggesting abandoning quests to make room.")
    ns.Replan("opts")
  elseif cmd == "zones" then
    ns.zones = nil; ns.Replan("zones")
    if not ns.zones or #ns.zones == 0 then msg("no zone has 4 or more worthwhile quests for you right now.") return end
    msg("best zones for level " .. UnitLevel("player") .. " (XP per hour while questing there):")
    for i, z in ipairs(ns.zones) do
      msg(string.format("%d. %s: %d quests, %s XP (%.1f levels), ~%s XP/h%s", i, z.name, ns.int(z.n), ns.int(z.xp), z.levels,
        ns.int(z.rate), z.travel and string.format(", %d min away", ns.int(z.travel / 60 + 0.5)) or ""))
    end
  elseif cmd == "dungeon" or cmd == "dungeons?" then
    local db = ns.charDB()
    if rest == "off" or rest == "stop" then
      db.dungeonRun = nil
      msg("no dungeon planned: back to the normal route.")
      ns.Replan("dungeon")
      return
    end
    ns.dungeons = ns.DungeonAdvice and ns.dungeons
    local list = ns.dungeons or {}
    local n = tonumber(rest)
    if n and list[n] then
      db.dungeonRun = list[n].dungeon.area
      msg("planning " .. list[n].dungeon.name .. ": its quests join the route, then the run. /fr dungeon off stops it.")
      ns.Replan("dungeon")
      return
    end
    if #list == 0 then msg("no dungeon with quests for you at this level (that the data knows).") return end
    msg("dungeons worth running at your level (/fr dungeon <number> plans one):")
    for i, d in ipairs(list) do
      local pick = {}
      for _, q in ipairs(d.pickups) do pick[#pick + 1] = q.title end
      msg(string.format("%d. %s (mobs %d-%d): %d quests, %s XP%s", i, d.dungeon.name, ns.int(d.dungeon.lo), ns.int(d.dungeon.hi), #d.quests,
        ns.int(d.xp), #pick > 0 and (". Pick up: " .. table.concat(pick, ", ")) or ""))
    end
  elseif cmd == "pace" then
    local p = ns.paceDB()
    if rest == "reset" then
      ns.charDB().pace = nil
      msg("your pace is forgotten: back to ForeverDB's averages.")
      ns.Replan("opts")
      return
    end
    msg(string.format("objectives take you %d%% of ForeverDB's average time (%d timed). Running speed %s. /fr pace reset forgets it.",
      ns.int(p.mul * 100), ns.int(p.n), p.run and string.format("%.1f yd/s", p.run) or "not measured yet"))
    local rate, ttl = ns.XpRate()
    if rate then msg(string.format("%d XP per hour over the last hour of play: level up in about %d min.", ns.int(rate), ns.int(ttl / 60))) end
  elseif cmd == "talents" or cmd == "talent" then
    local t = ns.NextTalent()
    if not t then msg("no talent points to spend.")
    elseif t.name then msg(string.format("next talent: %s (%d/%d), from %s. /fr learn takes it.", t.name, ns.int(t.rank + 1), ns.int(t.target), t.guide))
    else msg(string.format("%d talent point%s to spend; no talent order for your class yet.", ns.int(t.free), t.free == 1 and "" or "s")) end
    if t and t.note then msg(t.note) end
  elseif cmd == "learn" then
    ns.LearnNextTalent()
  elseif cmd == "trained" then
    ns.charDB().trainedAt = UnitLevel("player")
    msg("noted: you've trained your spells for level " .. UnitLevel("player") .. ".")
    ns.Replan("opts")
  elseif cmd == "auto" then
    o.autoAccept = not o.autoAccept
    o.autoTurnIn = o.autoAccept
    msg(o.autoAccept and "auto accept and hand-in on (hold Shift to stop it at an NPC)." or "auto accept and hand-in off.")
  elseif cmd == "skills" then
    local skills, how = readSkills()
    local EN = { [182] = "Herbalism", [186] = "Mining", [393] = "Skinning", [171] = "Alchemy", [164] = "Blacksmithing",
      [333] = "Enchanting", [202] = "Engineering", [165] = "Leatherworking", [197] = "Tailoring", [356] = "Fishing",
      [185] = "Cooking", [129] = "First Aid" }
    local list = {}
    for id, rank in pairs(skills) do list[#list + 1] = (EN[id] or id) .. " " .. rank end
    table.sort(list)
    msg("professions I can see: " .. (#list > 0 and table.concat(list, ", ") or "none") .. " (" .. (how == "full" and "from your skill list"
      or how == "partial" and "part of your skill list is collapsed, the rest remembered" or "skill list not readable, using what I remembered") .. ")")
  elseif cmd == "perf" then
    local pf = ns.perf
    if not pf or pf.n == 0 then msg("no plans timed yet.") return end
    local r = {}
    for k, v in pairs(pf.reasons or {}) do r[#r + 1] = k .. " " .. v end
    table.sort(r)
    msg(string.format("%d plans: last %.0f ms, average %.0f ms, slowest %.0f ms of work, spread over frames (at most %.1f ms in one frame). Why: %s",
      ns.int(pf.n), pf.last or 0, pf.total / pf.n, pf.max, pf.slice or 0, table.concat(r, ", ")))
  elseif cmd == "refresh" then
    loadCompleted(); ns.Replan("refresh")
  elseif cmd == "reset" then
    ForeverRouteDB = nil; ForeverRouteCharDB = nil
    ns.opts(); ns.skipList(); loadCompleted(); ns.Replan("reset")
    if ns.ResetUI then ns.ResetUI() end
    msg("settings reset.")
  else
    msg("/fr  show or hide | /fr options  settings window | /fr skip  skip the current step (quest, hearthstone or trip) | /fr unskip | /fr minxp 60  lowest XP % worth doing | /fr zones  best zones for your level | /fr room  abandon far quests for a full hub on/off | /fr skills |"
      .. " /fr above 3  levels above you | /fr dungeons | /fr group | /fr arrow | /fr pin | /fr refresh | /fr reset")
    msg("companion: /fr dungeon  dungeons worth running (/fr dungeon 1 plans it, off stops) | /fr pace  your pace and XP/h | /fr talents | /fr learn |"
      .. " /fr trained  you've visited your trainer | /fr auto  auto accept and hand-in")
  end
end)
