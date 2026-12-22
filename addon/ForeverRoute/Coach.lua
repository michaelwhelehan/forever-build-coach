-- Forever Route companion: learns your pace, tracks your XP per hour, knows when you need a trainer, a vendor or an inn,
-- opens quests that start from items in your bags, coaches talents, quest rewards and gear, and takes the clicks out of
-- questing (optional auto accept and hand-in, selling junk, repairs, a button for the current quest's item).
-- Everything here is light: it reacts to events (bags, durability, XP) and caches what it finds; nothing runs per frame
-- except a one-second check of your speed and position.

local _, ns = ...
local floor, min, max = math.floor, math.min, math.max

local function now() return GetTime and GetTime() or 0 end
BINDING_HEADER_FOREVERROUTE = "Forever Route"
_G["BINDING_NAME_CLICK ForeverRouteItemButton:LeftButton"] = "Use the current quest's item"
local function opts() return ns.opts() end
local function inCombat() return InCombatLockdown and InCombatLockdown() end
local playerClass = UnitClass and select(2, UnitClass("player")) or "MAGE"
local classId = UnitClass and select(3, UnitClass("player")) or 8

-- ------------------------------------------------------------------ your pace

local function paceDB()
  local d = ns.charDB()
  d.pace = d.pace or { mul = 1, n = 0, runN = 0 }
  return d.pace
end
ns.paceDB = paceDB

-- The objective step you're on: timed from arriving at its spot until the game says that objective is done.
local watch
local lastObjs = {} -- [quest] = { [objective text without counts] = finished }
local function objKey(text) return ((text or ""):gsub("[%d/]+", ""):gsub("%s+$", "")) end

local function sample(measured, base)
  if not base or base <= 0 or measured < 15 then return end
  local ratio = measured / base
  if ratio < 0.15 or ratio > 6 then return end -- a death, a break or a mob someone else tagged: not your pace
  local p = paceDB()
  local w = p.n < 5 and 0.3 or 0.12
  p.mul = max(0.5, min(2.5, p.mul + (ratio - p.mul) * w))
  p.n = p.n + 1
end

-- After each plan: start watching the new current step if it's an objective.
function ns.OnPlanned()
  local s = ns.steps and ns.steps[1]
  if s and s.kind == "do" and s.q and s.base then
    if not watch or watch.q ~= s.q.id or watch.obj ~= s.objName then
      watch = { q = s.q.id, obj = s.objName and s.objName:lower(), base = s.base, map = s.map, x = s.x, y = s.y }
    end
  end
  if ns.UpdateItemButton then ns.UpdateItemButton() end
end

-- An objective just finished: was it the one we were timing?
local function objectiveFinished(qid, text)
  if not watch or watch.q ~= qid or not watch.arrived then return end
  if watch.obj and not text:lower():find(watch.obj, 1, true) then return end
  if opts().learnPace ~= false then sample(now() - watch.arrived, watch.base) end
  watch = nil
end

-- Core reads the quest log (at most once a second) and hands it here.
function ns.OnLogRead(log)
  for id, e in pairs(log) do
    local prev = lastObjs[id]
    local cur = {}
    for _, o in ipairs(e.objs or {}) do
      local k = objKey(o.text)
      cur[k] = o.finished
      if prev and o.finished and prev[k] == false then objectiveFinished(id, o.text) end
    end
    if e.complete and prev and prev.__open then objectiveFinished(id, "") end
    cur.__open = not e.complete
    lastObjs[id] = cur
  end
end

-- Your running speed (it changes when you get a mount) and arriving at the watched spot: checked once a second.
local ticker = CreateFrame("Frame")
local acc = 0
ticker:SetScript("OnUpdate", function(_, elapsed)
  acc = acc + elapsed
  if acc < 1 then return end
  acc = 0
  if ns.onTaxi and ns.onTaxi() then return end
  local speed = GetUnitSpeed and GetUnitSpeed("player") or 0
  if speed > 3 and speed < 30 and not (IsSwimming and IsSwimming()) then
    local p = paceDB()
    p.run = p.run and (p.run + (speed - p.run) * 0.05) or speed
    p.runN = (p.runN or 0) + 1
  end
  if watch and not watch.arrived and watch.map and ns.position then
    local pos = ns.position()
    if pos.map and ns.yards(pos.map, pos.x, pos.y, watch.map, watch.x, watch.y) < 70 then watch.arrived = now() end
  end
end)

-- ------------------------------------------------------------------ XP per hour

local xpEvents, lastXp, lastMax, lastLevel, sessionStart = {}, nil, nil, nil, nil
local function onXp()
  local xp, mx, lv = UnitXP("player"), UnitXPMax("player"), UnitLevel("player")
  local t = now()
  sessionStart = sessionStart or t
  if lastXp then
    local gained = (lv == lastLevel) and (xp - lastXp) or ((lastMax - lastXp) + xp)
    if gained > 0 then xpEvents[#xpEvents + 1] = { t, gained } end
  end
  lastXp, lastMax, lastLevel = xp, mx, lv
  while xpEvents[1] and t - xpEvents[1][1] > 3600 do table.remove(xpEvents, 1) end
end

-- XP per hour over the last hour of play (or since you logged in), and seconds to the next level at that rate.
function ns.XpRate()
  if not sessionStart then return nil end
  local t = now()
  local span = min(3600, t - sessionStart)
  if span < 300 then return nil end -- five minutes before saying anything
  local sum = 0
  for _, e in ipairs(xpEvents) do sum = sum + e[2] end
  local rate = sum / span * 3600
  if rate <= 0 then return 0 end
  local left = (UnitXPMax("player") or 0) - (UnitXP("player") or 0)
  return rate, left / rate * 3600
end

-- ------------------------------------------------------------------ what you need in town

local needs = { repair = 0, sell = 0, food = 0 }
local bagStarts = {}  -- [quest] = item name: quest starters in your bags
local bagItems = {}   -- [item id] = true
local container = C_Container or {}
local function numSlots(bag)
  local f = container.GetContainerNumSlots or GetContainerNumSlots
  return f and f(bag) or 0
end
local function freeSlots(bag)
  local f = container.GetContainerNumFreeSlots or GetContainerNumFreeSlots
  if not f then return 0, 0 end
  return f(bag)
end
local function itemInfo(bag, slot)
  if container.GetContainerItemInfo then
    local i = container.GetContainerItemInfo(bag, slot)
    if i then return i.itemID, i.quality, i.hyperlink, i.stackCount, i.hasNoValue end
    return nil
  end
  if not GetContainerItemInfo then return nil end
  local _, count, _, quality, _, _, link, _, noValue, id = GetContainerItemInfo(bag, slot)
  return id, quality, link, count, noValue
end
local function questInfo(bag, slot)
  if container.GetContainerItemQuestInfo then
    local i = container.GetContainerItemQuestInfo(bag, slot)
    if i then return i.questID, i.isActive end
  elseif GetContainerItemQuestInfo then
    local _, qid, active = GetContainerItemQuestInfo(bag, slot)
    return qid, active
  end
end

local function scanBags()
  local free, food = 0, 0
  local starts, items = {}, {}
  local X = ns.LoadExtra and ns.LoadExtra()
  for bag = 0, 4 do
    local slots = numSlots(bag)
    local f, kind = freeSlots(bag)
    if (kind or 0) == 0 then free = free + (f or 0) end
    for slot = 1, slots do
      local id, _, link, count = itemInfo(bag, slot)
      if id then
        items[id] = true
        local qid, active = questInfo(bag, slot)
        if not qid and X and X.istart[id] then qid = X.istart[id] end
        if qid and qid > 0 and not active and ns.Q and ns.Q[qid] then starts[qid] = (link and link:match("%[(.-)%]")) or "the item" end
        if GetItemInfoInstant then
          local _, _, _, _, _, classID, subclassID = GetItemInfoInstant(id)
          if classID == 0 and subclassID == 5 then food = food + (count or 1) end
        end
      end
    end
  end
  bagStarts, bagItems = starts, items
  local total = 0
  for bag = 0, 4 do total = total + numSlots(bag) end
  needs.sell = total == 0 and 0 or (free == 0 and 2 or (free <= 3 and 1 or 0)) -- no bags read: don't guess
  -- Mages conjure their food and water.
  needs.food = (playerClass ~= "MAGE" and food < 5) and 1 or 0
end

local function scanDurability()
  local worst = 1
  for slot = 1, 18 do
    local cur, mx = GetInventoryItemDurability and GetInventoryItemDurability(slot)
    if cur and mx and mx > 0 then worst = min(worst, cur / mx) end
  end
  needs.repair = worst <= 0.2 and 2 or (worst <= 0.45 and 1 or 0)
  needs.durability = worst
end

local function needsKey() return needs.repair .. needs.sell .. needs.food .. (ns.charDB().trainedAt or 0) end

-- What the planner gets from the companion (called from Core's plan).
function ns.CoachState(state)
  local o, p, db = opts(), paceDB(), ns.charDB()
  if o.learnPace ~= false and p.n >= 3 then state.paceMul = p.mul end
  if o.learnPace ~= false and (p.runN or 0) >= 30 and p.run then state.run = floor(p.run + 0.5) end
  state.rested = GetXPExhaustion and GetXPExhaustion() or 0
  db.trainedAt = db.trainedAt or state.level -- first time with this version: assume you're trained up
  state.needs = { trainClass = classId, trainedAt = db.trainedAt, repair = needs.repair, sell = needs.sell, food = needs.food }
  if next(bagStarts) then state.bagStarts = bagStarts end
end

-- ------------------------------------------------------------------ talents

-- Talent order per class, from Icy Veins' WoW: Forever levelling guides (low confidence: one community guide; check the
-- trees in game). Each entry: talent name, rank to reach. The coach suggests the first one you can take.
local TALENTS = {
  MAGE = { guide = "Icy Veins frost levelling", order = {
    { "Precision", 2 }, { "Improved Frostbolt", 3 }, { "Frostbite", 3 }, { "Improved Frostbolt", 5 }, { "Ice Lance", 1 },
    { "Ice Shards", 5 }, { "Shatter", 3 }, { "Ice Block", 1 }, { "Improved Frost Nova", 2 }, { "Fingers of Frost", 2 },
    { "Cold Snap", 1 }, { "Improved Cone of Cold", 3 }, { "Frost Channeling", 3 }, { "Improved Blizzard", 1 },
    { "Ice Barrier", 1 }, { "Precision", 3 }, { "Winter's Chill", 5 }, { "Arctic Reach", 2 }, { "Permafrost", 3 },
    { "Improved Blizzard", 3 }, { "Frost Warding", 2 }, { "Wand Specialization", 2 }, { "Arcane Resilience", 1 },
  } },
}

local function talentPoints()
  if UnitCharacterPoints then return UnitCharacterPoints("player") or 0 end
  if GetUnspentTalentPoints then return GetUnspentTalentPoints() or 0 end
  return 0
end

-- The next talent to take: { name, rank, target, tab, index, free, note }, or nil with no points to spend.
local talentCache, talentCacheAt = nil, -1
function ns.NextTalent()
  -- Cached until your points or level change (the window asks on every update).
  local key = talentPoints() * 100 + (UnitLevel("player") or 0)
  if talentCacheAt == key then return talentCache end
  talentCache, talentCacheAt = ns.NextTalentNow(), key
  return talentCache
end
function ns.ForgetTalents() talentCacheAt = -1 end
function ns.NextTalentNow()
  local free = talentPoints()
  if free <= 0 or not GetNumTalentTabs then return nil end
  local plan = TALENTS[playerClass]
  if not plan then return { free = free } end
  local byName, spent = {}, {}
  for tab = 1, GetNumTalentTabs() do
    local a, b, c, d, e = GetTalentTabInfo(tab)
    spent[tab] = (type(c) == "number" and c) or (type(e) == "number" and e) or 0
    for i = 1, (GetNumTalents(tab) or 0) do
      local name, _, tier, _, rank, maxRank = GetTalentInfo(tab, i)
      if name then byName[name] = { tab = tab, i = i, tier = tier or 1, rank = rank or 0, max = maxRank or 1 } end
    end
  end
  local note
  if byName["Frostbite"] and byName["Frostbite"].rank > 0 and byName["Fingers of Frost"] and byName["Fingers of Frost"].rank > 0 then
    note = "Frostbite shares its proc with Fingers of Frost: respec it into Improved Frost Nova and Permafrost when convenient."
  end
  for _, e in ipairs(plan.order) do
    local t = byName[e[1]]
    if t and t.rank < min(e[2], t.max) and spent[t.tab] >= (t.tier - 1) * 5 then
      return { name = e[1], rank = t.rank, target = min(e[2], t.max), tab = t.tab, index = t.i, free = free, note = note, guide = plan.guide }
    end
  end
  return { free = free, note = note }
end

function ns.LearnNextTalent()
  local t = ns.NextTalent()
  if not t or not t.name then return end
  if inCombat() then ns.msg("can't learn talents in combat.") return end
  if LearnTalent then
    LearnTalent(t.tab, t.index)
    ns.ForgetTalents()
    ns.msg(string.format("learned %s (rank %d of %d).", t.name, ns.int(t.rank + 1), ns.int(t.target)))
  end
end

-- ------------------------------------------------------------------ gear: score items for your class

local WEIGHTS = {
  MAGE    = { INTELLECT = 1, SPIRIT = 0.5, STAMINA = 0.6, SPELL_POWER = 1.1, CRIT = 8, HIT = 8, ARMOR = 0.004, DPS = 0.5 },
  WARLOCK = { INTELLECT = 0.9, SPIRIT = 0.4, STAMINA = 0.8, SPELL_POWER = 1.1, CRIT = 7, HIT = 8, ARMOR = 0.004, DPS = 0.5 },
  PRIEST  = { INTELLECT = 1, SPIRIT = 0.9, STAMINA = 0.6, SPELL_POWER = 1, HEAL = 0.6, CRIT = 6, ARMOR = 0.004, DPS = 0.5 },
  WARRIOR = { STRENGTH = 1, AGILITY = 0.7, STAMINA = 0.7, ATTACK_POWER = 0.5, CRIT = 10, HIT = 10, ARMOR = 0.02, DPS = 3 },
  ROGUE   = { AGILITY = 1, STRENGTH = 0.5, STAMINA = 0.5, ATTACK_POWER = 0.5, CRIT = 10, HIT = 10, ARMOR = 0.01, DPS = 3 },
  HUNTER  = { AGILITY = 1, STAMINA = 0.5, INTELLECT = 0.3, ATTACK_POWER = 0.4, RANGED_ATTACK_POWER = 0.5, CRIT = 10, HIT = 10, ARMOR = 0.01, DPS = 2 },
  SHAMAN  = { STRENGTH = 0.7, AGILITY = 0.5, INTELLECT = 0.7, STAMINA = 0.6, SPIRIT = 0.3, SPELL_POWER = 0.8, ATTACK_POWER = 0.4, CRIT = 8, ARMOR = 0.01, DPS = 2.5 },
  PALADIN = { STRENGTH = 1, AGILITY = 0.5, INTELLECT = 0.5, STAMINA = 0.7, SPELL_POWER = 0.5, CRIT = 8, ARMOR = 0.01, DPS = 3 },
  DRUID   = { STRENGTH = 0.6, AGILITY = 0.7, INTELLECT = 0.7, STAMINA = 0.6, SPIRIT = 0.4, SPELL_POWER = 0.8, ATTACK_POWER = 0.4, CRIT = 8, ARMOR = 0.01, DPS = 1 },
}
-- The game's stat keys (ITEM_MOD_INTELLECT_SHORT, ITEM_MOD_SPELL_DAMAGE_DONE, RESISTANCE0_NAME, ...) to our stats.
local STAT_KEYS = {
  { "SPELL_POWER", "SPELL_POWER" }, { "SPELL_DAMAGE", "SPELL_POWER" }, { "DAMAGE_DONE", "SPELL_POWER" }, { "HEALING", "HEAL" },
  { "RANGED_ATTACK_POWER", "RANGED_ATTACK_POWER" }, { "ATTACK_POWER", "ATTACK_POWER" }, { "CRIT", "CRIT" }, { "HIT", "HIT" },
  { "INTELLECT", "INTELLECT" }, { "SPIRIT", "SPIRIT" }, { "STAMINA", "STAMINA" }, { "STRENGTH", "STRENGTH" },
  { "AGILITY", "AGILITY" }, { "RESISTANCE0", "ARMOR" }, { "DAMAGE_PER_SECOND", "DPS" },
}
local statCache = {}
local function statScore(link)
  if not link then return nil end
  local c = statCache[link]
  if c then return c end
  local stats = GetItemStats and GetItemStats(link)
  if not stats then return nil end
  local w, s = WEIGHTS[playerClass] or WEIGHTS.MAGE, 0
  for key, v in pairs(stats) do
    for _, m in ipairs(STAT_KEYS) do
      if key:find(m[1], 1, true) then s = s + v * (w[m[2]] or 0) break end
    end
  end
  statCache[link] = s
  return s
end

-- Highest armour type and weapon kinds each class can use (Classic's rules: mail and plate from level 40).
local ARMOR = { MAGE = 1, PRIEST = 1, WARLOCK = 1, ROGUE = 2, DRUID = 2, HUNTER = 2, SHAMAN = 2, WARRIOR = 3, PALADIN = 3 }
local ARMOR40 = { HUNTER = 3, SHAMAN = 3, WARRIOR = 4, PALADIN = 4 }
local WEAPONS = {
  MAGE = { [15] = 1, [10] = 1, [7] = 1, [19] = 1 }, WARLOCK = { [15] = 1, [10] = 1, [7] = 1, [19] = 1 },
  PRIEST = { [15] = 1, [10] = 1, [4] = 1, [19] = 1 },
  ROGUE = { [15] = 1, [7] = 1, [4] = 1, [13] = 1, [2] = 1, [3] = 1, [18] = 1, [16] = 1 },
  DRUID = { [15] = 1, [10] = 1, [4] = 1, [5] = 1, [13] = 1, [6] = 1 },
  HUNTER = { [0] = 1, [1] = 1, [7] = 1, [8] = 1, [6] = 1, [10] = 1, [15] = 1, [13] = 1, [2] = 1, [3] = 1, [18] = 1, [16] = 1 },
  SHAMAN = { [0] = 1, [1] = 1, [4] = 1, [5] = 1, [10] = 1, [15] = 1, [13] = 1 },
  PALADIN = { [0] = 1, [1] = 1, [4] = 1, [5] = 1, [7] = 1, [8] = 1, [6] = 1 },
  WARRIOR = { [0] = 1, [1] = 1, [4] = 1, [5] = 1, [7] = 1, [8] = 1, [6] = 1, [10] = 1, [15] = 1, [13] = 1, [2] = 1, [3] = 1, [18] = 1, [16] = 1 },
}
local SLOTS = {
  INVTYPE_HEAD = { 1 }, INVTYPE_NECK = { 2 }, INVTYPE_SHOULDER = { 3 }, INVTYPE_CHEST = { 5 }, INVTYPE_ROBE = { 5 },
  INVTYPE_WAIST = { 6 }, INVTYPE_LEGS = { 7 }, INVTYPE_FEET = { 8 }, INVTYPE_WRIST = { 9 }, INVTYPE_HAND = { 10 },
  INVTYPE_FINGER = { 11, 12 }, INVTYPE_TRINKET = { 13, 14 }, INVTYPE_CLOAK = { 15 }, INVTYPE_WEAPON = { 16 },
  INVTYPE_2HWEAPON = { 16 }, INVTYPE_WEAPONMAINHAND = { 16 }, INVTYPE_WEAPONOFFHAND = { 17 }, INVTYPE_SHIELD = { 17 },
  INVTYPE_HOLDABLE = { 17 }, INVTYPE_RANGED = { 18 }, INVTYPE_RANGEDRIGHT = { 18 }, INVTYPE_THROWN = { 18 }, INVTYPE_RELIC = { 18 },
}

local function canUse(link, level)
  local _, _, _, _, reqLevel, _, _, _, equipLoc, _, _, classID, subclassID = GetItemInfo(link)
  if not equipLoc or not SLOTS[equipLoc] then return false end
  if reqLevel and reqLevel > level then return false end
  if classID == 4 and subclassID and subclassID >= 1 and subclassID <= 4 and equipLoc ~= "INVTYPE_CLOAK" then
    local cap = (level >= 40 and ARMOR40[playerClass]) or ARMOR[playerClass] or 1
    if subclassID > cap then return false end
  end
  if classID == 4 and subclassID == 6 and not (playerClass == "WARRIOR" or playerClass == "PALADIN" or playerClass == "SHAMAN") then return false end
  if classID == 2 and not (WEAPONS[playerClass] or {})[subclassID] then return false end
  return true, equipLoc
end

-- How much better an item is than what you wear in its slot (score points), and the slot's name.
local function upgradeOf(link, level)
  local ok, equipLoc = canUse(link, level or UnitLevel("player"))
  if not ok then return nil end
  local score = statScore(link)
  if not score then return nil end
  local worst
  for _, slot in ipairs(SLOTS[equipLoc]) do
    local cur = GetInventoryItemLink("player", slot)
    local s = cur and statScore(cur) or 0
    if equipLoc == "INVTYPE_2HWEAPON" then
      local off = GetInventoryItemLink("player", 17)
      s = s + (off and statScore(off) or 0)
    end
    if not worst or s < worst then worst = s end
  end
  return score - (worst or 0), equipLoc
end
ns.UpgradeOf = upgradeOf

-- The best upgrade sitting in your bags: { link, gain }.
local function scanUpgrades()
  if opts().coach == false then ns.upgrade = nil return end
  local best
  local level = UnitLevel("player")
  for bag = 0, 4 do
    for slot = 1, numSlots(bag) do
      local id, quality, link = itemInfo(bag, slot)
      if link and (quality or 0) >= 1 then
        local gain = upgradeOf(link, level)
        if gain and gain > 2 and (not best or gain > best.gain) then best = { link = link, gain = gain } end
      end
    end
  end
  ns.upgrade = best
end

function ns.EquipUpgrade()
  local u = ns.upgrade
  if not u then return end
  if inCombat() then ns.msg("can't change gear in combat.") return end
  if EquipItemByName then EquipItemByName(u.link) end
end

-- ------------------------------------------------------------------ quest rewards

local rewardGlow
local function rewardButton(i)
  return _G["QuestInfoRewardsFrameQuestInfoItem" .. i] or _G["QuestInfoItem" .. i] or _G["QuestRewardItem" .. i]
end
local function pickReward()
  if rewardGlow then rewardGlow:Hide() end
  local n = GetNumQuestChoices and GetNumQuestChoices() or 0
  if n < 2 or opts().coach == false then return end
  local level = UnitLevel("player")
  local bestUp, bestUpGain, bestSell, bestSellValue
  for i = 1, n do
    local link = GetQuestItemLink("choice", i)
    if link then
      local gain = upgradeOf(link, level + 2)
      if gain and gain > 0 and (not bestUpGain or gain > bestUpGain) then bestUp, bestUpGain = i, gain end
      local sell = select(11, GetItemInfo(link)) or 0
      local _, _, cnt = GetQuestItemInfo("choice", i)
      sell = sell * (cnt or 1)
      if not bestSellValue or sell > bestSellValue then bestSell, bestSellValue = i, sell end
    end
  end
  local pick = bestUp or bestSell
  if not pick then return end
  local link = GetQuestItemLink("choice", pick)
  if bestUp then
    ns.msg(string.format("reward pick: %s (an upgrade for you, +%d by Forever Route's stat weights).", link, ns.int(bestUpGain)))
  else
    ns.msg(string.format("reward pick: %s (no upgrade among them; it sells for the most).", link))
  end
  local b = rewardButton(pick)
  if b then
    rewardGlow = rewardGlow or b:CreateTexture(nil, "OVERLAY")
    rewardGlow:SetParent(b)
    rewardGlow:ClearAllPoints()
    rewardGlow:SetAllPoints(b)
    rewardGlow:SetTexture("Interface\\Buttons\\CheckButtonHilight")
    rewardGlow:SetBlendMode("ADD")
    rewardGlow:Show()
  end
  return pick
end

-- ------------------------------------------------------------------ fewer clicks

-- A quest the route wants (in the plan, or worth doing and not skipped).
local titleIndex
local function wanted(id, title)
  if not id and title then
    if not titleIndex then
      titleIndex = {}
      for qid, q in pairs(ns.Q or {}) do titleIndex[q.title] = titleIndex[q.title] or qid end
    end
    id = titleIndex[title]
  end
  if not id or not ns.Q or not ns.Q[id] then return false end
  if ns.skipList()[id] then return false end
  if ns.routeIds and ns.routeIds[id] then return true end
  local q = ns.Q[id]
  return not q.flags:find("[dgr]") and ns.worth(q, UnitLevel("player"), ns.opts())
end

local function auto() return not (IsShiftKeyDown and IsShiftKeyDown()) end

local function gossip()
  local o = opts()
  if not auto() or not C_GossipInfo then return end
  if o.autoTurnIn then
    for _, q in ipairs(C_GossipInfo.GetActiveQuests and C_GossipInfo.GetActiveQuests() or {}) do
      if q.isComplete and q.questID and not ns.skipList()[q.questID] then C_GossipInfo.SelectActiveQuest(q.questID) return end
    end
  end
  if o.autoAccept then
    for _, q in ipairs(C_GossipInfo.GetAvailableQuests and C_GossipInfo.GetAvailableQuests() or {}) do
      if wanted(q.questID, q.title) then C_GossipInfo.SelectAvailableQuest(q.questID) return end
    end
  end
end

local function greeting()
  local o = opts()
  if not auto() then return end
  if o.autoTurnIn and GetNumActiveQuests then
    for i = 1, GetNumActiveQuests() do
      local _, complete = GetActiveTitle(i)
      if complete then SelectActiveQuest(i) return end
    end
  end
  if o.autoAccept and GetNumAvailableQuests then
    for i = 1, GetNumAvailableQuests() do
      if wanted(nil, GetAvailableTitle(i)) then SelectAvailableQuest(i) return end
    end
  end
end

-- Merchant: sell grey items (a few at a time, so the server keeps up) and repair.
local function merchant()
  local o = opts()
  if o.autoRepair and CanMerchantRepair and CanMerchantRepair() then
    local cost = GetRepairAllCost and GetRepairAllCost() or 0
    if cost > 0 and GetMoney() >= cost then
      RepairAllItems()
      ns.msg("repaired for " .. (GetCoinTextureString and GetCoinTextureString(cost) or (cost .. "c")) .. ".")
    end
  end
  if o.autoSell then
    local list = {}
    for bag = 0, 4 do
      for slot = 1, numSlots(bag) do
        local id, quality, link, count, noValue = itemInfo(bag, slot)
        if id and quality == 0 and not noValue then list[#list + 1] = { bag, slot } end
      end
    end
    if #list == 0 then return end
    local use = container.UseContainerItem or UseContainerItem
    local i = 0
    local function sellNext()
      if not (MerchantFrame and MerchantFrame:IsShown()) then return end
      for _ = 1, 6 do
        i = i + 1
        local it = list[i]
        if not it then return end
        use(it[1], it[2])
      end
      C_Timer.After(0.3, sellNext)
    end
    sellNext()
    ns.msg(string.format("selling %d grey item%s.", ns.int(#list), #list == 1 and "" or "s"))
  end
end

-- ------------------------------------------------------------------ the quest item button

local itemButton
function ns.CreateItemButton(anchor)
  if itemButton or not anchor then return end
  local b = CreateFrame("Button", "ForeverRouteItemButton", UIParent, "SecureActionButtonTemplate")
  b:SetSize(34, 34)
  b:SetPoint("RIGHT", anchor, "LEFT", -6, 0)
  -- Key bindings click on key down when the game's "cast on key down" option is on.
  b:RegisterForClicks((GetCVarBool and GetCVarBool("ActionButtonUseKeyDown")) and "AnyDown" or "AnyUp")
  b.icon = b:CreateTexture(nil, "ARTWORK")
  b.icon:SetAllPoints()
  b.count = b:CreateFontString(nil, "OVERLAY", "NumberFontNormal")
  b.count:SetPoint("BOTTOMRIGHT", -2, 2)
  b:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square")
  if CreateFrame then b.cd = CreateFrame("Cooldown", nil, b, "CooldownFrameTemplate"); b.cd:SetAllPoints() end
  b:SetScript("OnEnter", function(self)
    if not self.itemID then return end
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    if GameTooltip.SetItemByID then GameTooltip:SetItemByID(self.itemID) end
    GameTooltip:AddLine("Forever Route: the current quest's item (bind a key in Key Bindings > AddOns)", 0.31, 0.76, 0.97, true)
    GameTooltip:Show()
  end)
  b:SetScript("OnLeave", function() GameTooltip:Hide() end)
  b:Hide()
  itemButton = b
end

-- The usable item for the quest you're on (or one of the next few): the one the data names, or any item in your bags
-- the game ties to that quest.
local function questItem()
  for i = 1, 3 do
    local s = ns.steps and ns.steps[i]
    local q = s and s.q
    if q and (s.kind == "do" or s.kind == "accept" and s.item) then
      if q.useItem and (GetItemCount(q.useItem) or 0) > 0 then return q.useItem end
      for bag = 0, 4 do
        for slot = 1, numSlots(bag) do
          local qid = questInfo(bag, slot)
          if qid == q.id then
            local id = itemInfo(bag, slot)
            if id and GetItemSpell and GetItemSpell(id) then return id end
          end
        end
      end
    end
    if s and s.kind ~= "ride" then break end
  end
end

local pendingButton = false
function ns.UpdateItemButton()
  local b = itemButton
  if not b then return end
  if inCombat() then pendingButton = true return end -- secure buttons can't change in combat
  pendingButton = false
  local id = opts().itemButton ~= false and ns.steps and questItem() or nil
  local shown = id and ForeverRouteFrame and ForeverRouteFrame:IsShown()
  if not shown then b:Hide(); b.itemID = nil return end
  if b.itemID ~= id then
    b:SetAttribute("type", "item")
    b:SetAttribute("item", "item:" .. id)
    b.icon:SetTexture((GetItemIcon and GetItemIcon(id)) or select(10, GetItemInfo(id)) or "Interface\\Icons\\INV_Misc_QuestionMark")
    b.itemID = id
  end
  local n = GetItemCount(id) or 0
  b.count:SetText(n > 1 and n or "")
  if b.cd and GetItemCooldown then
    local start, dur = GetItemCooldown(id)
    if start and dur then b.cd:SetCooldown(start, dur) end
  end
  b:Show()
end

-- ------------------------------------------------------------------ events

local ev = CreateFrame("Frame")
for _, e in ipairs({ "PLAYER_LOGIN", "PLAYER_XP_UPDATE", "PLAYER_LEVEL_UP", "BAG_UPDATE_DELAYED", "UPDATE_INVENTORY_DURABILITY",
  "TRAINER_SHOW", "MERCHANT_SHOW", "MERCHANT_CLOSED", "QUEST_DETAIL", "QUEST_PROGRESS", "QUEST_COMPLETE",
  "GOSSIP_SHOW", "QUEST_GREETING", "PLAYER_REGEN_ENABLED", "CHARACTER_POINTS_CHANGED", "PLAYER_EQUIPMENT_CHANGED",
  "BAG_UPDATE_COOLDOWN" }) do
  pcall(ev.RegisterEvent, ev, e)
end
local lastNeeds, bagTimer = nil, false
local function needsChanged()
  local k = needsKey()
  local starts = {}
  for id in pairs(bagStarts) do starts[#starts + 1] = id end
  table.sort(starts)
  k = k .. "|" .. table.concat(starts, ",")
  if k ~= lastNeeds then
    lastNeeds = k
    ns.RequestReplan("needs")
  end
end
-- Bags change in bursts (looting, selling): look at them once things settle.
local function bagsLater()
  if bagTimer then return end
  bagTimer = true
  C_Timer.After(1, ns.guard("bags", function()
    bagTimer = false
    if inCombat() then bagsLater() return end
    scanBags(); scanUpgrades(); needsChanged()
    if ns.UpdateUI then ns.UpdateUI() end
    ns.UpdateItemButton()
  end))
end

ev:SetScript("OnEvent", ns.guard("companion", function(_, e, a1)
  if e == "PLAYER_LOGIN" then
    lastXp, lastMax, lastLevel, sessionStart = UnitXP("player"), UnitXPMax("player"), UnitLevel("player"), now()
    scanDurability(); bagsLater()
  elseif e == "PLAYER_XP_UPDATE" or e == "PLAYER_LEVEL_UP" then
    onXp()
    if e == "PLAYER_LEVEL_UP" then
      C_Timer.After(1, function()
        local t = ns.NextTalent()
        if t and t.name and opts().coach ~= false then ns.msg(string.format("talent point: %s (%d/%d), %s. Click the talent line in the route window to learn it.", t.name, ns.int(t.rank + 1), ns.int(t.target), t.guide)) end
        if ns.UpdateUI then ns.UpdateUI() end
      end)
    end
  elseif e == "BAG_UPDATE_DELAYED" or e == "PLAYER_EQUIPMENT_CHANGED" then
    bagsLater()
  elseif e == "BAG_UPDATE_COOLDOWN" then
    if itemButton and itemButton:IsShown() then ns.UpdateItemButton() end
  elseif e == "UPDATE_INVENTORY_DURABILITY" then
    scanDurability(); needsChanged()
  elseif e == "TRAINER_SHOW" then
    if not (IsTradeskillTrainer and IsTradeskillTrainer()) then
      ns.charDB().trainedAt = UnitLevel("player")
      needsChanged()
    end
  elseif e == "MERCHANT_SHOW" then
    merchant()
  elseif e == "MERCHANT_CLOSED" then
    scanDurability(); bagsLater()
  elseif e == "QUEST_DETAIL" then
    if opts().autoAccept and auto() then
      local id = GetQuestID and GetQuestID()
      if wanted(id) or (id and bagStarts[id]) then AcceptQuest() end
    end
  elseif e == "QUEST_PROGRESS" then
    if opts().autoTurnIn and auto() and IsQuestCompletable and IsQuestCompletable() then CompleteQuest() end
  elseif e == "QUEST_COMPLETE" then
    local pick = pickReward()
    local n = GetNumQuestChoices and GetNumQuestChoices() or 0
    if opts().autoTurnIn and auto() and n <= 1 then GetQuestReward(n == 1 and 1 or 0) end
  elseif e == "GOSSIP_SHOW" then
    gossip()
  elseif e == "QUEST_GREETING" then
    greeting()
  elseif e == "PLAYER_REGEN_ENABLED" then
    if pendingButton then ns.UpdateItemButton() end
  elseif e == "CHARACTER_POINTS_CHANGED" then
    ns.ForgetTalents()
    if ns.UpdateUI then ns.UpdateUI() end
  end
end))
