-- Builds addon/ForeverRoute/DataExtra.lua from QuestieDB's Forever data (https://github.com/Questie/QuestieDB, GPL-3.0):
-- what a levelling companion needs beyond the quest list in Data.lua.
--   svc      town services: class trainers, repairers, food and drink, innkeepers, general vendors (Horde-friendly)
--   qx       per quest: each objective's name and spot, elite mobs and their top level, the quest's usable item
--   grind    the best grinding spots for each level (dense, non-elite, hostile mobs)
--   dungeons level range (from the mobs inside), entrance (Classic ones), and the quests that send you there
-- Usage: lua5.1 scripts/build-forever-route-extra.lua <QuestieDB checkout> <output DataExtra.lua>

local root, out = arg[1], arg[2]
assert(root and out, "usage: lua5.1 build-forever-route-extra.lua <QuestieDB checkout> <out file>")
local here = (arg[0]:match("^(.*)[/\\]") or ".")
local qdb = dofile(here .. "/questiedb-read.lua")(root)
local Q, N, O, I, areaToMap = qdb.quests, qdb.npcs, qdb.objects, qdb.items, qdb.areaToMap

local floor = math.floor
local function clean(s) return ((s or ""):gsub("[|~;\n\r]", " "):gsub("\\", "/"):gsub('"', "''")) end
local function hasFlag(mask, f) return mask and floor(mask / f) % 2 == 1 end

