-- Loads the addon against a stand-in for the game's API and runs its events, the window, the arrow and /fr commands.
-- lua5.1 test/forever-route/ingame.lua <Data.lua>
local dataFile = arg[1]
local extraFile = arg[2] or (dataFile:gsub("Data%.lua$", "DataExtra.lua"))
-- Like the game's Lua: %d (and %x, %c) refuse a number with a fraction.
local rawFormat = string.format
string.format = function(fmt, ...)
  local args, i = { ... }, 0
  for spec in fmt:gmatch("%%[-+ #0]*%d*%.?%d*(%a)") do
    i = i + 1
    local v = args[i]
    if (spec == "d" or spec == "i" or spec == "x" or spec == "X" or spec == "c") and type(v) == "number" and v ~= math.floor(v) then
      error("bad argument #" .. (i + 1) .. " to 'format' (number has no integer representation)", 2)
    end
  end
  return rawFormat(fmt, ...)
end
local chatErrors = 0
local timers, scripts, frames = {}, {}, {}
local function mock(name)
  local o = { _scripts = {}, _shown = true, _name = name }
  return setmetatable(o, { __index = function(t, k)
    if k == "CreateFontString" or k == "CreateTexture" then return function() return mock(k) end end
    if k == "SetScript" then return function(self, ev, fn) self._scripts[ev] = fn end end
    if k == "GetScript" then return function(self, ev) return self._scripts[ev] end end
    if k == "RegisterEvent" then return function(self, ev) if not rawget(self, "_reg") then rawset(self, "_reg", true); frames[#frames + 1] = self end end end
    if k == "GetPoint" then return function() return "CENTER", nil, "CENTER", 0, 0 end end
    if k == "IsShown" then return function(self) return self._shown end end
    if k == "SetShown" then return function(self, v) self._shown = v end end
    if k == "Show" then return function(self) self._shown = true end end
    if k == "Hide" then return function(self) self._shown = false end end
    if k == "SetText" then return function(self, v) self._text = v end end
    if k == "SetHeight" then return function(self, v) rawset(self, "_h", v) end end
    if k == "GetHeight" then return function(self) return rawget(self, "_h") or 20 end end
    if k == "SetSize" then return function(self, w, h) rawset(self, "_w", w); rawset(self, "_h", h) end end
    if k == "GetWidth" then return function(self) return rawget(self, "_w") or 140 end end
    if k == "GetCenter" then return function() return 500, 500 end end
    if k == "GetEffectiveScale" then return function() return 1 end end
    if k == "GetChecked" then return function() return true end end
    return function() end
  end })
end
CreateFrame = function(_, name) local f = mock(name); if name then _G[name] = f end; return f end
UIParent = mock("UIParent"); GameTooltip = mock("GameTooltip"); Minimap = mock("Minimap")
UISpecialFrames = {}; tinsert = table.insert; GetXPExhaustion = function() return 3000 end
GetCursorPosition = function() return 600, 400 end; GetUnitSpeed = function() return 7 end
DEFAULT_CHAT_FRAME = { AddMessage = function(_, m) if m:find("error in") then chatErrors = chatErrors + 1 end; print("CHAT", (m:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""))) end }
C_Timer = { After = function(_, fn) timers[#timers + 1] = fn end }
local level, xp = 20, 1000
local px, py = 0.517, 0.309
C_Map = {
  GetBestMapForUnit = function() return 1413 end,
  GetPlayerMapPosition = function() return { GetXY = function() return px, py end } end,
  CanSetUserWaypointOnMap = function() return true end,
  SetUserWaypoint = function(p) end,
}
UiMapPoint = { CreateFromCoordinates = function(m, x, y) return { m, x, y } end }
C_SuperTrack = { SetSuperTrackedUserWaypoint = function() end }
local log = { { id = 871, complete = false }, { id = 869, complete = true } }
C_QuestLog = {
  GetAllCompletedQuestIDs = function() return { 840, 842, 4641, 788, 790 } end,
  IsQuestFlaggedCompleted = function() return false end,
  GetNumQuestLogEntries = function() return #log end,
  GetInfo = function(i) return log[i] and { questID = log[i].id, isHeader = false } end,
  IsComplete = function(id) for _, e in ipairs(log) do if e.id == id then return e.complete end end end,
  GetQuestObjectives = function() return { { text = "Raptor Head: 3/12", finished = false } } end,
}
UnitLevel = function() return level end
UnitXP = function() return xp end
UnitXPMax = function() return 25200 end
UnitClass = function() return "Mage", "MAGE", 8 end
UnitRace = function() return "Undead", "Scourge", 5 end
GetPlayerFacing = function() return 1.0 end
local bind = "Undercity"
GetBindLocation = function() return bind end
GetItemCount = function() return 1 end
GetItemCooldown = function() return 0, 0 end
GetTaxiMapID = function() return 1414 end
C_TaxiMap = { GetAllTaxiNodes = function() return { { nodeID = 25, state = 0 }, { nodeID = 11, state = 1 }, { nodeID = 23, state = 1 }, { nodeID = 13, state = 2 } } end }
local mapNow = 1413
C_Map.GetBestMapForUnit = function() return mapNow end
GetTime = function() return os.clock() * 1000 end
time = os.time
debugprofilestop = function() return os.clock() * 1000 end
SlashCmdList = {}

local ns = { planBudget = 1e9 } -- plan in one go: the test checks the result right away
for _, f in ipairs({ dataFile, extraFile, "addon/ForeverRoute/Routing.lua", "addon/ForeverRoute/Planner.lua", "addon/ForeverRoute/Core.lua",
  "addon/ForeverRoute/Coach.lua", "addon/ForeverRoute/UI.lua", "addon/ForeverRoute/Settings.lua" }) do
  assert(loadfile(f))("ForeverRoute", ns)
end
local function fire(ev, ...) for _, fr in ipairs(frames) do local fn = fr._scripts.OnEvent if fn then fn(fr, ev, ...) end end end
local function flush() while #timers > 0 do local t = table.remove(timers, 1); t() end end
local function show()
  for i, s in ipairs(ns.steps) do if i > 6 then break end print(string.format("  %d %s", i, (ns.StepText(s, i == 1):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")))) end
end

print("frames", #frames); fire("PLAYER_LOGIN"); fire("PLAYER_ENTERING_WORLD"); print("timers", #timers); flush()
print("after login:", #ns.steps, "steps, level", ns.summary.fromLevel, "->", ns.summary.toLevel); show()
ForeverRouteArrow._scripts.OnUpdate(ForeverRouteArrow, 1)
print("arrow:", ForeverRouteArrow.dist._text)
ForeverRouteFrame._scripts.OnDragStop(ForeverRouteFrame)

-- A dungeon run: four levels at once. The route should drop what went too low.
level = 24
fire("PLAYER_LEVEL_UP", 24); flush()
print("after dungeons at 24:"); show()
SlashCmdList.FOREVERROUTE("skip"); flush()
ForeverRouteArrow._scripts.OnUpdate(ForeverRouteArrow, 1)
print("arrow after skip:", ForeverRouteArrow.dist._text, ns.StepText(ns.steps[1]))
assert(ForeverRouteArrow.dist._text and ForeverRouteArrow.dist._text:find("yd"), "arrow shows a distance")
SlashCmdList.FOREVERROUTE("minxp 80"); SlashCmdList.FOREVERROUTE("dungeons"); SlashCmdList.FOREVERROUTE("help")
SlashCmdList.FOREVERROUTE(""); SlashCmdList.FOREVERROUTE("show")
fire("QUEST_TURNED_IN", 869, 500, 0); fire("QUEST_LOG_UPDATE"); fire("ZONE_CHANGED_NEW_AREA"); flush()
SlashCmdList.FOREVERROUTE("reset"); flush()
-- The window, settings and minimap button.
local function texts(f, out)
  out = out or {}
  for k, v in pairs(f) do if type(v) == "table" and rawget(v, "_text") then out[#out + 1] = plain(v._text) end end
  return out
end
function plain(s) return (s or ""):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "") end
ns.UpdateUI()
local card = ForeverRouteFrame.card
print("card:", plain(card.kind._text), "|", plain(card.title._text), "|", plain(card.detail._text))
print("bar:", plain(ForeverRouteFrame.bar.text._text)); print("plan:", plain(ForeverRouteFrame.plan._text))
print("best:", plain(ForeverRouteFrame.best._text or ""))
assert(ForeverRouteFrame.best._text and ForeverRouteFrame.best._text:find("Best zone for level"), "best zone line")
SlashCmdList.FOREVERROUTE("zones")
assert(ns.zones and #ns.zones >= 3 and ns.zones[1].rate > 0, "zones ranked")
for i, r in ipairs(ForeverRouteFrame.rows) do if r._shown and (rawget(r.text, "_text") or rawget(r.sep, "_text")) then
  print("row", i, r.step and plain(r.text._text) or ("-- " .. plain(r.sep._text)), r.step and plain(r.right._text or "") or "") end end
print("height", ForeverRouteFrame:GetHeight())
ns.opts().collapsed = true; ns.UpdateUI(); print("collapsed height", ForeverRouteFrame:GetHeight()); ns.opts().collapsed = false
ns.Toast("Level 24: test"); flush()
-- Travel: learn flight paths at a flight master, then stand in Undercity with Barrens quests in the log.
fire("TAXIMAP_OPENED"); flush()
assert(ForeverRouteCharDB.taxi[25] and ForeverRouteCharDB.taxi[23] and not ForeverRouteCharDB.taxi[13], "flight paths learned")
mapNow, px, py = 1458, 0.66, 0.44
fire("ZONE_CHANGED_NEW_AREA"); flush()
print("in Undercity:"); show()
local rides = 0
for _, s in ipairs(ns.steps) do if s.kind == "ride" then rides = rides + 1; print("  ride:", plain(ns.StepText(s, true))) end end
ns.UpdateUI(); print("plan:", plain(ForeverRouteFrame.plan._text))
ForeverRouteArrow._scripts.OnUpdate(ForeverRouteArrow, 1)
fire("UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 8690); flush()
assert(ForeverRouteCharDB.hearth and ForeverRouteCharDB.hearth.map == 1458, "hearth remembered")
mapNow, px, py = 1413, 0.517, 0.309
fire("ZONE_CHANGED_NEW_AREA"); flush()
-- The Glowing Shard: the game calls it complete once you hold the shard, but Sputtervalve in Ratchet comes first.
log = { { id = 6981, complete = true } }
mapNow, px, py = 1413, 0.615, 0.385 -- just outside Ratchet
fire("QUEST_LOG_UPDATE"); fire("ZONE_CHANGED_NEW_AREA"); flush()
local first
for _, s in ipairs(ns.steps) do if s.q and s.q.id == 6981 then first = first or s end end
print("glowing shard:", first and plain(ns.StepText(first, true)), #ns.steps, ns.log[6981], ns.summary.parked[1] and ns.summary.parked[1].title); show()
print("DBG", first and first.kind, first and first.map, first and first.x, first and first.y); assert(first and first.kind == "do" and first.map == 1413, "talk to Sputtervalve before handing in")
UnitName = function() return "Sputtervalve" end
fire("GOSSIP_SHOW"); flush()
for _, s in ipairs(ns.steps) do if s.q and s.q.id == 6981 then first = s break end end
print("after Sputtervalve:", plain(ns.StepText(first, true)))
assert(first.kind == "turnin", "then hand it in to Falla Sagewind")
-- Professions: Root Samples needs Herbalism, which a tailor/enchanter doesn't have.
local skillLines = { { "Professions", true }, { "Tailoring", false, nil, 101 }, { "Enchanting", false, nil, 40 } }
GetNumSkillLines = function() return #skillLines end
GetSkillLineInfo = function(i) local l = skillLines[i]; return l[1], l[2], l[3], l[4] end
log = {}
mapNow, px, py = 1413, 0.624, 0.377
fire("SKILL_LINES_CHANGED"); flush()
local q866 = ns.Q[866]
local function canTake(skills) return ns.available(q866, { done = {}, log = {}, level = 16, classBit = 128, raceBit = 16, skills = skills }, { skip = {} }) end
assert(not canTake({ [197] = 101, [333] = 40 }), "Root Samples needs Herbalism")
assert(canTake({ [182] = 50 }), "with Herbalism you can take it")
assert(canTake(nil), "no skill list given to the planner: don't hide it")
-- What Core hands the planner: Dig Rat Stew needs Cooking, which this character doesn't have.
local q862 = ns.Q[862]
local function core(q) return ns.available(q, { done = {}, log = {}, level = 20, classBit = 128, raceBit = 16, skills = (ns.readSkills()) }, { skip = {} }) end
assert(not core(q862) and not core(q866), "no Cooking, no Herbalism: both left out")
local realLines = skillLines
skillLines = {} -- the skill list can't be read: what was seen before still counts
assert(not core(q862), "unreadable list: still no Cooking")
skillLines = { { "Professions", true, false } } -- collapsed header: remembered skills fill in
assert(ns.readSkills()[197] == 101, "remembered Tailoring")
ForeverRouteCharDB.skills = nil
skillLines = {}
assert(not core(q862), "never seen a skill list: profession quests left out")
skillLines = realLines
SlashCmdList.FOREVERROUTE("skills")
table.insert(skillLines, { "Herbalism", false, nil, 50 })
fire("SKILL_LINES_CHANGED"); flush()
assert(core(q866), "with Herbalism Root Samples comes back")
-- A flight: take off from a "Fly to" step, plan from where it lands, plan again on landing.
local onTaxi = false
UnitOnTaxi = function() return onTaxi end
ns.steps = { { kind = "ride", mode = "fly", toMap = 1413, toX = 63.1, toY = 37.1, toName = "Ratchet", map = 1413, x = 51.5, y = 30.4 } }
onTaxi = true; fire("PLAYER_CONTROL_LOST"); flush()
assert(ns.flyingTo and ns.flyingTo.name == "Ratchet" and ns.planPos.x == 63.1, "plans from the landing spot")
ns.UpdateUI(); ForeverRouteArrow._scripts.OnUpdate(ForeverRouteArrow, 1)
print("in flight:", plain(ForeverRouteFrame.card.kind._text), "|", plain(ForeverRouteArrow.title._text))
onTaxi = false; mapNow, px, py = 1413, 0.631, 0.371; fire("PLAYER_CONTROL_GAINED"); flush()
assert(not ns.flyingTo and math.abs(ns.planPos.x - 63.1) < 0.01, "plans again on landing")
SlashCmdList.FOREVERROUTE("options"); assert(ForeverRouteSettings, "settings window")
for _, child in pairs(ForeverRouteSettings) do end
ForeverRouteMinimapButton._scripts.OnEnter(ForeverRouteMinimapButton)
ForeverRouteMinimapButton._scripts.OnClick(ForeverRouteMinimapButton, "LeftButton")
ForeverRouteMinimapButton._scripts.OnDragStart(ForeverRouteMinimapButton); ForeverRouteMinimapButton._scripts.OnUpdate()
print("minimap angle", math.floor(ns.opts().minimapAngle))
px, py = 0.5185, 0.304 -- stand on the step
ForeverRouteArrow._scripts.OnUpdate(ForeverRouteArrow, 1); print("arrow near:", plain(ForeverRouteArrow.dist._text))
-- Hezrul Bloodmark killed, hand-in a few minutes north, hearth at Camp Taurajo: hand it in, don't hearth away.
do
  local done = {}
  for id, q in pairs(ns.Q) do if q.lv <= 17 then done[id] = true end end
  local steps = ns.Plan({ level = 20, xp = 1000, xpMax = ns.XP_TO_LEVEL[20], classBit = 128, raceBit = 16, map = 1413, x = 46.2, y = 40.8,
    done = done, log = { [852] = { complete = true } }, opts = { skip = {} }, skills = { [197] = 101 },
    hearth = { map = 1413, x = 44.5, y = 59.1, name = "Camp Taurajo" }, hearthCooldown = 0 })
  -- Picking up a quest next to you on the way is fine; hearthing away before the hand-in is not.
  local handIn
  for i = 1, 4 do
    local s = steps[i]
    if s and s.kind == "ride" and s.mode == "hearth" then break end
    if s and s.kind == "turnin" and s.q.id == 852 then handIn = i break end
  end
  print("hezrul: hand-in at step", handIn, steps[1].kind, steps[1].q and steps[1].q.title)
  assert(handIn, "hand in Hezrul Bloodmark within the first steps, before any hearth; first step " .. steps[1].kind)
end
-- Tarren Mill with a full log of far Kalimdor quests: abandon some to pick up the hub's quests, not one at a time.
do
  local done, log, n = {}, {}, 0
  for id, q in pairs(ns.Q) do if q.lv <= 20 or id == 493 or id == 494 then done[id] = true end end
  for id, q in pairs(ns.Q) do
    if n < 18 and (q.sm == 1413 or q.sm == 1440) and q.lv >= 22 and q.lv <= 26 and not done[id] and q.effort > 0 then log[id] = { complete = false }; n = n + 1 end
  end
  local st = { level = 25, xp = 0, xpMax = ns.XP_TO_LEVEL[25], classBit = 128, raceBit = 16, map = 1424, x = 62.0, y = 20.0,
    done = done, log = log, opts = { skip = {} }, skills = {} }
  assert(ns.Plan(st)[1].kind ~= "abandon", "18 of 40 quests: room enough, nothing to abandon")
  st.logSize = 20 -- a full log
  local steps = ns.Plan(st)
  local accepts, abandons = 0, 0
  for i = 1, 15 do local s = steps[i]; if s.kind == "accept" then accepts = accepts + 1 elseif s.kind == "abandon" then abandons = abandons + 1 elseif s.kind == "do" then break end end
  assert(abandons > 0 and accepts >= 4, "full log at Tarren Mill: " .. abandons .. " abandons, " .. accepts .. " pick-ups before the first objective")
  st.opts.makeRoom = false
  assert(ns.Plan(st)[1].kind ~= "abandon", "/fr room off: no abandon steps")
end
-- Skipping a hearthstone step: no hearthstone for an hour. Skipping a trip: stay out of that zone for a while.
do
  ns.steps = { { kind = "ride", mode = "hearth", name = "Orgrimmar", map = 1413, x = 51, y = 30, toMap = 1454, toX = 54, toY = 68 } }
  ns.SkipStep(ns.steps[1]); flush()
  assert(ns.hearthSkipLeft() > 3000, "hearthstone skipped for an hour")
  for _, s in ipairs(ns.steps) do assert(not (s.kind == "ride" and s.mode == "hearth" and s.time < 3000), "no hearth step within the hour after skipping it") end
  ns.steps = { { kind = "travel", map = 1440, x = 50, y = 50, count = 5 } }
  ns.SkipStep(ns.steps[1]); flush()
  assert(ns.avoidedMaps()[1440], "Ashenvale avoided after skipping the trip")
  for _, s in ipairs(ns.steps) do assert(s.map ~= 1440, "no step in Ashenvale after skipping the trip there") end
  SlashCmdList.FOREVERROUTE("unskip"); flush()
  assert(ns.hearthSkipLeft() == 0 and not ns.avoidedMaps()[1440], "/fr unskip brings them back")
end
-- Level 34 at Brackenwall Village with a nearly full log of quests from other zones and the hearthstone ready: quest in
-- Dustwallow Marsh, don't hearth or fly off to hand in a quest elsewhere while there's work here.
do
  local log, ids = {}, {}
  for id, q in pairs(ns.Q) do
    if q.lv >= 30 and q.lv <= 36 and q.sm ~= 1445 and q.em ~= 1445 and q.om ~= 1445 and q.kind ~= "i" and not q.flags:find("[dgr]") then ids[#ids + 1] = id end
  end
  table.sort(ids)
  for i = 1, math.min(38, #ids) do log[ids[i]] = { complete = (i % 4 == 0) } end
  local steps = ns.Plan({ level = 34, xp = 1000, xpMax = ns.XP_TO_LEVEL[34], classBit = 128, raceBit = 16, map = 1445, x = 36.5, y = 31.5,
    done = {}, log = log, opts = { skip = {} }, skills = {}, hearth = { map = 1454, x = 54, y = 68, name = "Orgrimmar" }, hearthCooldown = 0 })
  local here = 0
  for i = 1, 12 do if steps[i] and steps[i].map == 1445 and steps[i].kind ~= "ride" then here = here + 1 end end
  print("dustwallow: " .. here .. " of the first 12 steps in Dustwallow Marsh")
  for i = 1, 14 do local s = steps[i]; if s then print("  ", i, s.kind, s.mode or "", s.q and (s.q.title .. " [" .. s.q.id .. " L" .. s.q.lv .. "]") or "", ns.mapName(s.map or s.toMap), s.x, s.y, math.floor(s.time or 0)) end end
  assert(here >= 10, "stay in Dustwallow Marsh, got " .. here .. " of 12 steps there")
end
-- No planning in combat or for objective progress: plan once the fight is over, and only when the log really changed.
do
  local n0 = ns.perf.n
  fire("PLAYER_REGEN_DISABLED"); fire("ZONE_CHANGED_NEW_AREA"); flush()
  assert(ns.perf.n == n0, "no plan during combat")
  fire("PLAYER_REGEN_ENABLED"); flush()
  assert(ns.perf.n == n0 + 1, "one plan after combat")
  GetTime = function() return os.clock() * 1000 + 1e6 end
  fire("QUEST_LOG_UPDATE"); flush()
  local n1 = ns.perf.n
  GetTime = function() return os.clock() * 1000 + 2e6 end
  fire("QUEST_LOG_UPDATE"); flush()
  assert(ns.perf.n == n1, "same quest log: no new plan")
  SlashCmdList.FOREVERROUTE("perf")
end
-- 0.4 companion ------------------------------------------------------------------------------------------------
local function base(level, map, x, y)
  local done = {}
  for id, q in pairs(ns.Q) do if q.lv <= level - 8 then done[id] = true end end
  return { level = level, xp = 1000, xpMax = ns.XP_TO_LEVEL[level], classBit = 128, raceBit = 16, map = map, x = x, y = y,
    done = done, log = {}, opts = { skip = {} }, skills = {} }
end
-- Each objective where it is: Tribes at War's three quilboar kinds are in three places.
do
  local q = ns.Q[878]
  if q and q.objs then
    local st = base(22, 1413, 44.6, 59.2)
    st.log = { [878] = { complete = false, objs = { { text = q.objs[1].name .. " slain: 3/3", finished = true }, { text = (q.objs[2] or q.objs[1]).name .. " slain: 0/3", finished = false } } } }
    local steps = ns.Plan(st)
    local d
    for _, s in ipairs(steps) do if s.q and s.q.id == 878 and s.kind == "do" then d = d or s end end
    print("objective step:", d and d.objName, d and d.map, d and d.x, d and d.y)
    assert(d and d.objName and d.objName ~= q.objs[1].name, "goes to the objective that isn't finished")
  else
    print("no objective data for 878: skipped")
  end
end
-- Town stops: new spells at the class trainer when one is close; a vendor when your bags are full.
do
  local st = base(24, 1454, 38.0, 85.0) -- Orgrimmar, by the mage trainers
  st.needs = { trainClass = 8, trainedAt = 20 }
  local steps = ns.Plan(st)
  print("trainer:", steps[1].kind, steps[1].name)
  assert(steps[1].kind == "train", "trainer first when you're next to one with two levels of spells waiting")
  st.needs = { trainClass = 8, trainedAt = 24, sell = 2, repair = 2 }
  steps = ns.Plan(st)
  local v
  for i = 1, 3 do if steps[i] and steps[i].kind == "vendor" then v = steps[i] end end
  print("vendor:", v and v.name, v and v.repair, v and v.sell)
  assert(v and v.repair, "full bags and broken gear: a repair vendor")
end
-- A quest that starts from an item in your bags: open it first.
do
  local id
  for qid, q in pairs(ns.Q) do if q.kind == "i" and q.lv >= 18 and q.lv <= 24 and q.em and q.em > 0 and q.min <= 22 and #q.pre == 0 and #q.any == 0 and not q.flags:find("[dgr]") then id = qid break end end
  if id then
    local st = base(22, 1413, 51.5, 30.5)
    st.bagStarts = { [id] = "A Strange Item" }
    local steps = ns.Plan(st)
    print("bag quest:", ns.Q[id].title, steps[1].kind, steps[1].q and steps[1].q.id, steps[1].item)
    assert(steps[1].kind == "accept" and steps[1].q.id == id and steps[1].item, "open the quest item first")
  end
end
-- Nothing left to quest: a grinding spot, not just "grind".
do
  local st = base(38, 1445, 36.5, 31.5)
  for id in pairs(ns.Q) do st.done[id] = true end
  local steps = ns.Plan(st)
  local g = steps[1]
  print("grind:", g.kind, g.mob, g.map and ns.mapName(g.map), g.lo, g.hi, g.seconds and math.floor(g.seconds / 60))
  assert(g.kind == "grind" and g.mob and g.map, "grind step names a camp")
end
-- Rested XP makes kills pay double: the same objective earns more kill XP.
do
  local st = base(30, 1413, 50, 50)
  local n = 0
  local a, b = ns.Plan(st), nil
  st.rested = 50000
  b = ns.Plan(st)
  local ka, kb = 0, 0
  for _, s in ipairs(a) do ka = ka + (s.killXp or 0) end
  for _, s in ipairs(b) do kb = kb + (s.killXp or 0) end
  print("kill XP without / with rested:", ka, kb)
  assert(kb > ka, "rested doubles kill XP")
end
-- Dungeons worth running, and planning one.
do
  local st = base(36, 1413, 51.5, 30.5)
  local adv = ns.DungeonAdvice(st, 3)
  for _, d in ipairs(adv) do print("dungeon:", d.dungeon.name, #d.quests, d.xp, #d.pickups) end
  assert(#adv > 0, "a dungeon with quests at 36")
  st.opts.dungeonRun = adv[1].dungeon.area
  local steps = ns.Plan(st)
  local run, acc = nil, 0
  for _, s in ipairs(steps) do
    if s.kind == "dungeon" then run = run or s end
    if s.kind == "accept" and s.q.flags:find("[dgr]") then acc = acc + 1 end
  end
  print("dungeon run:", run and run.name, run and run.count, "dungeon pickups", acc)
  assert(run and run.count > 0, "the run is a step")
end
-- Talent coach (mage, frost order).
do
  local talents = { { "Precision", 1, 2, 3 }, { "Improved Frostbolt", 1, 5, 5 }, { "Frostbite", 2, 0, 3 }, { "Frost Channeling", 3, 0, 3 } }
  UnitCharacterPoints = function() return 1 end
  GetNumTalentTabs = function() return 1 end
  GetTalentTabInfo = function() return "Frost", "", 7 end
  GetNumTalents = function() return #talents end
  GetTalentInfo = function(_, i) local t = talents[i]; return t[1], "", t[2], 1, t[3], t[4] end
  local learned
  LearnTalent = function(tab, i) learned = i end
  ns.ForgetTalents()
  local t = ns.NextTalent()
  print("talent:", t and t.name, t and t.rank, t and t.target)
  assert(t and t.name == "Frostbite", "next talent follows the order (Frostbite after Improved Frostbolt 3)")
  ns.UpdateUI(); ns.LearnNextTalent()
  assert(learned == 3, "learn clicks the right talent")
  UnitCharacterPoints = function() return 0 end; ns.ForgetTalents()
end
-- Planning a little per frame: no frame takes more than a few milliseconds, even the first plan after logging in.
do
  ns.planBudget = 3
  ns.Q, ns.X, ns.doneScanned, ns.zones = nil, nil, false, nil
  collectgarbage("collect") -- the old quest tables we just dropped: not part of a plan
  ns.perf.slice = 0
  local realYield, lastY, worstY, whereY = ns.planYield, os.clock(), 0, nil
  if os.getenv("FR_GAPS") then
    ns.planYield = function()
      local g = (os.clock() - lastY) * 1000
      if g > worstY then worstY, whereY = g, debug.traceback("", 2) end
      realYield(); lastY = os.clock()
    end
  end
  ns.Replan("budget")
  local frames = 0
  while ns.Planning() and frames < 2000 do ns.planRunner._scripts.OnUpdate(ns.planRunner, 0.016); frames = frames + 1 end
  print(string.format("first plan spread over %d frames, longest frame %.1f ms", frames, ns.perf.slice))
  if whereY then print("longest stretch without a yield", worstY, whereY) end
  ns.planYield = realYield
  assert(not ns.Planning() and #ns.steps > 0, "the plan finishes")
  assert(ns.perf.slice < 12, "no frame over 12 ms: " .. ns.perf.slice)
  ns.planBudget = 1e9
end
SlashCmdList.FOREVERROUTE("pace"); SlashCmdList.FOREVERROUTE("talents"); SlashCmdList.FOREVERROUTE("dungeon")
assert(chatErrors == 0, chatErrors .. " addon error(s) reported in chat")
print("ok")
