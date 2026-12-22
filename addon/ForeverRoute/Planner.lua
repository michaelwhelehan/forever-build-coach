-- Forever Route planner: turns ForeverDB's quest data and your character's state into the next steps of a route.
-- Pure Lua (no game API), so it runs in the tests too. Core.lua gathers the state and calls ns.Plan.

local _, ns = ...

local floor, sqrt, huge = math.floor, math.sqrt, math.huge

-- Classic's XP to the next level (1..59). WoW Forever may differ: the game's own number is used for your current level.
local XP_TO_LEVEL = {
  400, 900, 1400, 2100, 2800, 3600, 4500, 5400, 6500, 7600, 8800, 10100, 11400, 12900, 14400, 16000, 17700, 19400, 21300,
  23200, 25200, 27300, 29400, 31700, 34000, 36400, 38900, 41400, 44300, 47400, 50800, 54500, 58600, 62800, 67100, 71600,
  76100, 80800, 85700, 90700, 95800, 101000, 106300, 111800, 117500, 123200, 129100, 135100, 141200, 147500, 153900,
  160400, 167100, 173900, 180800, 187900, 195000, 202300, 209800,
}
ns.XP_TO_LEVEL = XP_TO_LEVEL
local MAX_LEVEL = 60
local LOG_SIZE = 40 -- WoW: Forever lets you hold 40 quests (Classic: 20); state.logSize overrides
local HUB_YARDS = 45 -- stops this close together count as one place
local NEAR_YARDS = 1600 -- quests to pick up without counting a zone change
local ROOM_YARDS = 400 -- the quest givers of the hub you're at
local FAR_SECONDS = 600 -- a quest in your log this far away can make room for a hub's quests
local LOCAL_SECONDS = 150 -- closer than this (travel time) counts as where you are
local AREA_YARDS = 1500 -- work this close (as the crow flies, so a quick flight doesn't count) is the area you're questing in
local ZONE_SWITCH = 1.15 -- another zone has to be this much better per second to leave
local HEARTH_COOLDOWN = 3600
-- Capitals: quest givers and hand-ins, not places to level.
local CITIES = { [1453] = true, [1454] = true, [1455] = true, [1456] = true, [1457] = true, [1458] = true }
ns.CITIES = CITIES


-- ForeverDB's quest XP reduction for a quest d levels below you: d<=5 100%, 6 80%, 7 60%, 8 40%, 9 20%, 10+ 10%.
local function xpRatio(playerLevel, questLevel)
  local d = playerLevel - questLevel
  if d <= 5 then return 1 end
  if d >= 10 then return 0.1 end
  return 1 - (d - 5) * 0.2
end
ns.xpRatio = xpRatio

-- Classic's grey level: quests this many levels or more below you are grey.
function ns.greyBelow(level)
  if level <= 5 then return level end
  if level <= 39 then return level - floor(level / 10) - 5 end
  return level - floor(level / 5) - 1
end

local function words(s)
  local t = {}
  for w in (s or ""):gmatch("%d+") do t[#t + 1] = tonumber(w) end
  return t
end

-- Parse Data.lua's quest strings once.
function ns.LoadQuests()
  if ns.Q then return ns.Q end
  local Q, excl = {}, {}
  local Y, n = ns.planYield, 0
  for id, s in pairs(ns.data and ns.data.q or {}) do
    n = n + 1
    if Y and n % 50 == 0 then Y() end
    local f, i = {}, 0
    for p in (s .. "|"):gmatch("(.-)|") do i = i + 1; f[i] = p end
    local q = {
      id = id, title = f[1], lv = tonumber(f[2]), min = tonumber(f[3]), cls = tonumber(f[4]), races = tonumber(f[5]),
      pre = words(f[6]), any = words(f[7]), excl = tonumber(f[8]),
      sm = tonumber(f[9]), sx = tonumber(f[10]), sy = tonumber(f[11]),
      em = tonumber(f[12]), ex = tonumber(f[13]), ey = tonumber(f[14]),
      om = tonumber(f[15]), ox = tonumber(f[16]), oy = tonumber(f[17]),
      xp = tonumber(f[18]) or 0, effort = tonumber(f[19]) or 0, flags = f[20] or "", kind = f[21] or "",
      giver = f[22] or "", ender = f[23] or "", exclTo = words(f[24]), via = f[25] or "",
      skill = tonumber((f[26] or ""):match("^(%d+)")), skillMin = tonumber((f[26] or ""):match(":(%d+)")) or 1,
    }
    Q[id] = q
    if q.excl and q.excl > 0 then
      excl[q.excl] = excl[q.excl] or {}
      table.insert(excl[q.excl], id)
    end
  end
  ns.Q, ns.exclGroups = Q, excl
  return Q
end

-- Data from DataExtra.lua (QuestieDB): each objective's spot, elite mobs, a quest's usable item, town services, grinding
-- spots and dungeons. Parsed once; quests get .objs, .nspot, .elite, .mobTop and .useItem.
function ns.LoadExtra()
  if ns.X then return ns.X end
  local Q = ns.LoadQuests()
  local e = ns.extra or {}
  local X = { svc = {}, grind = {}, dungeons = {}, byArea = {}, dq = {}, istart = e.istart or {} }
  -- QuestieDB puts some spots on a continent map: move them to the zone map they're in, for the arrow and the map pin.
  local function zoneSpot(m, x, y)
    local d = ns.data and ns.data.maps and ns.data.maps[m]
    if d and d[5] > 20000 and ns.mapAt then
      local c, X1, Y1 = ns.world(m, x, y)
      if c then
        local zm, zx, zy = ns.mapAt(c, X1, Y1)
        if zm then return zm, zx, zy end
      end
    end
    return m, x, y
  end
  local Y, n = ns.planYield, 0
  for _, q in pairs(Q) do
    n = n + 1
    if Y and n % 300 == 0 then Y() end
    if q.om and q.om > 0 then q.om, q.ox, q.oy = zoneSpot(q.om, q.ox, q.oy) end
  end
  for id, s in pairs(e.qx or {}) do
    n = n + 1
    if Y and n % 300 == 0 then Y() end
    local q = Q[id]
    if q then
      local fl, top, use, objs = s:match("^(%a*)|(%d+)|(%d+)|(.*)$")
      q.elite = fl == "e"
      q.mobTop = tonumber(top) or 0
      q.useItem = (tonumber(use) or 0) > 0 and tonumber(use) or nil
      local list, n = {}, 0
      for o in (objs or ""):gmatch("[^;]+") do
        local name, m, x, y = o:match("^(.-)~(%d+)~([%d.]+)~([%d.]+)$")
        if name then
          m, x, y = tonumber(m), tonumber(x), tonumber(y)
          if m > 0 then m, x, y = zoneSpot(m, x, y) end
          list[#list + 1] = { name = name, lname = name:lower(), map = m, x = x, y = y }
          if m > 0 then n = n + 1 end
        end
      end
      -- Per-objective spots only for quests with no stop on the way (flag v) and at least one known spot.
      if n > 0 and not q.flags:find("v") then q.objs, q.nspot = list, n end
    end
  end
  for i, s in ipairs(e.svc or {}) do
    if Y and i % 60 == 0 then Y() end
    local kinds, m, x, y, name = s:match("^(%w*)|(%d+)~([%d.]+)~([%d.]+)|(.*)$")
    if kinds then
      local v = { kinds = kinds, cls = tonumber(kinds:match("T(%d+)")), r = kinds:find("r") ~= nil, i = kinds:find("i") ~= nil,
        f = kinds:find("f") ~= nil, v = kinds:find("v") ~= nil, name = name }
      v.map, v.x, v.y = zoneSpot(tonumber(m), tonumber(x), tonumber(y))
      v.wc, v.wX, v.wY = ns.world(v.map, v.x, v.y)
      if v.wc then X.svc[#X.svc + 1] = v end
    end
  end
  for L, s in pairs(e.grind or {}) do
    if Y then Y() end
    local list = {}
    for o in s:gmatch("[^;]+") do
      local name, m, x, y, lo, hi, n = o:match("^(.-)~(%d+)~([%d.]+)~([%d.]+)~(%d+)~(%d+)~(%d+)$")
      if name then
        local gm, gx, gy = zoneSpot(tonumber(m), tonumber(x), tonumber(y))
        list[#list + 1] = { name = name, map = gm, x = gx, y = gy, lo = tonumber(lo), hi = tonumber(hi), n = tonumber(n) }
      end
    end
    X.grind[L] = list
  end
  for _, d in ipairs(e.dungeons or {}) do
    local D = { area = d[1], name = d[2], lo = d[3], hi = d[4], map = d[5], x = d[6], y = d[7], quests = {} }
    for id in (d[8] or ""):gmatch("%d+") do
      id = tonumber(id)
      if Q[id] then D.quests[#D.quests + 1] = id; X.dq[id] = D end
    end
    X.dungeons[#X.dungeons + 1] = D
    X.byArea[D.area] = D
  end
  ns.X = X
  return X
end

-- Which of a quest's objectives are still to do: { [objective index] = true }, from the game's objective lines (matched
-- by name), or all of them for a quest you're about to take. nil: do it as one step at the quest's objective spot.
local function leftObjectives(q, gameObjs)
  if not q.objs then return nil end
  local left = {}
  if gameObjs and #gameObjs > 0 then
    local matched = false
    for _, go in ipairs(gameObjs) do
      local t = (go.text or ""):lower()
      for i, o in ipairs(q.objs) do
        if t:find(o.lname, 1, true) then
          matched = true
          if not go.finished and o.map > 0 then left[i] = true end
        end
      end
    end
    if not matched then return nil end
  else
    for i, o in ipairs(q.objs) do if o.map > 0 then left[i] = true end end
  end
  if next(left) == nil then return nil end
  return left
end
ns.leftObjectives = leftObjectives

local function count(t) local n = 0 for _ in pairs(t) do n = n + 1 end return n end

local function hasBit(mask, b)
  return mask == 0 or floor(mask / b) % 2 == 1
end

-- World position (yards) of a point on a map, from ForeverDB's map edges. nil when the map isn't known.
local function world(m, x, y)
  local d = ns.data and ns.data.maps and ns.data.maps[m]
  if not d or d[1] < 0 then return nil end
  return d[1], d[2] - y / 100 * d[4], d[3] - x / 100 * d[5]
end
ns.world = world

-- Yards between two points, or a big number between continents.
local function yards(m1, x1, y1, m2, x2, y2)
  if not m1 or not m2 or m1 == 0 or m2 == 0 then return 2000 end
  if m1 == m2 then
    local d = ns.data.maps[m1]
    if d then
      local dx, dy = (x2 - x1) / 100 * d[5], (y2 - y1) / 100 * d[4]
      return sqrt(dx * dx + dy * dy)
    end
  end
  local c1, a1, b1 = world(m1, x1, y1)
  local c2, a2, b2 = world(m2, x2, y2)
  if not c1 or not c2 then return 2500 end
  if c1 ~= c2 then return 6000 end -- a zeppelin ride and the walks to and from it
  local da, db = a2 - a1, b2 - b1
  return sqrt(da * da + db * db)
end
ns.yards = yards

local function mapName(m)
  local d = ns.data and ns.data.maps and ns.data.maps[m]
  return (d and d[6] ~= "" and d[6]) or ("map " .. tostring(m))
end
ns.mapName = mapName

local function pace(level)
  local p = ns.data and ns.data.pace or {}
  return p[floor(level / 5)] or p[0] or { c = 30, i = 20, o = 20, r = 7 }
end

-- Classic's XP for killing a mob of your level (WoW Forever may differ).
local function killXp(level) return 45 + 5 * level end
ns.pace = pace

local function xpToLevel(sim)
  if sim.level == sim.realLevel and sim.realXpMax and sim.realXpMax > 0 then return sim.realXpMax end
  return XP_TO_LEVEL[sim.level] or huge
end

-- Can the character take quest q now (ignoring whether it's worth it)?
local function available(q, sim, opts, static)
  if not static and (sim.done[q.id] or sim.log[q.id]) then return false end
  if opts.skip[q.id] then return false end
  if q.kind == "i" and not (sim.bag and sim.bag[q.id]) then return false end -- starts from an item you loot (unless it's in your bags)
  if q.min > sim.level then return false end
  -- Needs a profession you don't have (Root Samples: Herbalism). Without the game's skill list, assume you have it.
  if q.skill and sim.skills and (sim.skills[q.skill] or 0) < q.skillMin then return false end
  if not hasBit(q.cls, sim.classBit) then return false end
  if q.races ~= 0 and q.races % 256 ~= 255 and not hasBit(q.races, sim.raceBit) then return false end
  local run = opts.runSet and opts.runSet[q.id]
  if q.flags:find("[dr]") and not opts.dungeonQuests and not run then return false end
  if q.flags:find("g") and not opts.groupQuests and not run then return false end
  if q.elite and opts.eliteQuests == false and not run then return false end
  if static then return true end -- what can't change while you play: the rest depends on your quests
  for _, p in ipairs(q.pre) do if not sim.done[p] then return false end end
  if #q.any > 0 then
    local ok = false
    for _, p in ipairs(q.any) do if sim.done[p] then ok = true break end end
    if not ok then return false end
  end
  for _, o in ipairs(q.exclTo) do if sim.done[o] or sim.log[o] then return false end end
  if q.excl and q.excl > 0 then
    for _, o in ipairs(ns.exclGroups[q.excl] or {}) do
      if o ~= q.id and (sim.done[o] or sim.log[o]) then return false end
    end
  end
  return true
end
ns.available = available

-- Is it worth doing at this level? (Not grey, enough XP left, not too far above you.)
local function worth(q, level, opts)
  if q.lv > level + opts.maxAbove then return false end
  if q.lv < ns.greyBelow(level) and not opts.greyQuests then return false end
  return xpRatio(level, q.lv) * 100 >= opts.minXpPct
end
ns.worth = worth

local function objectiveSpot(q)
  if q.om and q.om > 0 then return q.om, q.ox, q.oy end
  if q.effort > 0 then return q.em, q.ex, q.ey end
  return nil
end

local function copySet(t)
  local c = {}
  for k, v in pairs(t) do c[k] = v end
  return c
end

local DEFAULTS = { minXpPct = 60, maxAbove = 3, steps = 40, dungeonQuests = false, groupQuests = false, greyQuests = false }
local ELITE_EFFORT = 1.6 -- elite mobs take this much longer solo
local TRAIN_SOON, TRAIN_LATE = 150, 900 -- a trainer this close (seconds) is worth it for one new rank of spells, this far for two
local VENDOR_SOON, VENDOR_URGENT = 90, 600 -- a vendor this close for "would be nice", this far when bags are full or gear is breaking
local BIND_NEAR, BIND_FAR = 90, 900 -- bind at an inn this close when your hearthstone goes further than this from where you quest

-- Even levels in (a, b]: each brings new spell ranks at your class trainer.
local function evenLevels(a, b)
  if not a or b <= a then return 0 end
  return floor(b / 2) - floor(a / 2)
end
ns.evenLevels = evenLevels

--[[ state = {
  level, xp, xpMax, classBit, raceBit, map, x, y,
  done = { [quest] = true }, log = { [quest] = { complete = bool } }, opts = { see DEFAULTS, skip = { [quest] = true } } }
  Returns steps: { kind = accept|do|turnin|travel|abandon|grind, q = quest table, map, x, y, level, xp, text } and a summary. ]]
function ns.Plan(state)
  local Q = ns.LoadQuests()
  local opts = {}
  for k, v in pairs(DEFAULTS) do opts[k] = v end
  for k, v in pairs(state.opts or {}) do opts[k] = v end
  opts.skip = opts.skip or {}
  local avoid = opts.avoidMaps or {}
  local X = ns.LoadExtra()
  local Y = ns.planYield -- set while planning a little per frame (Core.lua); nil in the tests: plan in one go
  -- A dungeon you said you'll run (/fr dungeon): its quests join the route, then one step runs it.
  local run = opts.dungeonRun and X.byArea[opts.dungeonRun]
  if run then
    opts.runSet = {}
    for _, id in ipairs(run.quests) do opts.runSet[id] = true end
  end
  local effMul = state.paceMul or 1 -- your own pace: 1.3 = objectives take you 30% longer than ForeverDB's average
  local function effortOf(q) return q.effort * effMul * (q.elite and ELITE_EFFORT or 1) end
  local needs = state.needs or {}

  local sim = {
    level = state.level, realLevel = state.level, xp = state.xp or 0, realXpMax = state.xpMax,
    classBit = state.classBit or 0, raceBit = state.raceBit or 0,
    map = state.map, x = state.x or 50, y = state.y or 50, time = 0,
    -- Quests done in the plan: yours (read through) plus the ones the plan hands in, without copying thousands of entries.
    done = setmetatable({}, { __index = state.done or {} }), log = {}, logCount = 0,
    skills = state.skills, bag = state.bagStarts, rested = state.rested or 0,
    trainedAt = needs.trainedAt, bound = false, vendored = false,
  }
  for id, e in pairs(state.log or {}) do
    -- A quest with a stop on the way (flag v) isn't done until you've talked to them, whatever the game says.
    local viaLeft = Q[id] and Q[id].flags:find("v") and not (state.viaDone or {})[id]
    if Q[id] then
      local complete = e.complete and not viaLeft
      sim.log[id] = { complete = complete, left = not complete and leftObjectives(Q[id], e.objs) or nil }
      sim.logCount = sim.logCount + 1
    end
  end

  -- The quests that could ever be steps in this plan, picked once: the planner looks at them every step, and going
  -- through all 3,000 every time made each plan slow enough to stutter the game. What's left out can't come back
  -- within a plan: grey or too little XP only gets worse as you level, and class, race, profession and quest kind
  -- don't change. (40 steps don't take you 6 levels up.)
  local pool = {}
  do
    local probe = { level = sim.level + 6, classBit = sim.classBit, raceBit = sim.raceBit, skills = sim.skills }
    local noPre = { skip = opts.skip, dungeonQuests = opts.dungeonQuests, groupQuests = opts.groupQuests, runSet = opts.runSet,
      eliteQuests = opts.eliteQuests }
    local n = 0
    for _, q in pairs(Q) do
      n = n + 1
      if Y and n % 300 == 0 then Y() end
      if q.sm and q.sm > 0 and not sim.done[q.id] and q.lv <= sim.level + 6 + opts.maxAbove
        and (opts.greyQuests or q.lv >= ns.greyBelow(sim.level)) and xpRatio(sim.level, q.lv) * 100 >= opts.minXpPct then
        if available(q, probe, noPre, true) then
          pool[#pool + 1] = q
          if q.swc == nil then q.swc, q.swX, q.swY = world(q.sm, q.sx, q.sy); q.swc = q.swc or false end
        end
      end
    end
  end

  local LOG_SIZE = state.logSize or LOG_SIZE
  local steps, startLevel, startXp, grinds, travels = {}, sim.level, sim.xp, 0, 0
  local function gain(xp)
    sim.xp = sim.xp + xp
    while sim.level < MAX_LEVEL and sim.xp >= xpToLevel(sim) do
      sim.xp = sim.xp - xpToLevel(sim)
      sim.level = sim.level + 1
    end
  end
  local function add(step)
    step.level = sim.level
    step.time = sim.time
    step.levelPct = floor(sim.xp / math.max(1, xpToLevel(sim)) * 100)
    steps[#steps + 1] = step
  end
  -- Travel: the router knows your flight paths, the zeppelins, boats and lifts, and your hearthstone.
  local router = state.router or ns.NewRouter({ run = state.run or pace(sim.level).r or 7, known = state.knownNodes, hearth = state.hearth,
    flights = opts.flights, hearthstone = opts.hearthstone })
  sim.hearthAt = state.hearthCooldown or huge -- seconds until it's ready; nil when you have no hearthstone
  local function hearthReady() return opts.hearthstone ~= false and state.hearth ~= nil and sim.time >= sim.hearthAt end
  local function here() return { map = sim.map, x = sim.x, y = sim.y } end
  local function spot(m, x, y) return { map = m, x = x, y = y } end
  -- Same trip, same answer: many quests share a giver or a spot. Keyed by numbers (a spot is map*1e6 + x*1e4 + y*10),
  -- in two levels, so planning makes no strings to throw away.
  local function spotKey(m, x, y) return m * 1e6 + floor(x * 10) * 1000 + floor(y * 10) end
  -- Kept on the router between plans (the next plan mostly asks about the same spots), and dropped when it gets big.
  if not router.cache or (router.cacheRows or 0) > 4000 then router.cache, router.cacheH, router.legs, router.cacheRows = {}, {}, {}, 0 end
  local timeCache, timeCacheH = router.cache, router.cacheH
  local function travelTime(m, x, y)
    if not sim.map or not m or m == 0 then return 120, false end
    if m == sim.map and yards(sim.map, sim.x, sim.y, m, x, y) <= HUB_YARDS then return 0, false end
    local h = hearthReady()
    local cache = h and timeCacheH or timeCache
    local from = spotKey(sim.map, sim.x, sim.y)
    local row = cache[from]
    if not row then row = {}; cache[from] = row; router.cacheRows = router.cacheRows + 1 end
    local to = spotKey(m, x, y)
    local t = row[to]
    if not t then
      local viaHearth
      t, viaHearth = router:timeXY(sim.map, sim.x, sim.y, m, x, y, h)
      if viaHearth then t = -t end -- negative: the way is the hearthstone
      row[to] = t
    end
    if t < 0 then return -t, true end
    return t, false
  end
  -- Time between two spots of a quest (its start, objectives and end), without the hearthstone.
  local legCache = router.legs
  local function between(m1, x1, y1, m2, x2, y2)
    if not m1 or not m2 or m1 == 0 or m2 == 0 then return 60 end
    local a = spotKey(m1, x1, y1)
    local row = legCache[a]
    if not row then row = {}; legCache[a] = row; router.cacheRows = router.cacheRows + 1 end
    local b = spotKey(m2, x2, y2)
    local t = row[b]
    if not t then t = router:timeXY(m1, x1, y1, m2, x2, y2, false); row[b] = t end
    return t
  end
  -- Goes there, with a step for each ride on the way (a flight, a zeppelin or boat, your hearthstone).
  local function go(m, x, y)
    if not m or m == 0 then return end
    local t, hearth = travelTime(m, x, y)
    if (t > 60 or hearth) and sim.map then
      for _, leg in ipairs(router:route(here(), spot(m, x, y), hearthReady())) do
        add({ kind = "ride", mode = leg.mode, name = leg.name, fromName = leg.fromName, toName = leg.toName, toMap = leg.toMap,
          toX = leg.toX, toY = leg.toY, map = leg.map, x = leg.x, y = leg.y })
      end
    end
    if hearth then sim.hearthAt = sim.time + HEARTH_COOLDOWN end
    sim.time = sim.time + t
    sim.map, sim.x, sim.y = m, x, y
  end

  -- XP per second of an action: the quest's XP (and the mobs on the way) over the time to get there and finish it.
  -- Rested XP doubles the XP of kills (not of hand-ins), so while it lasts kill-heavy quests pay more.
  local function questXp(q)
    return q.xp * xpRatio(sim.level, q.lv) + (q.effort / (pace(sim.level).c or 30)) * killXp(sim.level) * 0.6 * (sim.rested > 0 and 2 or 1)
  end
  -- Effort left on a quest you hold: the objectives still to do.
  local function remEffort(q)
    local e = sim.log[q.id]
    if e and e.left and q.nspot then return effortOf(q) * count(e.left) / q.nspot end
    return effortOf(q)
  end
  local function rateOf(kind, q, t)
    if kind == "turnin" then return q.xp * xpRatio(sim.level, q.lv) / (t + 5) end
    local om, ox, oy = objectiveSpot(q)
    local toEnd = om and between(om, ox, oy, q.em, q.ex, q.ey) or 0
    if kind == "do" or kind == "dungeon" then return questXp(q) / (t + remEffort(q) + toEnd + 5) end
    local toObj = om and between(q.sm, q.sx, q.sy, om, ox, oy) or between(q.sm, q.sx, q.sy, q.em, q.ex, q.ey)
    return questXp(q) / (t + 5 + toObj + effortOf(q) + toEnd + 5)
  end
  -- Kill XP for time spent on objectives, with rested XP on top while it lasts.
  local function killGain(seconds)
    local kx = floor(seconds / effMul / (pace(sim.level).c or 30) * killXp(sim.level) * 0.6)
    local bonus = math.min(sim.rested, kx)
    sim.rested = sim.rested - bonus
    gain(kx + bonus)
    return kx + bonus
  end

  -- Leaving the zone you're questing in while there's still work in it means coming back for that work later: a trip
  -- to another zone costs the way there and back. Without this, a finished quest far away (a hand-in in Ashenvale) pulled
  -- you out of a zone full of quests (Dustwallow Marsh) because it paid best per second on its own.
  -- The area: around where you are now, and around where you started questing (or the zone the route last moved you
  -- to), so a quest objective at the edge of the zone doesn't make the rest of the zone count as "away".
  local areaWork = false
  local anchor = { map = sim.map, x = sim.x, y = sim.y }
  local function farFromArea(m, x, y)
    if m == anchor.map and not CITIES[m] then return false end -- anywhere in the zone you're questing in
    return yards(sim.map, sim.x, sim.y, m, x, y) > AREA_YARDS and yards(anchor.map, anchor.x, anchor.y, m, x, y) > AREA_YARDS
  end
  -- The way back is without the hearthstone (it's on cooldown by then), which is what makes a hearth trip expensive.
  local function tripTime(m, t, x, y)
    if areaWork and farFromArea(m, x, y) then return t + between(m, x, y, sim.map, sim.x, sim.y) end
    return t
  end

  -- Quests in the log that went grey or give too little XP now: suggest abandoning them (once each).
  local function abandonStale()
    for id, e in pairs(sim.log) do
      local q = Q[id]
      if not e.complete and not e.abandonNoted and not opts.skip[id] and xpRatio(sim.level, q.lv) * 100 < opts.minXpPct then
        e.abandonNoted = true
        sim.log[id] = nil
        sim.logCount = sim.logCount - 1
        add({ kind = "abandon", q = q, xp = floor(q.xp * xpRatio(sim.level, q.lv)) })
      end
    end
  end


  -- The best other zone to go to: XP of its worthwhile quests (new ones, and ones in your log that end or have objectives
  -- there) per second, counting the trip there. Returns the map, its busiest quest giver spot, the quest count and the rate.
  local function bestZone()
    local byMap = {}
    local function entry(m)
      local z = byMap[m] or { xp = 0, n = 0, t = 0, quests = {} }
      byMap[m] = z
      return z
    end
    for _, q in ipairs(pool) do
      if q.sm and q.sm > 0 and available(q, sim, opts) and worth(q, sim.level, opts) then
        local z = entry(q.sm)
        z.xp, z.n, z.t = z.xp + questXp(q), z.n + 1, z.t + effortOf(q) + 60
        z.quests[#z.quests + 1] = q
      end
    end
    for id, e in pairs(sim.log) do
      local q = Q[id]
      local m = e.complete and q.em or (objectiveSpot(q))
      if m and byMap[m] and not opts.skip[id] then
        local z = byMap[m]
        z.xp, z.t = z.xp + q.xp * xpRatio(sim.level, q.lv), z.t + (e.complete and 10 or remEffort(q) + 30)
      end
    end
    local best, bestRate, bx, by
    for m, z in pairs(byMap) do
      if z.n >= 2 and not avoid[m] then
        local t = tripTime(m, travelTime(m, z.quests[1].sx, z.quests[1].sy), z.quests[1].sx, z.quests[1].sy)
        local rate = z.xp / (t + z.t)
        if not bestRate or rate > bestRate then best, bestRate = m, rate end
      end
    end
    if not best then return nil end
    local qs, hub, hubN = byMap[best].quests, nil, -1
    for _, a in ipairs(qs) do
      local n = 0
      for _, b in ipairs(qs) do if yards(best, a.sx, a.sy, best, b.sx, b.sy) <= HUB_YARDS * 3 then n = n + 1 end end
      if n > hubN then hub, hubN = a, n end
    end
    return best, hub.sx, hub.sy, hubN, bestRate
  end

  -- A full quest log at a busy hub: you could only take one quest at a time. Quests in your log that are far away and
  -- pay less per second than the ones here get an "abandon to make room" step, as many as the hub needs.
  local function makeRoom()
    if not sim.map then return end
    local free = LOG_SIZE - sim.logCount
    local here = {}
    for _, q in ipairs(pool) do
      if q.sm and q.sm > 0 and q.sm == sim.map and available(q, sim, opts) and worth(q, sim.level, opts)
        and yards(sim.map, sim.x, sim.y, q.sm, q.sx, q.sy) <= ROOM_YARDS then
        here[#here + 1] = rateOf("accept", q, travelTime(q.sm, q.sx, q.sy))
      end
    end
    if #here <= free then return end
    table.sort(here, function(a, b) return a > b end)
    local far = {}
    for id, e in pairs(sim.log) do
      local q = Q[id]
      if q and not e.complete and not opts.skip[id] then
        local m, x, y = objectiveSpot(q)
        if not m then m, x, y = q.em, q.ex, q.ey end
        local t = travelTime(m, x, y)
        if t > FAR_SECONDS then far[#far + 1] = { q = q, rate = rateOf("do", q, t), t = t } end
      end
    end
    table.sort(far, function(a, b) return a.rate < b.rate end)
    for i, c in ipairs(far) do
      local forRate = here[math.max(free, 0) + i]
      if not forRate or c.rate * 1.5 >= forRate then break end
      sim.log[c.q.id] = nil
      sim.logCount = sim.logCount - 1
      add({ kind = "abandon", q = c.q, room = true, xp = floor(c.q.xp * xpRatio(sim.level, c.q.lv)) })
    end
  end
  if opts.makeRoom ~= false then makeRoom() end

  -- Town services nearest by travel time: the closest few as the crow flies, then the router's time for those.
  local function nearestSvc(ok)
    local hc, hX, hY = world(sim.map, sim.x, sim.y)
    if not hc then return nil end
    local near = {}
    for _, v in ipairs(X.svc) do
      if v.wc == hc and not avoid[v.map] and ok(v) then
        local da, db = v.wX - hX, v.wY - hY
        near[#near + 1] = { v = v, d = da * da + db * db }
      end
    end
    table.sort(near, function(a, b) return a.d < b.d end)
    local best, bestT
    for i = 1, math.min(3, #near) do
      local t = travelTime(near[i].v.map, near[i].v.x, near[i].v.y)
      if not bestT or t < bestT then best, bestT = near[i].v, t end
    end
    return best, bestT
  end

  -- Stops in town when the route passes one: your class trainer when there are new spells, a vendor to repair, sell and
  -- restock, and an inn to bind your hearthstone where you're questing. Returns true when it added one.
  local areaQuests = 0 -- quests to do in the area you're in, counted each step
  local function townStop()
    if opts.townStops == false or not sim.map then return false end
    if needs.trainClass and sim.trainedAt and not opts.noTrain then
      local pending = evenLevels(sim.trainedAt, sim.level)
      if pending > 0 then
        local v, t = nearestSvc(function(v) return v.cls == needs.trainClass end)
        if v and t <= (pending >= 2 and TRAIN_LATE or TRAIN_SOON) then
          go(v.map, v.x, v.y)
          sim.time = sim.time + 30
          add({ kind = "train", map = v.map, x = v.x, y = v.y, name = v.name, levels = pending, fromLevel = sim.trainedAt })
          sim.trainedAt = sim.level
          return true
        end
      end
    end
    if not sim.vendored and not opts.noVendor then
      local r, b, f = needs.repair or 0, needs.sell or 0, needs.food or 0
      local urgent = math.max(r, b, f)
      if urgent > 0 then
        local v, t = nearestSvc(function(v)
          if r > 0 and not v.r then return false end
          if f > 0 and r == 0 and not (v.f or v.i) then return false end
          return v.r or v.f or v.v or v.i
        end)
        if v and t <= (urgent >= 2 and VENDOR_URGENT or VENDOR_SOON) then
          go(v.map, v.x, v.y)
          sim.time = sim.time + 40
          add({ kind = "vendor", map = v.map, x = v.x, y = v.y, name = v.name, repair = r > 0 and v.r, sell = b > 0,
            food = f > 0 and (v.f or v.i), urgent = urgent >= 2 })
          sim.vendored = true
          return true
        end
      end
    end
    if not sim.bound and state.hearth and opts.hearthstone ~= false and not opts.noBind and areaQuests >= 6
      and not CITIES[sim.map] and not (state.hearth.map == sim.map) then
      local v, t = nearestSvc(function(v) return v.i end)
      if v and t <= BIND_NEAR and v.map == sim.map then
        local back = router:timeXY(state.hearth.map, state.hearth.x, state.hearth.y, sim.map, sim.x, sim.y, false)
        if back > BIND_FAR then
          sim.bound = true
          go(v.map, v.x, v.y)
          sim.time = sim.time + 15
          add({ kind = "bind", map = v.map, x = v.x, y = v.y, name = v.name, saves = back })
          return true
        end
      end
    end
    return false
  end

  -- The best grinding spot for your level: the nearest of the densest camps of mobs at or a little above your level.
  local function grindSpot()
    local best, bestT
    for _, g in ipairs(X.grind[sim.level] or {}) do
      if not avoid[g.map] then
        local t = travelTime(g.map, g.x, g.y) - g.n * 3 -- a denser camp is worth a little more travel
        if not bestT or t < bestT then best, bestT = g, t end
      end
    end
    return best
  end

  local guard = 0
  local candPool = {}
  while #steps < opts.steps and guard < opts.steps * 4 do
    guard = guard + 1
    if Y then Y() end
    abandonStale()
    if townStop() then
      -- a stop in town this step
    else

    -- Every action you could take next and how long it takes to get there (walking, flights, zeppelins).
    local best, bestCost, bestT
    -- Also the quest in your log that pays best per second (a big hand-in across the zone), for when nothing is close.
    local top, topRate, topT
    -- Candidates go in tables reused from step to step (a plan looks at thousands; new tables each time is garbage).
    local nc = 0
    local function consider(kind, q, m, x, y, bias, extra)
      if not m or m == 0 then return end
      if avoid[m] and m ~= sim.map then return end -- a trip you skipped
      nc = nc + 1
      local c = candPool[nc]
      if not c then c = {}; candPool[nc] = c end
      c[1], c[2], c[3], c[4], c[5], c[6], c[7], c[8] = kind, q, m, x, y, bias, travelTime(m, x, y), extra
    end
    local function stepOf(kind, q, m, x, y, extra)
      local s = { kind = kind, q = q, map = m, x = x, y = y }
      if extra then for k, v in pairs(extra) do s[k] = v end end
      return s
    end
    local function choose(kind, q, m, x, y, bias, t, extra)
      local cost = tripTime(m, t, x, y) * (bias or 1)
      if extra and extra.item then cost = -1 end -- in your bags: open it before anything else
      if not bestCost or cost < bestCost or (cost == bestCost and q.id < best.q.id) then
        best, bestCost, bestT = stepOf(kind, q, m, x, y, extra), cost, t
      end
      if kind ~= "accept" then
        local r = rateOf(kind, q, tripTime(m, t, x, y))
        if not topRate or r > topRate then top, topRate, topT = stepOf(kind, q, m, x, y, extra), r, t end
      end
    end
    -- A dungeon run you planned: once its quests are picked up, one step runs the dungeon (with whatever is still left to
    -- pick up costing more, so the route collects them first).
    local runLeft = 0
    if run then
      for _, id in ipairs(run.quests) do
        local q = Q[id]
        if q and not sim.done[id] and not sim.log[id] and available(q, sim, opts) and worth(q, sim.level, opts) then runLeft = runLeft + 1 end
      end
    end
    local pending = 0
    for id, e in pairs(sim.log) do if not e.complete then pending = pending + 1 end end
    for id, e in pairs(sim.log) do
      local q = Q[id]
      if opts.skip[id] then
        -- skipped: you deal with it yourself
      elseif e.complete then
        -- Handing in when you still have objectives to do nearby costs a little more, so you finish them first.
        -- A finished quest that's worth little now is only handed in when you pass by (same zone).
        if xpRatio(sim.level, q.lv) * 100 >= opts.minXpPct or q.em == sim.map then
          consider("turnin", q, q.em, q.ex, q.ey, pending > 0 and 1.25 or 1)
        end
      elseif run and opts.runSet[id] then
        local m, x, y = run.map, run.x, run.y
        if not m or m == 0 then m, x, y = sim.map, sim.x, sim.y end -- entrance not in the data: run it from here
        consider("dungeon", q, m, x, y, runLeft > 0 and 3 or 1, { run = true })
      elseif e.left then
        -- Each objective where it is: the route takes them nearest first, and other quests' objectives on the same mobs
        -- or in the same spot get done along the way.
        for i in pairs(e.left) do
          local o = q.objs[i]
          consider("do", q, o.map, o.x, o.y, nil, { obj = i, objName = o.name })
        end
      else
        local m, x, y = objectiveSpot(q)
        if m then consider("do", q, m, x, y) else e.complete = true; consider("turnin", q, q.em, q.ex, q.ey) end
      end
    end
    -- The dungeon you plan to run: its quests are worth the trip wherever their givers are.
    if run and sim.logCount < LOG_SIZE then
      for _, id in ipairs(run.quests) do
        local q = Q[id]
        if q and q.sm and q.sm > 0 and not sim.done[id] and not sim.log[id] and available(q, sim, opts) and worth(q, sim.level, opts) then
          consider("accept", q, q.sm, q.sx, q.sy, 0.25, { run = true })
        end
      end
    end
    -- Quests that start from an item in your bags: open it now.
    if sim.bag and sim.logCount < LOG_SIZE then
      for id, item in pairs(sim.bag) do
        local q = Q[id]
        if q and not sim.done[id] and not sim.log[id] and available(q, sim, opts) then
          consider("accept", q, sim.map, sim.x, sim.y, 0.5, { item = item })
        end
      end
    end
    if sim.logCount < LOG_SIZE then
      -- Quest givers near you, compared in world yards (worked out once per quest) rather than map by map.
      local hc, hX, hY = world(sim.map, sim.x, sim.y)
      local near2 = NEAR_YARDS * NEAR_YARDS
      local function nearGiver(q)
        if q.sm == sim.map then return true end
        if not hc or not q.swc then return yards(sim.map, sim.x, sim.y, q.sm, q.sx, q.sy) <= NEAR_YARDS end
        if q.swc ~= hc then return false end
        local da, db = q.swX - hX, q.swY - hY
        return da * da + db * db <= near2
      end
      for _, q in ipairs(pool) do
        if nearGiver(q)
          and available(q, sim, opts) and worth(q, sim.level, opts) then
          consider("accept", q, q.sm, q.sx, q.sy)
        end
      end
    end

    -- Is there still work in the area you're questing in? Then a trip out of it counts the way back too.
    areaWork = false
    for i = 1, nc do local c = candPool[i]; if not farFromArea(c[3], c[4], c[5]) then areaWork = true break end end
    -- With a full log the area's quests to pick up aren't actions yet, but they're still work here (after a hand-in).
    if not areaWork and sim.logCount >= LOG_SIZE and sim.map then
      for _, q in ipairs(pool) do
        if q.sm and q.sm > 0 and (q.sm == sim.map or q.sm == anchor.map) and not farFromArea(q.sm, q.sx, q.sy)
          and available(q, sim, opts) and worth(q, sim.level, opts) then areaWork = true break end
      end
    end
    -- Finish the area before leaving it: a quest elsewhere (a hand-in across the world) keeps until the area is done or
    -- the route passes by. Its XP isn't lost by waiting, but leaving now means coming back for the work here.
    areaQuests = 0
    for i = 1, nc do
      local c = candPool[i]
      if not (areaWork and farFromArea(c[3], c[4], c[5])) or (c[8] and c[8].run) then choose(c[1], c[2], c[3], c[4], c[5], c[6], c[7], c[8]) end
      if not farFromArea(c[3], c[4], c[5]) then areaQuests = areaQuests + 1 end
    end

    -- When the nearest thing left is far away (a quest in your log across the world), is a zone worth more per second?
    -- Then the far quest waits until the route passes by.
    local zm, zx, zy, zn, zRate
    if best and not best.run and bestT > LOCAL_SECONDS and top and top ~= best and topRate > rateOf(best.kind, best.q, tripTime(best.map, bestT, best.x, best.y)) then
      best, bestT = top, topT -- nothing close: go for the quest that pays best, not just the nearest
    end
    if (not best or bestT > LOCAL_SECONDS) and not (best and best.run) and sim.logCount < LOG_SIZE then
      zm, zx, zy, zn, zRate = bestZone()
      if zm and best and (zm == best.map or zRate < rateOf(best.kind, best.q, tripTime(best.map, bestT, best.x, best.y)) * ZONE_SWITCH) then zm = nil end
    end

    if zm and travels < 6 then
      travels = travels + 1
      anchor = { map = zm, x = zx, y = zy }
      local fromMap = sim.map
      go(zm, zx, zy)
      add({ kind = "travel", map = zm, x = zx, y = zy, count = zn, fromMap = fromMap })
    elseif best then
      local q = best.q
      go(best.map, best.x, best.y)
      if best.kind == "accept" then
        local complete = (q.effort == 0 and not (q.om and q.om > 0))
        sim.log[q.id] = { complete = complete, left = not complete and leftObjectives(q) or nil }
        sim.logCount = sim.logCount + 1
        sim.time = sim.time + 5
      elseif best.kind == "do" then
        local e = sim.log[q.id]
        local spent
        if best.obj and e.left then
          spent = effortOf(q) / q.nspot
          e.left[best.obj] = nil
          if next(e.left) == nil then e.complete = true end
        else
          spent = remEffort(q)
          e.complete = true
        end
        -- Other quests with an objective on the same mobs, or right here: done along the way, for half their time.
        local also, lname = nil, best.objName and best.objName:lower()
        for id2, e2 in pairs(sim.log) do
          if id2 ~= q.id and not e2.complete and e2.left then
            local q2 = Q[id2]
            for i2 in pairs(e2.left) do
              local o2 = q2.objs[i2]
              if (lname and o2.lname == lname) or (o2.map == best.map and yards(best.map, best.x, best.y, o2.map, o2.x, o2.y) <= 80) then
                e2.left[i2] = nil
                spent = spent + effortOf(q2) / q2.nspot * 0.5
                also = also or {}
                if also[#also] ~= q2.title then also[#also + 1] = q2.title end
              end
            end
            if next(e2.left) == nil then e2.complete = true end
          end
        end
        best.also, best.effort, best.base = also, spent, spent / effMul
        if q.elite then best.elite = true end
        sim.time = sim.time + spent
        best.killXp = killGain(spent)
      elseif best.kind == "dungeon" then
        -- One run does all its quests in your log (Forever puts a dungeon's XP into its quests).
        local n = 0
        for id2, e2 in pairs(sim.log) do
          if opts.runSet[id2] and not e2.complete then e2.complete = true; n = n + 1 end
        end
        best.name, best.count, best.area = run.name, n, run.area
        best.noEntrance = not run.map or run.map == 0
        sim.time = sim.time + 2700
      else
        best.xp = floor(q.xp * xpRatio(sim.level, q.lv))
        sim.log[q.id] = nil
        sim.logCount = sim.logCount - 1
        sim.done[q.id] = true
        sim.time = sim.time + 5
        gain(best.xp)
      end
      add(best)
    elseif grinds < 1 and sim.level < MAX_LEVEL then
      -- Nothing worth questing: grind the nearest good camp to the next level.
      grinds = grinds + 1
      local g = grindSpot()
      local need = xpToLevel(sim) - sim.xp
      local perKill = killXp(sim.level) * (sim.rested > 0 and 2 or 1)
      local secs = need / perKill * (pace(sim.level).c or 30) * effMul
      if g then go(g.map, g.x, g.y) end
      add({ kind = "grind", toLevel = sim.level + 1, map = g and g.map, x = g and g.x, y = g and g.y, mob = g and g.name,
        lo = g and g.lo, hi = g and g.hi, seconds = secs })
      sim.time = sim.time + secs
      sim.level, sim.xp = sim.level + 1, 0
    else
      break
    end
    end -- not a town stop
  end

  -- Quests in your log the route doesn't reach yet: parked until you're nearby.
  local inPlan, parked = {}, {}
  for _, s in ipairs(steps) do if s.q then inPlan[s.q.id] = true end end
  for id in pairs(state.log or {}) do
    if Q[id] and not inPlan[id] and not opts.skip[id] then parked[#parked + 1] = Q[id] end
  end
  table.sort(parked, function(a, b) return a.title < b.title end)

  local summary = {
    fromLevel = startLevel, toLevel = sim.level, xp = sim.xp, minutes = floor(sim.time / 60 + 0.5),
    startXp = startXp, parked = parked, run = run, runLeft = run and true or nil,
  }
  return steps, summary
end


--[[ The best zones to level in at your level, wherever you are: for each zone, the worthwhile quests whose work is there
  (new ones you can take, and ones in your log), their XP (quest XP plus the mobs on the way) and the time to do them
  (objectives, and the walks from the quest giver to the objectives and back, half of it shared with other quests).
  Same state as ns.Plan. Returns { { map, name, n, xp, levels, rate (XP per hour), travel (seconds from you) } },
  best first, and only zones with at least 4 quests. ]]
function ns.RankZones(state, count)
  local Q = ns.LoadQuests()
  local opts = {}
  for k, v in pairs(DEFAULTS) do opts[k] = v end
  for k, v in pairs(state.opts or {}) do opts[k] = v end
  opts.skip = opts.skip or {}
  local level = state.level
  local sim = { level = level, done = state.done or {}, log = state.log or {}, skills = state.skills,
    classBit = state.classBit or 0, raceBit = state.raceBit or 0 }
  local router = state.router or ns.NewRouter({ run = pace(level).r or 7, known = state.knownNodes, flights = opts.flights,
    hearthstone = false })
  local function walk(m1, x1, y1, m2, x2, y2)
    if not m1 or not m2 or m1 == 0 or m2 == 0 then return 60 end
    return (router:timeXY(m1, x1, y1, m2, x2, y2, false))
  end
  local perKill = (pace(level).c or 30)
  local mul = state.paceMul or 1
  local Y = ns.planYield
  ns.LoadExtra()
  local function effortOf(q) return q.effort * mul * (q.elite and ELITE_EFFORT or 1) end
  local function questXp(q) return q.xp * xpRatio(level, q.lv) + (q.effort / perKill) * killXp(level) * 0.6 end

  local zones = {}
  local function count1(q, xp, t)
    local m = (q.om and q.om > 0 and q.om) or (q.em and q.em > 0 and q.em) or q.sm
    if not m or m == 0 or CITIES[m] then return end
    local z = zones[m] or { map = m, n = 0, xp = 0, t = 0, x = 0, y = 0 }
    zones[m] = z
    z.n, z.xp, z.t = z.n + 1, z.xp + xp, z.t + t
    local _, x, y = objectiveSpot(q)
    if not x then x, y = q.sx, q.sy end
    z.x, z.y = z.x + (x or 50), z.y + (y or 50)
  end
  local n = 0
  for _, q in pairs(Q) do
    n = n + 1
    if Y and n % 150 == 0 then Y() end
    if q.sm and q.sm > 0 and available(q, sim, opts) and worth(q, level, opts) then
      -- The walks between a quest's spots don't change: worked out once per quest and router.
      if q.legs == nil or q.legsRouter ~= router then
        local om, ox, oy = objectiveSpot(q)
        q.legs = om and (walk(q.sm, q.sx, q.sy, om, ox, oy) + walk(om, ox, oy, q.em, q.ex, q.ey))
          or walk(q.sm, q.sx, q.sy, q.em, q.ex, q.ey)
        q.legsRouter = router
      end
      count1(q, questXp(q), effortOf(q) + 20 + q.legs * 0.5)
    end
  end
  for id, e in pairs(sim.log) do
    local q = Q[id]
    if q and not opts.skip[id] and xpRatio(level, q.lv) * 100 >= opts.minXpPct then
      count1(q, e.complete and q.xp * xpRatio(level, q.lv) or questXp(q), e.complete and 30 or effortOf(q) + 30)
    end
  end

  local toLevel = XP_TO_LEVEL[level] or 1e9
  local list = {}
  for m, z in pairs(zones) do
    if z.n >= 4 then
      z.x, z.y = z.x / z.n, z.y / z.n
      z.rate = floor(z.xp / math.max(z.t, 60) * 3600)
      z.levels = z.xp / toLevel
      z.name = mapName(m)
      z.travel = state.map and (router:time({ map = state.map, x = state.x, y = state.y }, { map = m, x = z.x, y = z.y }, false)) or nil
      z.xp = floor(z.xp)
      list[#list + 1] = z
    end
  end
  -- Ranked by XP per hour counting a 10 minute trip to get there (the same for every zone, so the answer doesn't depend on
  -- where you stand): a zone with lots to do beats a quick handful of quests, as long as it pays about as well.
  for _, z in ipairs(list) do z.score = z.xp / (z.t + 600) end
  table.sort(list, function(a, b) return a.score > b.score end)
  for i = (count or 5) + 1, #list do list[i] = nil end
  return list
end


--[[ Dungeons worth running at your level: each dungeon's quests you can do (Forever puts a dungeon's XP into its quests),
  their XP, and which you still have to pick up and where. Same state as ns.Plan. Returns
  { { dungeon, xp, quests = { q, ... }, pickups = { q, ... }, inLog } }, best first. ]]
function ns.DungeonAdvice(state, count)
  local Q, X = ns.LoadQuests(), ns.LoadExtra()
  local level = state.level
  local opts = { skip = (state.opts or {}).skip or {}, dungeonQuests = true, groupQuests = true, minXpPct = (state.opts or {}).minXpPct or 60,
    maxAbove = 4 }
  local sim = { level = level, done = state.done or {}, log = state.log or {}, skills = state.skills,
    classBit = state.classBit or 0, raceBit = state.raceBit or 0 }
  local out = {}
  for _, d in ipairs(X.dungeons) do
    if d.lo > 0 and level >= d.lo - 2 and level <= d.hi + 2 then
      local a = { dungeon = d, xp = 0, quests = {}, pickups = {}, inLog = 0 }
      for _, id in ipairs(d.quests) do
        local q = Q[id]
        if q and not sim.done[id] and not opts.skip[id] then
          local held = sim.log[id] ~= nil
          if held or (available(q, sim, opts) and worth(q, level, opts) and q.sm and q.sm > 0) then
            a.xp = a.xp + floor(q.xp * xpRatio(level, q.lv))
            a.quests[#a.quests + 1] = q
            if held then a.inLog = a.inLog + 1 else a.pickups[#a.pickups + 1] = q end
          end
        end
      end
      if #a.quests > 0 then out[#out + 1] = a end
    end
  end
  table.sort(out, function(a, b) return a.xp > b.xp end)
  for i = (count or 3) + 1, #out do out[i] = nil end
  return out
end
