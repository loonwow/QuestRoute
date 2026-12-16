-- Stats Plus: expanded stats panel beside the Character window. /sp toggles it.
local db
local panel, toggle
local refresh
local rows, heads, stripes = {}, {}, {}
local ROW_H, HEAD_H, PANEL_W = 15, 20, 250

local function call(fn, ...)
  if type(fn) ~= "function" then return nil end
  local ok, a, b, c, d = pcall(fn, ...)
  if ok then return a, b, c, d end
  return nil
end
-- a number the game hides (a "secret" value in combat) counts as no number
local function num(v) if type(v) == "number" and not (issecretvalue and issecretvalue(v)) then return v end end
local function G(name) return _G[name] end

local function pct(v) return string.format("%.2f%%", v) end
local function int(v) return string.format("%d", math.floor(v + 0.5)) end
local function dec(v) return string.format("%.1f", v) end

local function sum(...)
  local t, any = 0, false
  for i = 1, select("#", ...) do
    local v = select(i, ...)
    if num(v) then t = t + v; any = true end
  end
  return any and t or nil
end

local function isMana() return call(UnitPowerType, "player") == 0 end

local function school(fn, s) return num(call(fn, s)) end

local function durability()
  local cur, max = 0, 0
  for slot = 1, 18 do
    local c, m = call(GetInventoryItemDurability, slot)
    if num(c) and num(m) and m > 0 then cur = cur + c; max = max + m end
  end
  if max > 0 then return cur / max * 100 end
end

local function armorReduction()
  local _, eff = call(UnitArmor, "player")
  eff = num(eff)
  if not eff then return nil end
  local lvl = num(call(UnitLevel, "player")) or 1
  local r = eff / (eff + 400 + 85 * lvl)
  if lvl > 60 then r = eff / (eff + 467.5 * lvl - 22167.5) end
  return math.min(75, r * 100)
end

local function stat(i)
  local _, eff = call(UnitStat, "player", i)
  return num(eff)
end

local function rating(name)
  local cr = G(name)
  if cr then return num(call(GetCombatRatingBonus, cr)) end
end

