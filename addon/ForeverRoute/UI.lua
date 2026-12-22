-- Forever Route window: a card for the step you're on (with its objectives from your quest log), the steps after it
-- grouped by zone, your XP bar with where the route takes you, an arrow to the current step and a minimap button.

local _, ns = ...

local W = 340            -- window width
local ROW_H = 20
local MAX_ROWS = 12
local C = {              -- colours
  bg = { 0.035, 0.04, 0.055 }, card = { 0.09, 0.1, 0.13 }, line = { 0.18, 0.2, 0.25 },
  accent = { 0.31, 0.76, 0.97 }, gold = { 1, 0.82, 0 }, dim = { 0.55, 0.58, 0.63 },
}
local KIND = {
  accept  = { label = "Accept",  icon = "Interface\\GossipFrame\\AvailableQuestIcon", color = { 1, 0.82, 0 } },
  ["do"]  = { label = "Do",      icon = "Interface\\Icons\\Ability_DualWield",       color = { 0.95, 0.45, 0.3 } },
  turnin  = { label = "Turn in", icon = "Interface\\GossipFrame\\ActiveQuestIcon",    color = { 0.35, 0.85, 0.45 } },
  travel  = { label = "Go to",   icon = "Interface\\Icons\\INV_Misc_Map_01",          color = { 0.31, 0.76, 0.97 } },
  abandon = { label = "Abandon", icon = "Interface\\Buttons\\UI-GroupLoot-Pass-Up",   color = { 1, 0.35, 0.35 } },
  grind   = { label = "Grind",   icon = "Interface\\Icons\\Ability_Warrior_BattleShout", color = { 0.75, 0.55, 1 } },
  train   = { label = "Train",   icon = "Interface\\Icons\\INV_Misc_Book_09",           color = { 1, 0.6, 1 } },
  vendor  = { label = "Vendor",  icon = "Interface\\Icons\\INV_Misc_Bag_10",            color = { 0.95, 0.75, 0.35 } },
  bind    = { label = "Bind",    icon = "Interface\\Icons\\INV_Misc_Rune_01",           color = { 0.4, 0.85, 1 } },
  dungeon = { label = "Dungeon", icon = "Interface\\Icons\\INV_Misc_Head_Dragon_01",    color = { 1, 0.45, 0.2 } },
}
-- Rides on the way: one look per kind.
local RIDE = {
  fly      = { label = "Fly",   icon = "Interface\\Icons\\Ability_Mount_Wyvern_01", color = { 0.4, 0.85, 1 } },
  hearth   = { label = "Hearth", icon = "Interface\\Icons\\INV_Misc_Rune_01",       color = { 0.4, 0.85, 1 } },
  zeppelin = { label = "Zeppelin", icon = "Interface\\Icons\\INV_Misc_Map_01",      color = { 0.4, 0.85, 1 } },
  boat     = { label = "Boat",  icon = "Interface\\Icons\\INV_Misc_Map_01",          color = { 0.4, 0.85, 1 } },
  lift     = { label = "Lift",  icon = "Interface\\Icons\\INV_Misc_Map_01",          color = { 0.4, 0.85, 1 } },
}
local function kindOf(s)
  if s and s.kind == "ride" then return RIDE[s.mode] or RIDE.boat end
  return s and KIND[s.kind] or KIND.grind
end
local DONE_ICON = "Interface\\RaidFrame\\ReadyCheck-Ready"
local ARROW_TEX = "Interface\\Minimap\\MinimapArrow"

local frame, arrow, minimapButton, toast
local currentKey

local function hex(c) return string.format("|cff%02x%02x%02x", ns.int(c[1] * 255), ns.int(c[2] * 255), ns.int(c[3] * 255)) end
local function plain(s) return (s or ""):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "") end

-- Quest difficulty colour, like the quest log's.
local function questColor(qlv)
  local lv = UnitLevel("player") or 1
  if GetQuestDifficultyColor then
    local c = GetQuestDifficultyColor(qlv)
    if c then return { c.r, c.g, c.b } end
  end
  local d = qlv - lv
  if d >= 5 then return { 1, 0.1, 0.1 } elseif d >= 3 then return { 1, 0.5, 0.25 } elseif d >= -2 then return { 1, 0.82, 0 }
  elseif qlv >= ns.greyBelow(lv) then return { 0.25, 0.75, 0.25 } end
  return { 0.5, 0.5, 0.5 }
end

local function fmtTime(sec)
  sec = math.max(0, sec or 0)
  if sec < 60 then return string.format("%ds", math.floor(sec)) end
  if sec < 3600 then return string.format("%d min", math.floor(sec / 60 + 0.5)) end
  return string.format("%dh %02dm", math.floor(sec / 3600), math.floor(sec % 3600 / 60))
end

local function stepTitle(s)
  if s.q then return s.q.title end
  if s.kind == "travel" then return ns.mapName(s.map) end
  if s.kind == "ride" then
    if s.mode == "fly" then return "to " .. (s.toName or ns.mapName(s.toMap)) end
    if s.mode == "hearth" then return "to " .. (s.name or ns.mapName(s.toMap)) end
    return "to " .. ns.mapName(s.toMap)
  end
  if s.kind == "grind" then return s.mob and (s.mob .. (s.lo and (" (level " .. s.lo .. "-" .. s.hi .. ")") or "")) or "Grind or run a dungeon" end
  if s.kind == "train" then return "New spells: " .. (s.name or "your trainer") end
  if s.kind == "vendor" then return s.name or "a vendor" end
  if s.kind == "bind" then return "Hearthstone at " .. (s.name or "the inn") end
  if s.kind == "dungeon" then return s.name or "the dungeon" end
  return "?"
end