-- Spawns as { uiMap, x, y }; spawns in a zone with no UiMap (an instance) are counted in `inside`.
local function spawns(row, field, inside)
  local t = {}
  for zone, list in pairs(row and row[field] or {}) do
    local map = areaToMap[zone]
    if map then
      for _, p in ipairs(list) do if p[1] and p[1] >= 0 then t[#t + 1] = { map, p[1], p[2] } end end
    elseif inside then
      inside[zone] = (inside[zone] or 0) + #list
    end
  end
  return t
end
local function npcSpawns(id, inside) return spawns(N[id], 7, inside) end
local function objSpawns(id, inside) return spawns(O[id], 4, inside) end

-- The busiest point of a set of spots (as in build-forever-route.lua) and how many spots are near it.
local function centre(list, radius)
  if #list == 0 then return nil, 0 end
  local r2 = (radius or 4) ^ 2
  local byMap = {}
  for _, p in ipairs(list) do byMap[p[1]] = (byMap[p[1]] or 0) + 1 end
  local best, bestN = nil, -1
  for m, n in pairs(byMap) do if n > bestN or (n == bestN and m < best) then best, bestN = m, n end end
  local pts = {}
  for _, p in ipairs(list) do if p[1] == best then pts[#pts + 1] = p end end
  local probe = pts
  if #pts > 120 then
    probe = {}
    local step = #pts / 120
    for i = 1, 120 do probe[i] = pts[floor((i - 1) * step) + 1] end
  end
  local bp, bn = pts[1], -1
  for _, a in ipairs(probe) do
    local n = 0
    for _, b in ipairs(pts) do
      local dx, dy = a[2] - b[2], a[3] - b[3]
      if dx * dx + dy * dy <= r2 then n = n + 1 end
    end
    if n > bn then bp, bn = a, n end
  end
  return bp, bn
end
local function xy(p) return string.format("%d~%.1f~%.1f", p[1], p[2], p[3]) end

-- ------------------------------------------------------------------ town services
local CLASS = { Warrior = 1, Paladin = 2, Hunter = 3, Rogue = 4, Priest = 5, Shaman = 7, Mage = 8, Warlock = 9, Druid = 11 }
local F = { VENDOR = 4, TRAINER = 16, INNKEEPER = 128, REPAIR = 16384 }
local svc = {}
for id, n in pairs(N) do
  local friendly, sub, flags = n[13] or "", n[14] or "", n[15] or 0
  if friendly:find("H") then
    local kinds = ""
    local cls = sub:match("^(%a+) Trainer$")
    if cls and CLASS[cls] and hasFlag(flags, F.TRAINER) then kinds = kinds .. "T" .. CLASS[cls] end
    if hasFlag(flags, F.REPAIR) then kinds = kinds .. "r" end
    if hasFlag(flags, F.INNKEEPER) then kinds = kinds .. "i" end
    if hasFlag(flags, F.VENDOR) and (sub:find("Food") or sub:find("Drink") or hasFlag(flags, F.INNKEEPER)) then kinds = kinds .. "f" end
    if hasFlag(flags, F.VENDOR) and kinds == "" and (sub:find("Trade") or sub:find("General") or sub:find("Supplies") or sub:find("Goods")) then kinds = "v" end
    if kinds ~= "" then
      local p = centre(npcSpawns(id), 2)
      if p then svc[#svc + 1] = string.format('"%s|%s|%s"', kinds, xy(p), clean(n[1])) end
    end
  end
end
table.sort(svc)

-- ------------------------------------------------------------------ per-quest objectives
local function npcName(id) return N[id] and N[id][1] or nil end
local qx, qxCount, eliteCount = {}, 0, 0
for id, q in pairs(Q) do
  local objs, elite, top = {}, false, 0
  -- A kill objective's mob counts as it is; for an item, the easiest mob that drops it (a rare elite that also drops
  -- the item doesn't make the quest an elite quest).
  local function mobs(list)
    local allElite, low = #list > 0, nil
    for _, nid in ipairs(list) do
      local n = N[nid]
      if n then
        if not ((n[6] or 0) == 1 or (n[6] or 0) == 2) then allElite = false end
        if not low or (n[5] or 0) < low then low = n[5] or 0 end
      end
    end
    if allElite then elite = true end
    if low and low > top then top = low end
  end
  local function add(name, list)
    local p = centre(list)
    if name and name ~= "" then objs[#objs + 1] = clean(name) .. "~" .. (p and xy(p) or "0~0~0") end
  end
  local o = q[10]
  if o then
    for _, c in ipairs(o[1] or {}) do mobs({ c[1] }); add(c[2] or npcName(c[1]), npcSpawns(c[1])) end
    for _, c in ipairs(o[2] or {}) do add(c[2] or (O[c[1]] and O[c[1]][1]), objSpawns(c[1])) end
    for _, c in ipairs(o[3] or {}) do
      local item, list = I[c[1]], {}
      if item then
        mobs(item[2] or {})
        for _, nid in ipairs(item[2] or {}) do for _, p in ipairs(npcSpawns(nid)) do list[#list + 1] = p end end
        for _, oid in ipairs(item[3] or {}) do for _, p in ipairs(objSpawns(oid)) do list[#list + 1] = p end end
      end
      add(c[2] or (item and item[1]), list)
    end
    for _, k in ipairs(o[5] or {}) do
      local list = {}
      mobs(k[1] or {})
      for _, nid in ipairs(k[1] or {}) do for _, p in ipairs(npcSpawns(nid)) do list[#list + 1] = p end end
      add(k[3] or npcName(k[2]) or npcName((k[1] or {})[1]), list)
    end
  end
  -- The item you use for the quest: the one the giver hands you, or the one a "use this" objective names.
  local use = q[11] or 0
  for _, s in ipairs(o and o[6] or {}) do if s[3] then use = s[3] end end
  if #objs > 0 or elite or use > 0 then
    if elite then eliteCount = eliteCount + 1 end
    qx[#qx + 1] = string.format('[%d]="%s|%d|%d|%s"', id, elite and "e" or "", top, use, table.concat(objs, ";"))
    qxCount = qxCount + 1
  end
end
table.sort(qx)

-- ------------------------------------------------------------------ grinding spots
local CITY = { [1453] = true, [1454] = true, [1455] = true, [1456] = true, [1457] = true, [1458] = true }
local camps = {}
for id, n in pairs(N) do
  local lo, hi, rank, friendly = n[4] or 0, n[5] or 0, n[6] or 0, n[13]
  if (friendly == nil or friendly == "") and rank == 0 and lo >= 5 and hi <= 63 and (n[15] or 0) == 0 then
    local list = npcSpawns(id)
    if #list >= 12 then
      local p, count = centre(list, 6)
      if p and count >= 10 and not CITY[p[1]] then camps[#camps + 1] = { name = clean(n[1]), p = p, lo = lo, hi = hi, n = count } end
    end
  end
end
local grind = {}
for L = 5, 60 do
  local best = {}
  for _, c in ipairs(camps) do
    -- Mobs at your level up to 2 above: the XP per kill is best and they die fast enough.
    if c.lo <= L + 2 and c.hi >= L and c.lo >= L - 3 then best[#best + 1] = c end
  end
  table.sort(best, function(a, b) return a.n > b.n end)
  local row, seenMap = {}, {}
  for _, c in ipairs(best) do
    if not seenMap[c.p[1]] then
      seenMap[c.p[1]] = true
      row[#row + 1] = string.format("%s~%s~%d~%d~%d", c.name, xy(c.p), c.lo, c.hi, c.n)
      if #row >= 6 then break end
    end
  end
  if #row > 0 then grind[#grind + 1] = string.format('[%d]="%s"', L, table.concat(row, ";")) end
end

-- ------------------------------------------------------------------ dungeons
-- Instance area ids, with the entrance for the Classic ones (uiMap and position; Classic's, may be off in Forever).
local DUNGEONS = {
  [2437] = { "Ragefire Chasm", 1454, 52.8, 49.0 },
  [718] = { "Wailing Caverns", 1413, 46.0, 36.4 },
  [1581] = { "The Deadmines", 1436, 42.6, 71.8 },
  [209] = { "Shadowfang Keep", 1421, 44.8, 67.8 },
  [719] = { "Blackfathom Deeps", 1440, 14.2, 14.0 },
  [717] = { "The Stockade" },
  [721] = { "Gnomeregan", 1426, 24.3, 39.8 },
  [491] = { "Razorfen Kraul", 1413, 42.3, 89.9 },
  [796] = { "Scarlet Monastery", 1420, 83.0, 33.5 },
  [722] = { "Razorfen Downs", 1441, 47.5, 23.5 },
  [1337] = { "Uldaman", 1418, 42.4, 13.0 },
  [1176] = { "Zul'Farrak", 1446, 38.7, 20.0 },
  [2100] = { "Maraudon", 1443, 29.1, 62.5 },
  [1417] = { "Sunken Temple", 1435, 69.6, 53.5 },
  [1584] = { "Blackrock Depths", 1428, 29.4, 38.0 },
  [1583] = { "Blackrock Spire", 1428, 29.4, 38.0 },
  [2557] = { "Dire Maul", 1444, 59.0, 44.0 },
  [2057] = { "Scholomance", 1422, 69.7, 73.2 },
  [2017] = { "Stratholme", 1423, 31.3, 15.7 },
  -- Forever's own instances: entrances not in the data yet.
  [16544] = { "City of Dalaran" }, [16550] = { "The Drowned City" }, [16554] = { "Blackmaw Hold" },
  [16611] = { "Ruins of Lordaeron" }, [16620] = { "Alcaz Prison" }, [16667] = { "The Shaper's Terrace" },
  [16732] = { "Excavation Site: Wetlands" }, [16842] = { "Kroldok Stronghold" }, [16871] = { "The Barrow Deeps" },
  [16919] = { "The Hall of Thanes" }, [17191] = { "Manor Mistmantle" }, [17803] = { "Blackrock Depths" },
  [17804] = { "Blackrock Spire" },
}
-- Sub-areas count as their dungeon (Scarlet Monastery's wings, Dire Maul's quarters).
local E = {}
do
  local env = setmetatable({}, { __index = _G })
  local Lib = { Enum = {} }
  local f = loadfile(root .. "/src/corrections/enum/zones.lua")
  if f then setfenv(f, env); pcall(f, nil, Lib) end
  E = Lib.Enum.zoneIDs or {}
end
local parent = {}
for name, id in pairs(E) do
  for pname, pid in pairs(E) do
    if DUNGEONS[pid] and name ~= pname and name:sub(1, #pname + 1) == pname .. "_" then parent[id] = pid end
  end
end
for id in pairs(DUNGEONS) do parent[id] = id end
parent[1477] = 1417 -- The Temple of Atal'Hakkar is the Sunken Temple
local dmobs, dquests = {}, {}
for id, n in pairs(N) do
  if (n[13] == nil or n[13] == "") and (n[4] or 0) > 1 then
    for zone in pairs(n[7] or {}) do
      local d = parent[zone]
      if d then dmobs[d] = dmobs[d] or {}; table.insert(dmobs[d], n[4]) end
    end
  end
end
for id, q in pairs(Q) do
  local d = q[17] and parent[q[17]]
  if d then dquests[d] = dquests[d] or {}; table.insert(dquests[d], id) end
end
local dun = {}
for id, d in pairs(DUNGEONS) do
  local lv = dmobs[id] or {}
  table.sort(lv)
  local qs = dquests[id] or {}
  table.sort(qs)
  if #lv >= 5 then
    local lo = lv[math.max(1, floor(#lv * 0.1))] or 0
    local hi = lv[math.max(1, floor(#lv * 0.9))] or 0
    dun[#dun + 1] = string.format('{%d,"%s",%d,%d,%d,%.1f,%.1f,"%s"}', id, clean(d[1]), lo, hi, d[2] or 0, d[3] or 0, d[4] or 0,
      table.concat(qs, " "))
  end
end
table.sort(dun)

-- ------------------------------------------------------------------ items that start a quest when you loot them
local istart = {}
for id, it in pairs(I) do
  if it[5] and it[5] > 0 then istart[#istart + 1] = string.format("[%d]=%d", id, it[5]) end
end
table.sort(istart)

local fh = assert(io.open(out, "w"))
fh:write("-- Forever Route extras from QuestieDB (https://github.com/Questie/QuestieDB, GPL-3.0), built ", os.date("!%Y-%m-%d"), ".\n")
fh:write("-- Do not edit: scripts/build-forever-route-extra.lua makes it.\n")
fh:write("-- svc: \"kinds|map~x~y|name\" (T<class> trainer, r repair, i innkeeper, f food and drink, v vendor)\n")
fh:write("-- qx[quest] = \"e if elite mobs|their top level|item you use|objective~map~x~y;...\"\n")
fh:write("-- grind[level] = \"mob~map~x~y~lo~hi~count;...\"   dungeons: {area, name, lo, hi, entrance map, x, y, \"quests\"}\n")
fh:write("local _, ns = ...\n")
fh:write("ns.extra = {\n")
fh:write("svc = {", table.concat(svc, ",\n"), "},\n")
fh:write("qx = {\n", table.concat(qx, ",\n"), "\n},\n")
fh:write("grind = {\n", table.concat(grind, ",\n"), "\n},\n")
fh:write("dungeons = {\n", table.concat(dun, ",\n"), "\n},\n")
fh:write("istart = {", table.concat(istart, ","), "},\n")
fh:write("}\n")
fh:close()
io.stderr:write(string.format("extras: %d services, %d quests with objective spots (%d with elites), %d grind levels, %d dungeons\n",
  #svc, qxCount, eliteCount, #grind, #dun))