-- section list: { "Header", { label, getter, formatter, [hideIfZero], [condition] }, ... }
local SECTIONS = {
  { "General",
    { "Item Level (equipped)", function() local _, e = call(GetAverageItemLevel); return num(e) end, dec },
    { "Movement Speed", function() local _, r = call(GetUnitSpeed, "player"); r = num(r); return r and r / 7 * 100 end, pct },
    { "Avg Durability", durability, pct },
    { "Max Health", function() return num(call(UnitHealthMax, "player")) end, int },
  },
  { "Attributes",
    { "Strength", function() return stat(1) end, int },
    { "Agility", function() return stat(2) end, int },
    { "Stamina", function() return stat(3) end, int },
    { "Intellect", function() return stat(4) end, int },
    { "Spirit", function() return stat(5) end, int },
  },
  { "Mana",
    { "MP5 (not casting)", function() local b = num(call(GetManaRegen)); return b and b * 5 end, dec, false, isMana },
    { "MP5 (while casting)", function() local _, c = call(GetManaRegen); c = num(c); return c and c * 5 end, dec, false, isMana },
    { "Spirit mana regen /5s", function() local v = num(call(GetUnitManaRegenRateFromSpirit, "player")); return v and v * 5 end, dec, false, isMana },
    { "Max Mana", function() return num(call(UnitPowerMax, "player", 0)) end, int, false, isMana },
    { "Health regen /5s (out of combat)", function() local v = num(call(GetUnitHealthRegenRateFromSpirit, "player")); return v and v * 5 end, dec },
  },
  { "Melee",
    { "Attack Power", function() return sum(call(UnitAttackPower, "player")) end, int },
    { "Crit Chance", function() return num(call(GetCritChance)) end, pct },
    -- the character sheet's number: talents and effects plus hit rating from gear
    { "Hit Chance", function() return sum(num(call(GetHitModifier)), rating("CR_HIT_MELEE")) end, pct, true },
    { "Expertise", function() return num(call(GetExpertise)) end, dec, true },
    { "Haste", function() return num(call(GetMeleeHaste)) or num(call(GetHaste)) end, pct, true },
    { "Main-hand Speed", function() return num(call(UnitAttackSpeed, "player")) end, function(v) return string.format("%.2fs", v) end },
    { "Armor Penetration", function() return rating("CR_ARMOR_PENETRATION") end, pct, true },
  },
  { "Ranged",
    { "Ranged Attack Power", function() return sum(call(UnitRangedAttackPower, "player")) end, int, true },
    { "Ranged Crit", function() return num(call(GetRangedCritChance)) end, pct, true },
  },
  { "Spell",
    { "Healing Power", function() return num(call(GetSpellBonusHealing)) end, int, true },
    { "Holy Damage", function() return school(GetSpellBonusDamage, 2) end, int, true },
    { "Fire Damage", function() return school(GetSpellBonusDamage, 3) end, int, true },
    { "Nature Damage", function() return school(GetSpellBonusDamage, 4) end, int, true },
    { "Frost Damage", function() return school(GetSpellBonusDamage, 5) end, int, true },
    { "Shadow Damage", function() return school(GetSpellBonusDamage, 6) end, int, true },
    { "Arcane Damage", function() return school(GetSpellBonusDamage, 7) end, int, true },
    { "Holy Crit", function() return school(GetSpellCritChance, 2) end, pct, true },
    { "Fire Crit", function() return school(GetSpellCritChance, 3) end, pct, true },
    { "Nature Crit", function() return school(GetSpellCritChance, 4) end, pct, true },
    { "Frost Crit", function() return school(GetSpellCritChance, 5) end, pct, true },
    { "Shadow Crit", function() return school(GetSpellCritChance, 6) end, pct, true },
    { "Arcane Crit", function() return school(GetSpellCritChance, 7) end, pct, true },
    { "Spell Hit Chance", function() return sum(num(call(GetSpellHitModifier)), rating("CR_HIT_SPELL")) end, pct, true },
    { "Spell Haste", function() return num(call(GetHaste)) end, pct, true },
    { "Spell Penetration", function() return num(call(GetSpellPenetration)) end, int, true },
  },
  { "Defense",
    { "Armor", function() local _, e = call(UnitArmor, "player"); return num(e) end, int },
    { "Damage Reduction (armor)", armorReduction, pct },
    { "Defense Skill", function() return sum(call(UnitDefense, "player")) end, int, true },
    { "Dodge", function() return num(call(GetDodgeChance)) end, pct },
    { "Parry", function() return num(call(GetParryChance)) end, pct, true },
    { "Block", function() return num(call(GetBlockChance)) end, pct, true },
    { "Resilience", function() return rating("CR_RESILIENCE_CRIT_TAKEN") end, pct, true },
  },
  { "Resistances",
    { "Holy", function() local _, t = call(UnitResistance, "player", 1); return num(t) end, int, true },
    { "Fire", function() local _, t = call(UnitResistance, "player", 2); return num(t) end, int, true },
    { "Nature", function() local _, t = call(UnitResistance, "player", 3); return num(t) end, int, true },
    { "Frost", function() local _, t = call(UnitResistance, "player", 4); return num(t) end, int, true },
    { "Shadow", function() local _, t = call(UnitResistance, "player", 5); return num(t) end, int, true },
    { "Arcane", function() local _, t = call(UnitResistance, "player", 6); return num(t) end, int, true },
  },
  { "Secondary",
    { "Mastery", function() return num(call(GetMasteryEffect)) end, pct, true },
    { "Versatility", function() return rating("CR_VERSATILITY_DAMAGE_DONE") end, pct, true },
    { "Leech", function() return num(call(GetLifesteal)) end, pct, true },
    { "Avoidance", function() return num(call(GetAvoidance)) end, pct, true },
    { "Speed", function() return num(call(GetSpeed)) end, pct, true },
  },
}


-- header colours per category, so the panel reads at a glance
local COLORS = {
  General = { 1, 0.82, 0 }, Attributes = { 0.9, 0.9, 0.9 }, Mana = { 0.4, 0.7, 1 }, Melee = { 1, 0.55, 0.3 },
  Ranged = { 0.67, 0.83, 0.45 }, Spell = { 0.7, 0.55, 1 }, Defense = { 0.5, 0.8, 0.5 }, Resistances = { 0.9, 0.5, 0.7 },
  Secondary = { 0.6, 0.9, 0.9 },
}
-- categories folded the first time (the long ones); after that it remembers what you chose
local DEFAULT_FOLDED = { Ranged = true, Spell = true, Resistances = true, Secondary = true }

local function folded(name)
  local c = db.collapsed
  if c[name] == nil then return DEFAULT_FOLDED[name] or false end
  return c[name]
end

-- a value with a warning colour where one helps (low durability)
local function colour(label, v)
  if label == "Avg Durability" then
    if v < 25 then return "|cffff4040" elseif v < 50 then return "|cffffa033" end
  end
  return "|cffffffff"
end