-- What to do at a vendor: "repair, sell, buy food".
local function vendorJobs(s)
  local t = {}
  if s.repair then t[#t + 1] = "repair" end
  if s.sell then t[#t + 1] = "sell" end
  if s.food then t[#t + 1] = "buy food and drink" end
  return #t > 0 and table.concat(t, ", ") or "sell"
end

-- Warnings for a quest: elite mobs, mobs well above you.
local function questWarning(q)
  if not q then return nil end
  local lv = UnitLevel("player") or 1
  if q.elite then return "elite mobs" .. ((q.mobTop or 0) > 0 and (" up to level " .. q.mobTop) or "") .. ": bring help or skip" end
  if (q.mobTop or 0) >= lv + 3 then return "mobs up to level " .. q.mobTop end
  return nil
end
ns.questWarning = questWarning

local function stepDetail(s)
  local q = s.q
  if s.kind == "accept" and s.item then return "open " .. s.item .. " in your bags" end
  if s.kind == "accept" then return q.giver ~= "" and ("from " .. q.giver) or "" end
  if s.kind == "turnin" then return q.ender ~= "" and ("to " .. q.ender) or "" end
  if s.kind == "do" and q.via ~= "" then return "talk to " .. q.via .. " first" end
  if s.kind == "do" and not (q.om and q.om > 0) and q.flags:find("d") then return "objectives are inside a dungeon: see your quest log" end
  if s.kind == "do" and s.objName then
    return s.objName .. (s.also and ("  |cff7fd88a+ " .. table.concat(s.also, ", ") .. "|r") or "")
  end
  if s.kind == "do" then return (q.om and q.om > 0) and "objectives" or "objectives (the data has no spot for them: see your quest log)" end
  if s.kind == "travel" then return string.format("%d worthwhile quests start there", ns.int(s.count)) end
  if s.kind == "ride" then
    if s.mode == "fly" then return "flight master at " .. (s.fromName or "?") end
    if s.mode == "hearth" then return "use your hearthstone here" end
    return s.name or ""
  end
  if s.kind == "abandon" and s.room then return "your log is full: it's far away, the quests here pay more (/fr skip keeps it)" end
  if s.kind == "abandon" then return string.format("too low now: %d XP left in it", ns.int(s.xp)) end
  if s.kind == "grind" then
    return string.format("no worthwhile quests left until level %d%s", ns.int(s.toLevel), s.seconds and (", about " .. fmtTime(s.seconds)) or "")
  end
  if s.kind == "train" then return string.format("%d new rank%s of spells since level %d", ns.int(s.levels), s.levels == 1 and "" or "s", ns.int(s.fromLevel or 0)) end
  if s.kind == "vendor" then return vendorJobs(s) .. (s.urgent and "  |cffff6060(bags full or gear breaking)|r" or "") end
  if s.kind == "bind" then return string.format("your hearthstone is %s away from where you're questing", fmtTime(s.saves or 0)) end
  if s.kind == "dungeon" then
    return string.format("%d quest%s ready%s", ns.int(s.count or 0), s.count == 1 and "" or "s", s.noEntrance and " (entrance not in the data)" or ": meet your group at the entrance")
  end
  return ""
end

-- Kept for Core's messages and the tests: one line of text for a step.
function ns.StepText(s, long)
  local k = kindOf(s)
  local text = hex(k.color) .. k.label .. "|r " .. stepTitle(s)
  if s.q and s.kind ~= "abandon" then text = text .. " |cff9d9d9d[" .. s.q.lv .. "]|r" end
  if s.kind == "turnin" and s.xp then text = text .. " |cff9d9d9d+" .. s.xp .. " XP|r" end
  if long then local d = stepDetail(s); if d ~= "" then text = text .. " |cff9d9d9d" .. d .. "|r" end end
  return text
end

local function coords(s)
  if not s.map or s.map == 0 then return "" end
  return string.format("%s  %.0f, %.0f", ns.mapName(s.map), s.x, s.y)
end

-- ---------------------------------------------------------------- building blocks

local function fill(parent, layer, c, a)
  local t = parent:CreateTexture(nil, layer or "BACKGROUND")
  t:SetColorTexture(c[1], c[2], c[3], a or 1)
  return t
end

local function iconButton(parent, texture, size, tip, onClick)
  local b = CreateFrame("Button", nil, parent)
  b:SetSize(size, size)
  b.icon = b:CreateTexture(nil, "ARTWORK")
  b.icon:SetAllPoints()
  b.icon:SetTexture(texture)
  b.icon:SetVertexColor(0.75, 0.78, 0.82)
  b:SetScript("OnEnter", function(self)
    self.icon:SetVertexColor(1, 1, 1)
    GameTooltip:SetOwner(self, "ANCHOR_TOP"); GameTooltip:AddLine(tip, 1, 1, 1); GameTooltip:Show()
  end)
  b:SetScript("OnLeave", function(self) self.icon:SetVertexColor(0.75, 0.78, 0.82); GameTooltip:Hide() end)
  b:SetScript("OnClick", onClick)
  return b
end

local function textButton(parent, label, w, onClick)
  local b = CreateFrame("Button", nil, parent)
  b:SetSize(w, 18)
  b.bg = fill(b, "BACKGROUND", C.line, 1)
  b.bg:SetAllPoints()
  b.text = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  b.text:SetPoint("CENTER")
  b.text:SetText(label)
  b:SetScript("OnEnter", function(self) self.bg:SetColorTexture(C.accent[1] * 0.55, C.accent[2] * 0.55, C.accent[3] * 0.55, 1) end)
  b:SetScript("OnLeave", function(self) self.bg:SetColorTexture(C.line[1], C.line[2], C.line[3], 1) end)
  b:SetScript("OnClick", onClick)
  return b
end

-- ---------------------------------------------------------------- tooltip and waypoint

local function showTooltip(owner, s)
  if not s then return end
  GameTooltip:SetOwner(owner, "ANCHOR_LEFT")
  local k = kindOf(s)
  GameTooltip:AddLine(hex(k.color) .. k.label .. "|r " .. stepTitle(s), 1, 1, 1, true)
  local d = stepDetail(s)
  if d ~= "" then GameTooltip:AddLine(d, 0.8, 0.8, 0.8, true) end
  if s.q then
    local q, c = s.q, questColor(s.q.lv)
    GameTooltip:AddDoubleLine("Quest level", q.lv .. "  (from " .. q.min .. ")", 0.6, 0.6, 0.6, c[1], c[2], c[3])
    GameTooltip:AddDoubleLine("XP", (s.xp and (s.xp .. " now") or (q.xp .. " at full value")), 0.6, 0.6, 0.6, 1, 1, 1)
    if q.flags:find("g") then GameTooltip:AddLine("Group quest", 1, 0.4, 0.4) end
    local warn = questWarning(q)
    if warn then GameTooltip:AddLine("Careful: " .. warn, 1, 0.4, 0.4, true) end
    if s.also then GameTooltip:AddLine("Also done here: " .. table.concat(s.also, ", "), 0.5, 0.85, 0.55, true) end
    if ns.log and ns.log[q.id] then
      for _, o in ipairs(ns.objectives(q.id)) do
        GameTooltip:AddLine((o.finished and "|cff808080" or "|cffffffff") .. "- " .. o.text .. "|r")
      end
    end
  end
  if s.map and s.map > 0 then GameTooltip:AddDoubleLine("Where", coords(s), 0.6, 0.6, 0.6, 1, 1, 1) end
  if s.level then GameTooltip:AddDoubleLine("By then", "level " .. s.level .. " (estimate)", 0.6, 0.6, 0.6, 0.8, 0.8, 0.8) end
  if s.q then GameTooltip:AddLine("Right-click to skip this quest", 0.31, 0.76, 0.97)
  elseif s.kind == "ride" and s.mode == "hearth" then GameTooltip:AddLine("Right-click to skip: no hearthstone for an hour", 0.31, 0.76, 0.97)
  elseif s.kind == "ride" or s.kind == "travel" then GameTooltip:AddLine("Right-click to skip this trip: stay out of that zone for 30 min", 0.31, 0.76, 0.97) end
  GameTooltip:Show()
end

-- A "do" step whose objective spot the data doesn't know: no arrow or pin, rather than pointing at the quest giver.
local function spotUnknown(s)
  return s and s.kind == "do" and s.q and not (s.q.om and s.q.om > 0)
end

local function setWaypoint(s)
  local key = s and s.map and (s.kind .. (s.q and s.q.id or "") .. s.map .. s.x .. s.y)
  if key == currentKey then return end
  currentKey = key
  if not s or not s.map or s.map == 0 or spotUnknown(s) then return end
  local o = ns.opts()
  if o.mapPin and C_Map and C_Map.SetUserWaypoint and UiMapPoint and C_Map.CanSetUserWaypointOnMap and C_Map.CanSetUserWaypointOnMap(s.map) then
    pcall(function()
      C_Map.SetUserWaypoint(UiMapPoint.CreateFromCoordinates(s.map, s.x / 100, s.y / 100))
      if C_SuperTrack and C_SuperTrack.SetSuperTrackedUserWaypoint then C_SuperTrack.SetSuperTrackedUserWaypoint(true) end
    end)
  end
  if TomTom and TomTom.AddWaypoint then
    if ns.tomtom and TomTom.RemoveWaypoint then pcall(TomTom.RemoveWaypoint, TomTom, ns.tomtom) end
    local ok, uid = pcall(TomTom.AddWaypoint, TomTom, s.map, s.x / 100, s.y / 100, { title = "Forever Route: " .. plain(ns.StepText(s)), persistent = false })
    ns.tomtom = ok and uid or nil
  end
end

local function skipStep(s) ns.SkipStep(s) end

-- ---------------------------------------------------------------- the window

local function makeRow(parent)
  local r = CreateFrame("Button", nil, parent)
  r:SetHeight(ROW_H)
  r.hl = fill(r, "BACKGROUND", C.accent, 0)
  r.hl:SetAllPoints()
  r.icon = r:CreateTexture(nil, "ARTWORK")
  r.icon:SetSize(14, 14)
  r.icon:SetPoint("LEFT", 8, 0)
  r.text = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  r.text:SetPoint("LEFT", r.icon, "RIGHT", 6, 0)
  r.text:SetPoint("RIGHT", -64, 0)
  r.text:SetJustifyH("LEFT")
  r.text:SetWordWrap(false)
  r.right = r:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  r.right:SetPoint("RIGHT", -8, 0)
  r.right:SetJustifyH("RIGHT")
  r.sep = r:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  r.sep:SetPoint("LEFT", 8, -2)
  r.sepLine = fill(r, "ARTWORK", C.line, 1)
  r.sepLine:SetHeight(1)
  r.sepLine:SetPoint("LEFT", r.sep, "RIGHT", 6, 0)
  r.sepLine:SetPoint("RIGHT", -8, -2)
  r:RegisterForClicks("LeftButtonUp", "RightButtonUp")
  r:SetScript("OnEnter", function(self) if self.step then self.hl:SetAlpha(0.12); showTooltip(self, self.step) end end)
  r:SetScript("OnLeave", function(self) self.hl:SetAlpha(0); GameTooltip:Hide() end)
  r:SetScript("OnClick", function(self, button) if button == "RightButton" then skipStep(self.step) end end)
  return r
end

local function setRowStep(r, s, i)
  r.step = s
  r.sep:Hide(); r.sepLine:Hide()
  r.icon:Show(); r.text:Show(); r.right:Show()
  local k = kindOf(s)
  r.icon:SetTexture(k.icon)
  r.icon:SetVertexColor(1, 1, 1)
  local lv = ""
  if s.q and s.kind ~= "abandon" then lv = " " .. hex(questColor(s.q.lv)) .. "[" .. s.q.lv .. "]|r" end
  if s.q and s.q.elite and s.kind ~= "abandon" then lv = lv .. " |cffff5050elite|r" end
  local extra = (s.kind == "do" and s.objName) and ("  |cff9d9d9d" .. s.objName .. "|r") or ""
  r.text:SetText(hex(k.color) .. k.label .. "|r  " .. stepTitle(s) .. lv .. extra)
  if s.kind == "turnin" and s.xp then r.right:SetText("|cff7fd88a+" .. s.xp .. "|r")
  elseif s.kind == "travel" or s.kind == "ride" then r.right:SetText(fmtTime(s.time and ns.steps[i - 1] and (s.time - (ns.steps[i - 1].time or 0)) or 0))
  else r.right:SetText("") end
end

local function setRowSeparator(r, label)
  r.step = nil
  r.icon:Hide(); r.text:Hide(); r.right:Hide()
  r.sep:SetText(label); r.sep:Show(); r.sepLine:Show()
end

local PAD = 8              -- inner margin
local IW = W - 2 * PAD     -- inner width
local CARD_TEXT_W = IW - 10 - 30 - 8 - 8 -- card text beside its icon

-- Height of a font string's text (0 when empty). Width must be set for wrapping text.
local function textHeight(fs)
  local t = fs:GetText()
  if not t or t == "" then return 0 end
  return fs:GetStringHeight() or 12
end

local function wrapText(fs, width, maxLines)
  fs:SetWidth(width)
  fs:SetJustifyH("LEFT")
  fs:SetWordWrap(maxLines > 1)
  if fs.SetMaxLines then fs:SetMaxLines(maxLines) end
end

-- Keep the window's top edge where it is, so it grows downwards and the header (and its X) never moves.
local function pinTop()
  local l, t = frame:GetLeft(), frame:GetTop()
  if not l or not t then return end
  frame:ClearAllPoints()
  frame:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", l, t)
  ForeverRouteDB.pos = { "TOPLEFT", "BOTTOMLEFT", l, t }
end

local function createWindow()
  frame = CreateFrame("Frame", "ForeverRouteFrame", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
  frame:SetSize(W, 200)
  frame:SetPoint("TOPRIGHT", UIParent, "RIGHT", -60, 260)
  frame:SetFrameStrata("MEDIUM")
  if frame.SetToplevel then frame:SetToplevel(true) end
  frame:SetClampedToScreen(true)
  if frame.SetBackdrop then
    frame:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
    frame:SetBackdropBorderColor(0, 0, 0, 1)
  end
  frame:SetMovable(true); frame:EnableMouse(true); frame:RegisterForDrag("LeftButton")
  frame:SetScript("OnDragStart", function(self) if not ns.opts().locked then self:StartMoving() end end)
  frame:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    if self:GetLeft() then pinTop() else
      local p, _, rp, x, y = self:GetPoint()
      ForeverRouteDB.pos = { p, rp, x, y }
    end
  end)

  -- Header: title, zone, buttons. Above the rest, so nothing can cover its buttons.
  local head = CreateFrame("Frame", nil, frame)
  head:SetPoint("TOPLEFT", 1, -1); head:SetPoint("TOPRIGHT", -1, -1); head:SetHeight(24)
  head:SetFrameLevel((frame:GetFrameLevel() or 1) + 10)
  local hb = fill(head, "BACKGROUND", C.card, 1); hb:SetAllPoints()
  local stripe = fill(head, "ARTWORK", C.accent, 0.8)
  stripe:SetPoint("BOTTOMLEFT"); stripe:SetPoint("BOTTOMRIGHT"); stripe:SetHeight(1)
  local logo = head:CreateTexture(nil, "ARTWORK")
  logo:SetSize(16, 16); logo:SetPoint("LEFT", 6, 0)
  logo:SetTexture("Interface\\Icons\\INV_Misc_Map_01"); logo:SetTexCoord(0.08, 0.92, 0.08, 0.92)
  local title = head:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  title:SetPoint("LEFT", logo, "RIGHT", 6, 0)
  title:SetText("Forever Route")
  local close = iconButton(head, "Interface\\Buttons\\UI-StopButton", 16, "Hide (/fr)", function() ns.ToggleUI("hide") end)
  close:SetPoint("RIGHT", -5, 0)
  local cog = iconButton(head, "Interface\\Buttons\\UI-OptionsButton", 16, "Settings", function() if ns.ToggleSettings then ns.ToggleSettings() end end)
  cog:SetPoint("RIGHT", close, "LEFT", -6, 0)
  frame.collapse = iconButton(head, "Interface\\Buttons\\UI-MinusButton-Up", 16, "Show only the current step", function()
    local o = ns.opts(); o.collapsed = not o.collapsed; ns.UpdateUI()
  end)
  frame.collapse:SetPoint("RIGHT", cog, "LEFT", -6, 0)
  for _, b in ipairs({ close, cog, frame.collapse }) do
    b:SetFrameLevel((head:GetFrameLevel() or 11) + 2)
    if b.SetHitRectInsets then b:SetHitRectInsets(-3, -3, -4, -4) end
  end
  frame.zone = head:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  frame.zone:SetPoint("LEFT", title, "RIGHT", 8, 0)
  frame.zone:SetPoint("RIGHT", frame.collapse, "LEFT", -8, 0)
  frame.zone:SetJustifyH("LEFT"); frame.zone:SetWordWrap(false)

  -- XP bar: your XP now and rested.
  local bar = CreateFrame("StatusBar", nil, frame)
  bar:SetSize(IW, 12)
  bar:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
  bar:SetStatusBarColor(0.58, 0.0, 0.55)
  bar:SetMinMaxValues(0, 1)
  local bbg = fill(bar, "BACKGROUND", { 0, 0, 0 }, 0.6); bbg:SetAllPoints()
  bar.rested = bar:CreateTexture(nil, "BORDER")
  bar.rested:SetTexture("Interface\\TargetingFrame\\UI-StatusBar")
  bar.rested:SetVertexColor(0.0, 0.39, 0.88, 0.6)
  bar.rested:SetPoint("TOPLEFT"); bar.rested:SetPoint("BOTTOMLEFT")
  bar.text = bar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  bar.text:SetPoint("CENTER", 0, 0)
  frame.bar = bar

  -- One summary line (pace, route); the details are in its tooltip.
  local summary = CreateFrame("Button", nil, frame)
  summary:SetSize(IW, 14)
  frame.plan = summary:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  frame.plan:SetAllPoints(); frame.plan:SetJustifyH("LEFT"); frame.plan:SetWordWrap(false)
  summary:SetScript("OnEnter", function(self)
    if not self.tip then return end
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    for j, line in ipairs(self.tip) do
      if j == 1 then GameTooltip:AddLine(line, 1, 1, 1) else GameTooltip:AddLine(line, 0.8, 0.8, 0.8, true) end
    end
    GameTooltip:Show()
  end)
  summary:SetScript("OnLeave", function() GameTooltip:Hide() end)
  frame.summary = summary

  -- Coach lines: a talent point to spend, an upgrade in your bags, a better zone, a dungeon worth running. Click to act.
  frame.coachLines = {}
  for i = 1, 4 do
    local b = CreateFrame("Button", nil, frame)
    b:SetSize(IW, 15)
    b.text = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    b.text:SetAllPoints(); b.text:SetJustifyH("LEFT"); b.text:SetWordWrap(false)
    b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    b:SetScript("OnClick", function(self, button) if self.onClick then self.onClick(button) end end)
    b:SetScript("OnEnter", function(self)
      if not self.tip then return end
      GameTooltip:SetOwner(self, "ANCHOR_LEFT")
      for j, line in ipairs(self.tip) do GameTooltip:AddLine(line, j == 1 and 1 or 0.8, j == 1 and 1 or 0.8, j == 1 and 1 or 0.8, true) end
      GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    b:Hide()
    frame.coachLines[i] = b
  end

  -- Card for the current step.
  local card = CreateFrame("Button", nil, frame)
  card:SetSize(IW, 64)
  card.bg = fill(card, "BACKGROUND", C.card, 1); card.bg:SetAllPoints()
  card.stripe = card:CreateTexture(nil, "ARTWORK")
  card.stripe:SetPoint("TOPLEFT"); card.stripe:SetPoint("BOTTOMLEFT"); card.stripe:SetWidth(3)
  card.icon = card:CreateTexture(nil, "ARTWORK")
  card.icon:SetSize(30, 30); card.icon:SetPoint("TOPLEFT", 10, -8)
  card.kind = card:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  card.kind:SetPoint("TOPLEFT", card.icon, "TOPRIGHT", 8, 1)
  wrapText(card.kind, CARD_TEXT_W, 1)
  card.title = card:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  card.title:SetPoint("TOPLEFT", card.kind, "BOTTOMLEFT", 0, -3)
  wrapText(card.title, CARD_TEXT_W, 2)
  card.detail = card:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  card.detail:SetPoint("TOPLEFT", card.title, "BOTTOMLEFT", 0, -3)
  wrapText(card.detail, CARD_TEXT_W, 2)
  card.obj = {}
  for i = 1, 5 do
    local t = card:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    t:SetPoint("TOPLEFT", i == 1 and card.detail or card.obj[i - 1], "BOTTOMLEFT", 0, -3)
    wrapText(t, CARD_TEXT_W, 2)
    card.obj[i] = t
  end
  card:RegisterForClicks("LeftButtonUp", "RightButtonUp")
  card:SetScript("OnEnter", function(self) showTooltip(self, ns.steps and ns.steps[1]) end)
  card:SetScript("OnLeave", function() GameTooltip:Hide() end)
  card:SetScript("OnClick", function(_, button) if button == "RightButton" then skipStep(ns.steps and ns.steps[1]) end end)
  frame.card = card

  -- The banner for level ups that dropped quests.
  toast = CreateFrame("Frame", nil, frame)
  toast:SetPoint("BOTTOMLEFT", frame, "TOPLEFT", 0, 4); toast:SetPoint("BOTTOMRIGHT", frame, "TOPRIGHT", 0, 4)
  toast:SetHeight(22)
  local tb = fill(toast, "BACKGROUND", { 0.12, 0.09, 0.02 }, 0.95); tb:SetAllPoints()
  local tl = fill(toast, "ARTWORK", C.gold, 1); tl:SetPoint("TOPLEFT"); tl:SetPoint("BOTTOMLEFT"); tl:SetWidth(3)
  toast.text = toast:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  toast.text:SetPoint("LEFT", 10, 0); toast.text:SetPoint("RIGHT", -8, 0); toast.text:SetJustifyH("LEFT")
  toast:Hide()

  frame.nextLabel = frame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  frame.nextLabel:SetText("NEXT")
  frame.rows = {}
  for i = 1, MAX_ROWS + 4 do
    local r = makeRow(frame)
    r:SetWidth(W - 2)
    r:Hide()
    frame.rows[i] = r
  end

  -- Footer.
  local skip = textButton(frame, "Skip step", 74, function() skipStep(ns.steps and ns.steps[1]) end)
  local refresh = textButton(frame, "Refresh", 60, function() SlashCmdList.FOREVERROUTE("refresh") end)
  refresh:SetPoint("LEFT", skip, "RIGHT", 4, 0)
  frame.footer = { skip, refresh }

  local p = ForeverRouteDB.pos
  if p then frame:ClearAllPoints(); frame:SetPoint(p[1], UIParent, p[2], p[3], p[4]) end
end

function ns.Toast(text)
  if not toast then return end
  toast.text:SetText(text)
  toast:Show()
  toast.until_ = GetTime() + 8
  C_Timer.After(8.2, function() if toast.until_ and GetTime() >= toast.until_ then toast:Hide() end end)
end

local function updateBar()
  local bar = frame.bar
  local xp, max = UnitXP("player") or 0, UnitXPMax("player") or 1
  if max <= 0 then max = 1 end
  bar:SetValue(xp / max)
  local rested = GetXPExhaustion and GetXPExhaustion() or 0
  local w = bar:GetWidth() or IW
  if rested and rested > 0 and w > 0 then
    bar.rested:SetWidth(math.max(1, math.min(1, (xp + rested) / max) * w)); bar.rested:Show()
  else
    bar.rested:Hide()
  end
  bar.text:SetText(string.format("Level %d  -  %d%%", UnitLevel("player") or 0, math.floor(xp / max * 100)))
end

-- Lays out the card's text and sets its height to fit.
local function fitCard()
  local card = frame.card
  local h = 8 + textHeight(card.kind) + 3 + textHeight(card.title)
  if textHeight(card.detail) > 0 then h = h + 3 + textHeight(card.detail) end
  for _, t in ipairs(card.obj) do
    local th = textHeight(t)
    if th > 0 then h = h + 3 + th end
  end
  card:SetHeight(math.max(46, h + 9))
end

local function updateCard(s)
  local card = frame.card
  for _, t in ipairs(card.obj) do t:SetText("") end
  if s and ns.onTaxi and ns.onTaxi() then
    local k = RIDE.fly
    card.stripe:SetColorTexture(k.color[1], k.color[2], k.color[3], 1)
    card.icon:SetTexture(k.icon)
    card.kind:SetText(hex(k.color) .. "IN FLIGHT|r" .. (ns.flyingTo and ns.flyingTo.name and ("  to " .. ns.flyingTo.name) or ""))
    card.title:SetText("Then: " .. stepTitle(s))
    card.detail:SetText(stepDetail(s))
    fitCard()
    return
  end
  if not s then
    card.stripe:SetColorTexture(C.dim[1], C.dim[2], C.dim[3], 1)
    card.icon:SetTexture(DONE_ICON)
    card.kind:SetText("|cff9d9d9dNOTHING TO DO|r")
    card.title:SetText("No worthwhile quests the data knows")
    card.detail:SetText("Try /fr minxp 40, /fr dungeons, or grind a level")
    fitCard()
    return
  end
  local k = kindOf(s)
  card.stripe:SetColorTexture(k.color[1], k.color[2], k.color[3], 1)
  card.icon:SetTexture(k.icon)
  local lv = s.q and s.kind ~= "abandon" and ("  " .. hex(questColor(s.q.lv)) .. "level " .. s.q.lv .. "|r") or ""
  local xp = (s.kind == "turnin" and s.xp) and ("  |cff7fd88a+" .. s.xp .. " XP|r") or ""
  card.kind:SetText(hex(k.color) .. k.label:upper() .. "|r" .. lv .. xp)
  card.title:SetText(stepTitle(s))
  -- The detail without the "also here" part: that gets its own line below.
  local detail = stepDetail(s)
  if s.kind == "do" and s.objName and s.also and detail:find(s.objName, 1, true) == 1 then detail = s.objName end
  card.detail:SetText(detail)
  local lines = {}
  local warn = s.q and (s.kind == "do" or s.kind == "accept") and questWarning(s.q)
  if warn then lines[#lines + 1] = "|cffff6060" .. warn .. "|r" end
  if s.kind == "do" and s.also then lines[#lines + 1] = "|cff7fd88aAlso here: " .. table.concat(s.also, ", ") .. "|r" end
  if s.q and ns.log and ns.log[s.q.id] and (s.kind == "do" or s.kind == "turnin") then
    for _, o in ipairs(ns.objectives(s.q.id)) do
      lines[#lines + 1] = o.finished and ("|cff6a8f6a" .. o.text .. "|r") or ("|cffe6e6e6" .. o.text .. "|r")
    end
  end
  local max = #card.obj
  if #lines > max then lines[max] = string.format("|cff9d9d9d+%d more (hover)|r", #lines - max + 1) end
  for i, t in ipairs(card.obj) do t:SetText(lines[i] or "") end
  fitCard()
end

-- XP per hour and time to level from your last hour of play, and where the route takes you: one short line.
local function summaryText()
  local parts = {}
  local rate, ttl = ns.XpRate and ns.XpRate()
  if rate and rate > 0 then
    parts[#parts + 1] = string.format("|cffffffff%.1fk XP/h|r", rate / 1000)
    parts[#parts + 1] = "level in " .. fmtTime(ttl)
  end
  local sum, steps = ns.summary, ns.steps or {}
  local last = steps[#steps]
  if sum and last then
    parts[#parts + 1] = string.format("route: level %d in %s", ns.int(sum.toLevel), fmtTime(last.time or 0))
  end
  return table.concat(parts, "  |cff555555/|r  ")
end

-- The summary line's tooltip: everything that used to crowd the window.
local function summaryTip()
  local tip = { "Your levelling" }
  local rate, ttl = ns.XpRate and ns.XpRate()
  if rate and rate > 0 then tip[#tip + 1] = string.format("%.1fk XP per hour lately, next level in %s", rate / 1000, fmtTime(ttl))
  elseif rate == nil then tip[#tip + 1] = "XP per hour shows after 5 minutes of play" end
  local xp, max = UnitXP("player") or 0, UnitXPMax("player") or 1
  tip[#tip + 1] = string.format("XP %d / %d", ns.int(xp), ns.int(max))
  local rested = GetXPExhaustion and GetXPExhaustion() or 0
  if rested > 0 then tip[#tip + 1] = string.format("|cff6fb7ffRested %d: kills give double XP|r", ns.int(rested)) end
  local p = ns.paceDB and ns.paceDB()
  if p and p.n >= 3 and ns.opts().learnPace ~= false then
    tip[#tip + 1] = string.format("Your pace: %d%% of the average player (learned from %d objectives)", ns.int(100 / p.mul), ns.int(p.n))
  end
  local sum, steps = ns.summary, ns.steps or {}
  local last = steps[#steps]
  if sum and last then
    tip[#tip + 1] = string.format("Route: level %d%s in about %s, %d steps planned%s", ns.int(sum.toLevel),
      (sum.toLevel > sum.fromLevel and last.levelPct) and (" (" .. last.levelPct .. "%)") or "", fmtTime(last.time or 0), #steps,
      (sum.parked and #sum.parked > 0) and string.format(", %d quests parked for later", #sum.parked) or "")
  end
  if frame.bestText then tip[#tip + 1] = frame.bestText end
  tip[#tip + 1] = "|cff707070Data from ForeverDB.net and QuestieDB|r"
  return tip
end

-- Coach lines: a talent to spend a point on, an upgrade in your bags, a dungeon worth running (the best zone goes in the summary tooltip).
local function updateCoach()
  local lines, n = frame.coachLines, 0
  local function line(text, tip, onClick)
    if n >= #lines then return end
    n = n + 1
    local b = lines[n]
    b.text:SetText(text); b.tip = tip; b.onClick = onClick
  end
  local o = ns.opts()
  if o.coach ~= false then
    local t = ns.NextTalent and ns.NextTalent()
    if t and t.name then
      line(string.format("|cffff99ffTalent|r  %s %d/%d", t.name, ns.int(t.rank + 1), ns.int(t.target)),
        { "Talent point to spend: " .. t.name, "Click to learn it.", "Order from " .. (t.guide or "the guide") .. " (low confidence: one community guide).", t.note },
        function() ns.LearnNextTalent() end)
    elseif t and t.free and t.free > 0 then
      line(string.format("|cffff99ffTalent|r  %d point%s to spend", ns.int(t.free), t.free == 1 and "" or "s"), t.note and { t.note } or nil, nil)
    end
    local u = ns.upgrade
    if u then
      line(string.format("|cff7fd88aUpgrade|r  %s  +%d", u.link, ns.int(u.gain)),
        { "An upgrade in your bags", "Click to equip it.", "Scored with simple stat weights for your class: check it if you have a specific build." },
        function() ns.EquipUpgrade() end)
    end
  end
  local z, pos = ns.zones and ns.zones[1], ns.position()
  frame.bestText = nil
  if z then
    local here = pos.map == z.map
    frame.bestText = string.format("Best zone for level %d: %s%s", ns.int(ns.zonesLevel or 0), z.name,
      here and " (you're here)" or (z.travel and string.format(", %d min away", ns.int(z.travel / 60 + 0.5)) or ""))
  end
  local run = ns.summary and ns.summary.run
  if run then
    line(string.format("|cffff7733Dungeon|r  %s planned", run.name), { "Planning a run of " .. run.name,
      "Its quests are in the route; the Dungeon step is the run itself.", "Right-click or /fr dungeon off to stop." },
      function(button) if button == "RightButton" then SlashCmdList.FOREVERROUTE("dungeon off") end end)
  else
    local d = ns.dungeons and ns.dungeons[1]
    if d then
      local tip = { string.format("%s (mobs level %d-%d): %d quests, %s XP", d.dungeon.name, ns.int(d.dungeon.lo), ns.int(d.dungeon.hi), #d.quests, ns.int(d.xp)) }
      for _, q in ipairs(d.pickups) do
        tip[#tip + 1] = string.format("Pick up: %s  |cff9d9d9d%s, %s|r", q.title, q.giver ~= "" and q.giver or "?", ns.mapName(q.sm))
      end
      if d.inLog > 0 then tip[#tip + 1] = string.format("%d already in your log", ns.int(d.inLog)) end
      tip[#tip + 1] = "Click: add its quests and the run to the route. Level ranges and entrances are Classic's where Forever's aren't known."
      line(string.format("|cffff7733Dungeon|r  %s: %d quests, %.1fk XP", d.dungeon.name, #d.quests, d.xp / 1000),
        tip, function() SlashCmdList.FOREVERROUTE("dungeon 1") end)
    end
  end
  for i = n + 1, #lines do lines[i].tip = nil; lines[i].onClick = nil end
  return n
end

local function updateUI()
  if not frame then return end
  local o = ns.opts()
  frame:SetScale(o.scale or 1)
  if frame.SetBackdropColor then frame:SetBackdropColor(C.bg[1], C.bg[2], C.bg[3], o.alpha or 0.92) end
  if frame:GetPoint() ~= "TOPLEFT" then pinTop() end
  local steps = ns.steps or {}
  local pos = ns.position()
  frame.zone:SetText(pos.map and ns.mapName(pos.map) or "")
  updateBar()
  local collapsed = o.collapsed
  frame.collapse.icon:SetTexture(collapsed and "Interface\\Buttons\\UI-PlusButton-Up" or "Interface\\Buttons\\UI-MinusButton-Up")

  -- Stack everything from the top, each at its real height.
  local y = 25 + 7
  local function place(f, x, h, gap)
    y = y + (gap or 0)
    f:ClearAllPoints()
    f:SetPoint("TOPLEFT", frame, "TOPLEFT", x, -y)
    f:Show()
    y = y + h
  end
  place(frame.bar, PAD, 12)

  local coachN = updateCoach()
  frame.plan:SetText(summaryText())
  frame.summary.tip = summaryTip()
  if not collapsed and frame.plan:GetText() ~= "" then place(frame.summary, PAD, 14, 5) else frame.summary:Hide() end
  for i, b in ipairs(frame.coachLines) do
    if not collapsed and i <= coachN then place(b, PAD, 15, i == 1 and 4 or 0) else b:Hide() end
  end

  updateCard(steps[1])
  place(frame.card, PAD, frame.card:GetHeight(), 8)

  -- Upcoming steps, with a line where the route changes zone.
  local used = 0
  local rows = frame.rows
  local want = collapsed and 0 or math.min(o.rows or 6, MAX_ROWS)
  local prevMap = steps[1] and steps[1].map
  local shown = 0
  for i = 2, #steps do
    if shown >= want or used >= #rows - 1 then break end
    local s = steps[i]
    if used == 0 then place(frame.nextLabel, PAD, 12, 10) end
    if s.map and prevMap and s.map ~= prevMap and s.kind ~= "travel" then
      used = used + 1
      place(rows[used], 1, ROW_H, used == 1 and 2 or 0)
      setRowSeparator(rows[used], ns.mapName(s.map):upper())
    end
    used = used + 1
    place(rows[used], 1, ROW_H, used == 1 and 2 or 0)
    setRowStep(rows[used], s, i)
    shown = shown + 1
    if s.map then prevMap = s.map end
  end
  if used == 0 then frame.nextLabel:Hide() end
  for i = used + 1, #rows do rows[i]:Hide(); rows[i].step = nil end

  if collapsed then
    for _, b in ipairs(frame.footer) do b:Hide() end
    y = y + PAD
  else
    place(frame.footer[1], PAD, 18, 10)
    frame.footer[2]:Show()
    y = y + PAD
  end
  frame:SetHeight(y)
  setWaypoint(steps[1])
  if ns.UpdateItemButton then ns.UpdateItemButton() end
end
ns.UpdateUI = ns.guard("the window", updateUI)

-- ---------------------------------------------------------------- the arrow

local function createArrow()
  arrow = CreateFrame("Frame", "ForeverRouteArrow", UIParent)
  arrow:SetSize(120, 92)
  arrow:SetPoint("TOP", UIParent, "TOP", 0, -110)
  arrow:SetMovable(true); arrow:EnableMouse(true); arrow:RegisterForDrag("LeftButton")
  arrow:SetScript("OnDragStart", function(self) if not ns.opts().locked then self:StartMoving() end end)
  arrow:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    local p, _, rp, x, y = self:GetPoint()
    ForeverRouteDB.arrowPos = { p, rp, x, y }
  end)
  arrow:SetScript("OnEnter", function(self) showTooltip(self, ns.steps and ns.steps[1]) end)
  arrow:SetScript("OnLeave", function() GameTooltip:Hide() end)
  arrow.glow = arrow:CreateTexture(nil, "BACKGROUND")
  arrow.glow:SetTexture("Interface\\Cooldown\\star4")
  arrow.glow:SetBlendMode("ADD")
  arrow.glow:SetSize(70, 70); arrow.glow:SetPoint("TOP", 0, 8); arrow.glow:SetAlpha(0)
  arrow.tex = arrow:CreateTexture(nil, "ARTWORK")
  arrow.tex:SetTexture(ARROW_TEX)
  arrow.tex:SetSize(52, 52)
  arrow.tex:SetPoint("TOP")
  arrow.title = arrow:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  arrow.title:SetPoint("TOP", arrow.tex, "BOTTOM", 0, 0)
  arrow.title:SetWidth(220); arrow.title:SetWordWrap(false)
  arrow.dist = arrow:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  arrow.dist:SetPoint("TOP", arrow.title, "BOTTOM", 0, -2)
  local acc, t = 0, 0
  arrow:SetScript("OnUpdate", ns.guard("the arrow", function(self, elapsed)
    acc, t = acc + elapsed, t + elapsed
    if acc < 0.04 then return end
    acc = 0
    local s = ns.steps and ns.steps[1]
    if ns.onTaxi and ns.onTaxi() and ns.opts().arrow then
      self.tex:Hide(); self.glow:SetAlpha(0)
      self.title:SetText("|cff66d9ffIn flight|r" .. (ns.flyingTo and ns.flyingTo.name and (" to " .. ns.flyingTo.name) or ""))
      self.dist:SetText(s and ("|cff9d9d9dthen: " .. plain(ns.StepText(s)) .. "|r") or "")
      return
    end
    if spotUnknown(s) and ns.opts().arrow then
      self.tex:Hide(); self.glow:SetAlpha(0)
      self.title:SetText("|cffffd100Do|r " .. stepTitle(s))
      self.dist:SetText("|cff9d9d9dspot unknown: see your quest log|r")
      return
    end
    if not s or not s.map or s.map == 0 or not ns.opts().arrow then
      self.tex:Hide(); self.glow:SetAlpha(0); self.title:SetText(""); self.dist:SetText(""); return
    end
    local k = kindOf(s)
    self.title:SetText(hex(k.color) .. k.label .. "|r " .. stepTitle(s))
    local pos = ns.position()
    local c1, px, py
    if pos.map then c1, px, py = ns.world(pos.map, pos.x, pos.y) end
    local c2, tx, ty = ns.world(s.map, s.x, s.y)
    if not c1 or not c2 or c1 ~= c2 then
      self.tex:Hide(); self.glow:SetAlpha(0)
      self.dist:SetText("|cff9d9d9d" .. ns.mapName(s.map) .. "|r")
      return
    end
    -- World X points north and world Y west; GetPlayerFacing is radians anticlockwise from north.
    local north, west = tx - px, ty - py
    local d = math.sqrt(north * north + west * west)
    -- Standing next to a stop on the way counts as having talked to them.
    if d < 8 and s.kind == "do" and s.q and s.q.via ~= "" then ns.viaReached(s.q.id) end
    if d < 12 then
      self.tex:SetTexture(DONE_ICON); self.tex:SetRotation(0); self.tex:SetVertexColor(1, 1, 1); self.tex:Show()
      self.glow:SetAlpha(0.35 + 0.25 * math.sin(t * 4))
      self.dist:SetText("|cff7fd88ahere|r")
      return
    end
    self.tex:SetTexture(ARROW_TEX)
    self.glow:SetAlpha(0)
    local facing = GetPlayerFacing and GetPlayerFacing()
    if facing then
      local angle = math.atan2(west, north) - facing
      self.tex:SetRotation(angle)
      -- Green when you're heading straight for it, gold to red as you turn away.
      local off = math.abs((angle + math.pi) % (2 * math.pi) - math.pi) / math.pi
      if off < 0.1 then self.tex:SetVertexColor(0.3, 1, 0.35)
      else self.tex:SetVertexColor(1, 0.82 - 0.6 * off, 0.1) end
      self.tex:Show()
    else
      self.tex:Hide()
    end
    local speed = (GetUnitSpeed and GetUnitSpeed("player")) or 0
    if speed < 1 then speed = 7 end
    self.dist:SetText(string.format("%d yd  |cff9d9d9d~%s|r", ns.int(d), fmtTime(d / speed)))
  end))
  local p = ForeverRouteDB.arrowPos
  if p then arrow:ClearAllPoints(); arrow:SetPoint(p[1], UIParent, p[2], p[3], p[4]) end
end

-- ---------------------------------------------------------------- minimap button

local function createMinimapButton()
  if not Minimap then return end
  local b = CreateFrame("Button", "ForeverRouteMinimapButton", Minimap)
  b:SetSize(31, 31)
  b:SetFrameStrata("MEDIUM")
  b:SetFrameLevel(8)
  b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
  b:RegisterForDrag("LeftButton")
  local icon = b:CreateTexture(nil, "BACKGROUND")
  icon:SetSize(20, 20); icon:SetPoint("CENTER", 0, 1)
  icon:SetTexture("Interface\\Icons\\INV_Misc_Map_01")
  icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
  local border = b:CreateTexture(nil, "OVERLAY")
  border:SetSize(53, 53); border:SetPoint("TOPLEFT")
  border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
  b:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")
  local function place()
    local a = math.rad(ns.opts().minimapAngle or 215)
    local r = (Minimap:GetWidth() or 140) / 2 + 5
    b:ClearAllPoints()
    b:SetPoint("CENTER", Minimap, "CENTER", math.cos(a) * r, math.sin(a) * r)
  end
  b:SetScript("OnDragStart", function(self)
    self:SetScript("OnUpdate", ns.guard("the minimap button", function()
      local mx, my = Minimap:GetCenter()
      local cx, cy = GetCursorPosition()
      local s = Minimap:GetEffectiveScale()
      if mx and cx and s and s > 0 then
        ns.opts().minimapAngle = math.deg(math.atan2(cy / s - my, cx / s - mx))
        place()
      end
    end))
  end)
  b:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil) end)
  b:SetScript("OnClick", function(_, button)
    if button == "RightButton" then if ns.ToggleSettings then ns.ToggleSettings() end else ns.ToggleUI() end
  end)
  b:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:AddLine("Forever Route", 0.31, 0.76, 0.97)
    local s = ns.steps and ns.steps[1]
    if s then GameTooltip:AddLine(plain(ns.StepText(s)), 1, 1, 1, true) end
    if ns.zones and #ns.zones > 0 then
      GameTooltip:AddLine("Best zones for your level (XP per hour questing there):", 0.6, 0.6, 0.6)
      for i, z in ipairs(ns.zones) do
        GameTooltip:AddDoubleLine(string.format("%d. %s  (%d quests, %.1f levels)", i, z.name, ns.int(z.n), z.levels),
          string.format("%dk/h", ns.int(z.rate / 1000 + 0.5)), 1, 1, 1, 0.31, 0.76, 0.97)
      end
    end
    local parked = ns.summary and ns.summary.parked or {}
    if #parked > 0 then
      GameTooltip:AddLine("Parked until the route passes by:", 0.6, 0.6, 0.6)
      for i, q in ipairs(parked) do
        if i > 8 then GameTooltip:AddLine("...", 0.6, 0.6, 0.6) break end
        local m = q.em and q.em > 0 and q.em or q.sm
        GameTooltip:AddDoubleLine(q.title, ns.mapName(m), 1, 1, 1, 0.6, 0.6, 0.6)
      end
    end
    GameTooltip:AddLine("Left-click: show or hide   Right-click: settings   Drag: move", 0.6, 0.6, 0.6, true)
    GameTooltip:Show()
  end)
  b:SetScript("OnLeave", function() GameTooltip:Hide() end)
  place()
  minimapButton = b
  ns.UpdateMinimapButton()
end

function ns.UpdateMinimapButton()
  if minimapButton then minimapButton:SetShown(ns.opts().minimap ~= false) end
end

-- ---------------------------------------------------------------- show, hide, reset

function ns.CreateUI()
  if frame then return end
  createWindow()
  createArrow()
  createMinimapButton()
  if ns.CreateItemButton then ns.CreateItemButton(frame.card) end
  if ForeverRouteDB.hidden then frame:Hide(); arrow:Hide() end
  -- Keep the XP bar and zone name current between plans.
  local tick = CreateFrame("Frame")
  tick:RegisterEvent("PLAYER_XP_UPDATE")
  tick:RegisterEvent("UPDATE_EXHAUSTION")
  tick:SetScript("OnEvent", ns.guard("the XP bar", function() if frame:IsShown() then updateBar(); frame.plan:SetText(summaryText()) end end))
  ns.RequestReplan("login")
end

function ns.ToggleUI(cmd)
  if not frame then return end
  local show = cmd == "show" or (cmd ~= "hide" and not frame:IsShown())
  frame:SetShown(show)
  arrow:SetShown(show)
  ForeverRouteDB.hidden = not show
  if show then ns.Replan("show") end
  if ns.UpdateItemButton then ns.UpdateItemButton() end
end

function ns.ResetUI()
  if not frame then return end
  frame:ClearAllPoints(); frame:SetPoint("RIGHT", UIParent, "RIGHT", -60, 120)
  arrow:ClearAllPoints(); arrow:SetPoint("TOP", UIParent, "TOP", 0, -110)
  frame:Show(); arrow:Show()
  ns.UpdateMinimapButton()
  ns.UpdateUI()
end