local function getHead(i)
  if not heads[i] then
    local b = CreateFrame("Button", nil, panel)
    b:SetHeight(HEAD_H)
    b.bg = b:CreateTexture(nil, "BACKGROUND")
    b.bg:SetAllPoints()
    b.icon = b:CreateTexture(nil, "ARTWORK")
    b.icon:SetSize(14, 14)
    b.icon:SetPoint("LEFT", 4, 0)
    b.text = b:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    b.text:SetPoint("LEFT", b.icon, "RIGHT", 4, 0)
    b.count = b:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    b.count:SetPoint("RIGHT", -8, 0)
    b:SetHighlightTexture("Interface\\Buttons\\UI-Listbox-Highlight2")
    b:SetScript("OnClick", function(self)
      db.collapsed[self.name] = not folded(self.name)
      refresh()
    end)
    heads[i] = b
  end
  return heads[i]
end

local function getRow(i)
  if not rows[i] then
    local l = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    l:SetJustifyH("LEFT"); l:SetWidth(PANEL_W - 86)
    local r = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r:SetJustifyH("RIGHT"); r:SetWidth(70)
    local s = panel:CreateTexture(nil, "BACKGROUND")
    s:SetColorTexture(1, 1, 1, 0.04)
    rows[i] = { l = l, r = r, s = s }
  end
  return rows[i]
end

refresh = function()
  if not panel or not panel:IsShown() then return end
  local y, nr, nh = -30, 0, 0
  for _, sec in ipairs(SECTIONS) do
    local buf = {}
    for k = 2, #sec do
      local def = sec[k]
      local cond = def[5]
      if not cond or cond() then
        local ok, v = pcall(def[2])
        if ok and num(v) and not (def[4] and v == 0) then
          local okf, s = pcall(def[3], v)
          if okf then buf[#buf + 1] = { def[1], s, v } end
        end
      end
    end
    if #buf > 0 then
      nh = nh + 1
      local h = getHead(nh)
      local c = COLORS[sec[1]] or { 1, 0.82, 0 }
      local fold = folded(sec[1])
      h.name = sec[1]
      h:ClearAllPoints()
      h:SetPoint("TOPLEFT", panel, "TOPLEFT", 6, y)
      h:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -6, y)
      h.bg:SetColorTexture(c[1], c[2], c[3], 0.16)
      h.text:SetText(sec[1]); h.text:SetTextColor(c[1], c[2], c[3])
      h.icon:SetTexture(fold and "Interface\\Buttons\\UI-PlusButton-Up" or "Interface\\Buttons\\UI-MinusButton-Up")
      h.count:SetText(fold and (#buf .. " stats") or "")
      h:Show()
      y = y - HEAD_H - 1
      if not fold then
        for i, b in ipairs(buf) do
          nr = nr + 1
          local row = getRow(nr)
          row.l:ClearAllPoints(); row.r:ClearAllPoints(); row.s:ClearAllPoints()
          row.l:SetPoint("TOPLEFT", panel, "TOPLEFT", 14, y - 2)
          row.r:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -12, y - 2)
          row.s:SetPoint("TOPLEFT", panel, "TOPLEFT", 6, y)
          row.s:SetPoint("BOTTOMRIGHT", panel, "TOPRIGHT", -6, y - ROW_H)
          row.s:SetShown(i % 2 == 0)
          row.l:SetText(b[1])
          row.r:SetText(colour(b[1], b[3]) .. b[2] .. "|r")
          row.l:Show(); row.r:Show()
          y = y - ROW_H
        end
      end
      y = y - 3
    end
  end
  for i = nr + 1, #rows do rows[i].l:Hide(); rows[i].r:Hide(); rows[i].s:Hide() end
  for i = nh + 1, #heads do heads[i]:Hide() end
  panel:SetHeight(-y + 8)
end

-- every stat that has a value, as { [category] = { [label] = number } }: for other addons (StatsPlusAPI.Get) and
-- saved with the character at logout / reload, so a snapshot of your stats can be read afterwards
local function collect()
  local out = {}
  for _, sec in ipairs(SECTIONS) do
    local t
    for k = 2, #sec do
      local def = sec[k]
      local cond = def[5]
      if not cond or cond() then
        local ok, v = pcall(def[2])
        if ok and num(v) and not (def[4] and v == 0) then
          t = t or {}
          t[def[1]] = math.floor(v * 100 + 0.5) / 100
        end
      end
    end
    if t then out[sec[1]] = t end
  end
  return out
end
StatsPlusAPI = {
  All = collect,
  Get = function(category, label) local c = collect()[category]; return c and c[label] end,
}

local function setShown(v)
  db.shown = v
  if panel then
    if v then panel:Show(); refresh() else panel:Hide() end
  end
end

local function setAll(fold)
  for _, sec in ipairs(SECTIONS) do db.collapsed[sec[1]] = fold end
  refresh()
end

local function smallButton(text, w)
  local b = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
  b:SetSize(w, 18)
  b:SetText(text)
  return b
end

local function build()
  if panel or not CharacterFrame then return end
  panel = CreateFrame("Frame", "StatsPlusPanel", CharacterFrame, "BackdropTemplate")
  panel:SetWidth(PANEL_W)
  panel:SetFrameStrata(CharacterFrame:GetFrameStrata())
  panel:SetBackdrop({ bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
    edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", edgeSize = 14,
    insets = { left = 4, right = 4, top = 4, bottom = 4 } })
  panel:SetBackdropColor(0.04, 0.04, 0.07, 0.92)
  panel:SetBackdropBorderColor(0.6, 0.55, 0.35, 1)

  -- position: beside the Character window, or where you dragged it (hold shift and drag the title)
  local function place()
    panel:ClearAllPoints()
    local p = db.pos
    if p then panel:SetPoint(p[1], UIParent, p[2], p[3], p[4])
    else panel:SetPoint("TOPLEFT", CharacterFrame, "TOPRIGHT", 58, -12) end
  end
  place()
  panel:SetMovable(true)
  panel:SetClampedToScreen(true)

  local title = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
  title:SetPoint("TOPLEFT", 12, -9)
  title:SetText("Stats Plus")
  local drag = CreateFrame("Frame", nil, panel)
  drag:SetPoint("TOPLEFT", 0, 0); drag:SetPoint("TOPRIGHT", -80, 0); drag:SetHeight(26)
  drag:EnableMouse(true)
  drag:SetScript("OnMouseDown", function(_, btn)
    if btn == "LeftButton" and IsShiftKeyDown() then panel.dragging = true; panel:StartMoving() end
    if btn == "RightButton" then db.pos = nil; place() end
  end)
  drag:SetScript("OnMouseUp", function()
    if not panel.dragging then return end
    panel.dragging = nil
    panel:StopMovingOrSizing()
    local l, t = panel:GetLeft(), panel:GetTop()
    if l and t then db.pos = { "TOPLEFT", "BOTTOMLEFT", l, t } end
    place()
  end)
  drag:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
    GameTooltip:SetText("Stats Plus", 1, 0.82, 0)
    GameTooltip:AddLine("Shift + drag: move the panel", 1, 1, 1)
    GameTooltip:AddLine("Right-click: put it back beside the Character window", 1, 1, 1)
    GameTooltip:AddLine("Click a category to fold or unfold it", 0.7, 0.7, 0.7)
    GameTooltip:Show()
  end)
  drag:SetScript("OnLeave", function() GameTooltip:Hide() end)

  local bAll = smallButton("-", 22); bAll:SetPoint("TOPRIGHT", -8, -7)
  bAll:SetScript("OnClick", function() setAll(true) end)
  local bOpen = smallButton("+", 22); bOpen:SetPoint("RIGHT", bAll, "LEFT", -2, 0)
  bOpen:SetScript("OnClick", function() setAll(false) end)
  for _, b in ipairs({ bAll, bOpen }) do
    b:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
      GameTooltip:SetText(self == bAll and "Fold all categories" or "Unfold all categories")
      GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
  end

  toggle = CreateFrame("Button", nil, CharacterFrame, "UIPanelButtonTemplate")
  toggle:SetSize(90, 20)
  toggle:SetText("Stats Plus")
  toggle:SetPoint("TOPRIGHT", CharacterFrame, "BOTTOMRIGHT", 0, -2)
  toggle:SetScript("OnClick", function() setShown(not panel:IsShown()) end)

  local acc = 0
  panel:SetScript("OnUpdate", function(_, dt)
    acc = acc + dt
    if acc > 0.5 then acc = 0; refresh() end
  end)
  panel:SetScript("OnShow", refresh)
  if db.shown == false then panel:Hide() end
  refresh()
end

local ev = CreateFrame("Frame")
ev:RegisterEvent("ADDON_LOADED")
ev:RegisterEvent("PLAYER_LOGIN")
ev:RegisterEvent("PLAYER_LOGOUT")
ev:SetScript("OnEvent", function(_, event, name)
  if event == "ADDON_LOADED" then
    if name == "StatsPlus" then
      StatsPlusDB = StatsPlusDB or {}
      db = StatsPlusDB
      if db.shown == nil then db.shown = true end
      db.collapsed = db.collapsed or {}
    end
  end
  if event == "PLAYER_LOGOUT" and db then
    local ok, v = pcall(collect)
    if ok then db.snapshot = { t = time(), level = UnitLevel("player"), stats = v } end
    return
  end
  if db then build() end
end)

SLASH_STATSPLUS1 = "/sp"
SLASH_STATSPLUS2 = "/statsplus"
SlashCmdList["STATSPLUS"] = function(msg)
  if not panel then build() end
  if not panel then print("Stats Plus: Character window not available yet.") return end
  msg = (msg or ""):lower()
  if msg == "fold" then setAll(true) return end
  if msg == "unfold" then setAll(false) return end
  setShown(not panel:IsShown())
end
