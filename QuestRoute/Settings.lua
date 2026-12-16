-- Settings page (Options > AddOns > QuestRoute) and the minimap button.
local ADDON, R = ...
local format, floor = string.format, math.floor

local page, category
local rescanToken

local CHECKS = {
    { "shown",   "Show the panel" },
    { "arrow",   "Show the arrow" },
    { "list",    "Show the steps after the next one" },
    { "pin",     "Put a map pin on the next step" },
    { "locked",  "Lock the panel and arrow in place" },
    { "auto",    "Auto accept and hand in route quests (hold Shift to do it yourself)" },
    { "logging", "Keep combat logging on (for combat log tools)" },
    { "eliteAll","Show every elite quest, not just ones you can solo" },
    { "shop",    "Open a shopping list for the gear plan at the auction house" },
    { "heavyOnly", "Melee specs (Ret, Prot...): only suggest plate or your heaviest armor" },
    { "marketPrice", "Price gear at TSM's market value (one odd listing can't skew it; TradeSkillMaster only)" },
    { "minimapShow", "Show the minimap button" },
}

local SLIDERS = {
    { "scale",       "Panel size",      0.6, 1.6, 0.05, function(v) return format("%d%%", floor(v * 100 + 0.5)) end },
    { "textScale",   "Text size",       0.8, 1.6, 0.05, function(v) return format("%d%%", floor(v * 100 + 0.5)) end },
    { "arrowScale",  "Arrow size",      0.6, 2.0, 0.05, function(v) return format("%d%%", floor(v * 100 + 0.5)) end },
    { "alpha",       "Panel background",0.3, 1.0, 0.05, function(v) return format("%d%%", floor(v * 100 + 0.5)) end },
    { "gearReserve", "Gold kept back when choosing gear", 0, 200, 5, function(v) return format("%dg", v) end },
    { "gearMinPct",  "Smallest upgrade worth showing", 0, 5, 0.25, function(v) return v == 0 and "show all" or format("%.2g%%", v) end },
    { "spellDmgW",   "Spell damage worth for Ret (per point, attack power = 1)", 0, 1.5, 0.05, function(v) return format("%.2f", v) end },
    { "armorMult",   "How much armor counts for melee specs", 1, 6, 0.5, function(v) return v == 1 and "like RestedXP" or format("%.1fx", v) end },
}

-- a few settings are stored differently from how the page shows them
local function get(key)
    local d = R.db()
    if key == "eliteAll" then return d.elites == "all" end
    if key == "minimapShow" then return not (d.minimap and d.minimap.hide) end
    if key == "gearReserve" then return d.gearReserve or 10 end
    if key == "gearMinPct" then return d.gearMinPct or 1 end
    if key == "shop" then return d.shop ~= false end
    if key == "heavyOnly" then return d.heavyOnly ~= false end
    if key == "marketPrice" then return d.gearPrice == "market" end
    if key == "armorMult" then return d.armorMult or 3 end
    if key == "spellDmgW" then return d.spellDmgW or (R.SpellDmgWeight and R.SpellDmgWeight()) or 0.8 end
    return d[key]
end
local function set(key, v)
    local d = R.db()
    if key == "marketPrice" then
        d.gearPrice = v and "market" or nil
        if R.GearStart then R.GearStart() end                 -- prices change: look again
        if R.GearChanged then R.GearChanged() end
        return
    end
    if key == "eliteAll" then d.elites = v and "all" or "auto"
    elseif key == "minimapShow" then
        d.minimap = d.minimap or {}
        d.minimap.hide = not v
        local icon = LibStub and LibStub("LibDBIcon-1.0", true)
        if icon then if v then icon:Show("QuestRoute") else icon:Hide("QuestRoute") end end
        return
    elseif key == "logging" then
        d.logging = v
        if v and not IsInInstance() and LoggingCombat then LoggingCombat(true) end
    elseif key == "pin" then
        d.pin = v
        if not v and C_Map and C_Map.ClearUserWaypoint then C_Map.ClearUserWaypoint() end
        R.ClearPin()
    else d[key] = v end
    if key == "scale" or key == "textScale" or key == "arrowScale" or key == "alpha" then R.ApplyLook() return end
    if key == "gearReserve" or key == "gearMinPct" then if R.GearChanged then R.GearChanged() end return end
    if key == "heavyOnly" or key == "armorMult" or key == "spellDmgW" then
        -- changes what counts as an upgrade: look through the auction house list again
        -- (once you stop dragging the slider)
        rescanToken = (rescanToken or 0) + 1
        local token = rescanToken
        C_Timer.After(1, function()
            if token ~= rescanToken then return end
            if R.GearStart then R.GearStart() end
            if R.GearChanged then R.GearChanged() end
        end)
        return
    end
    if R.MarkDirty then R.MarkDirty() end
    pcall(R.Refresh, true)
end

local function makeSlider(parent, spec, anchor)
    local key, label, lo, hi, stepv, show = unpack(spec)
    local s = CreateFrame("Slider", nil, parent, BackdropTemplateMixin and "BackdropTemplate" or nil)
    s:SetOrientation("HORIZONTAL")
    s:SetSize(220, 16)
    s:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 0, -28)
    s:SetMinMaxValues(lo, hi)
    s:SetValueStep(stepv)
    if s.SetObeyStepOnDrag then s:SetObeyStepOnDrag(true) end
    if s.SetBackdrop then
        s:SetBackdrop({ bgFile = "Interface\\Buttons\\UI-SliderBar-Background", edgeFile = "Interface\\Buttons\\UI-SliderBar-Border",
                        tile = true, tileSize = 8, edgeSize = 8, insets = { left = 3, right = 3, top = 6, bottom = 6 } })
    end
    s:SetThumbTexture("Interface\\Buttons\\UI-SliderBar-Button-Horizontal")
    s.label = s:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    s.label:SetPoint("BOTTOMLEFT", s, "TOPLEFT", 0, 3)
    s.label:SetText(label)
    s.value = s:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    s.value:SetPoint("LEFT", s, "RIGHT", 10, 0)
    s.key, s.show = key, show
    s:SetScript("OnValueChanged", function(self, v)
        v = floor(v / stepv + 0.5) * stepv
        self.value:SetText(show(v))
        if self.loading then return end
        set(key, v)
    end)
    return s
end

local widgets = {}
local function load()
    for _, w in ipairs(widgets) do
        w.loading = true
        if w.kind == "check" then w:SetChecked(get(w.key) and true or false)
        else w:SetValue(get(w.key) or 1) w.value:SetText(w.show(get(w.key) or 1)) end
        w.loading = nil
    end
end

local function build()
    page = CreateFrame("Frame")
    page.name = "QuestRoute"
    page:Hide()
    local t = page:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    t:SetPoint("TOPLEFT", 16, -16)
    t:SetText("QuestRoute")
    local sub = page:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    sub:SetPoint("TOPLEFT", t, "BOTTOMLEFT", 0, -6)
    sub:SetText("Plans your questing route from Questie. Type /qroute help for chat commands.")
    local last = sub
    for i, c in ipairs(CHECKS) do
        local b = CreateFrame("CheckButton", nil, page, "UICheckButtonTemplate")
        b:SetSize(24, 24)
        b:SetPoint("TOPLEFT", last, "BOTTOMLEFT", i == 1 and -2 or 0, i == 1 and -12 or -2)
        local fs = b:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        fs:SetPoint("LEFT", b, "RIGHT", 4, 0)
        fs:SetText(c[2])
        b.kind, b.key = "check", c[1]
        b:SetScript("OnClick", function(self) set(self.key, self:GetChecked() and true or false) end)
        widgets[#widgets + 1] = b
        last = b
    end
    local h = page:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    h:SetPoint("TOPLEFT", last, "BOTTOMLEFT", 2, -14)
    h:SetText("Look")
    last = h
    for _, spec in ipairs(SLIDERS) do
        local s = makeSlider(page, spec, last)
        s.kind = "slider"
        widgets[#widgets + 1] = s
        last = s
    end
    local reset = CreateFrame("Button", nil, page, "UIPanelButtonTemplate")
    reset:SetSize(190, 22)
    reset:SetPoint("TOPLEFT", last, "BOTTOMLEFT", 0, -22)
    reset:SetText("Reset position and size")
    reset:SetScript("OnClick", function()
        local d = R.db()
        d.pos, d.arrowPos, d.size = nil, nil, nil
        R.Panel:ClearAllPoints()
        R.Panel:SetPoint("RIGHT", UIParent, "RIGHT", -60, 120)
        R.ArrowPlace()
        pcall(R.RenderTab)
    end)
    -- bug reports: QuestRoute's errors go (hidden) to the character named here; empty = off
    local bh = page:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    bh:SetPoint("TOPLEFT", reset, "BOTTOMLEFT", 0, -18)
    bh:SetText("Bug reports")
    local bt = page:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    bt:SetPoint("TOPLEFT", bh, "BOTTOMLEFT", 0, -4)
    bt:SetWidth(560) bt:SetJustifyH("LEFT")
    bt:SetText("Send QuestRoute's errors to this character (leave empty to send nothing). Only the version, file, line and " ..
               "error text are sent, once per error, as a hidden addon message: nothing shows in chat.")
    local eb = CreateFrame("EditBox", nil, page, "InputBoxTemplate")
    eb:SetSize(180, 20)
    eb:SetPoint("TOPLEFT", bt, "BOTTOMLEFT", 6, -6)
    eb:SetAutoFocus(false)
    eb:SetMaxLetters(48)
    local function saveName(self)
        local v = (self:GetText() or ""):match("^%s*(.-)%s*$") or ""
        R.db().reportTo = v ~= "" and v or nil
        if v ~= "" and R.ReportHook then R.ReportHook() end
        self:ClearFocus()
    end
    eb:SetScript("OnEnterPressed", saveName)
    eb:SetScript("OnEditFocusLost", saveName)
    eb:SetScript("OnEscapePressed", function(self) self:SetText(R.db().reportTo or "") self:ClearFocus() end)
    page:SetScript("OnShow", function() load() eb:SetText(R.db().reportTo or "") end)
    page.OnRefresh = load
end

function R.SetupSettings()
    if page then return end
    build()
    if Settings and Settings.RegisterCanvasLayoutCategory then
        category = Settings.RegisterCanvasLayoutCategory(page, "QuestRoute")
        Settings.RegisterAddOnCategory(category)
    elseif InterfaceOptions_AddCategory then
        InterfaceOptions_AddCategory(page)
    end
end

function R.OpenSettings()
    R.SetupSettings()
    if Settings and Settings.OpenToCategory and category then
        Settings.OpenToCategory(category.GetID and category:GetID() or category.ID or "QuestRoute")
    elseif InterfaceOptionsFrame_OpenToCategory then
        InterfaceOptionsFrame_OpenToCategory(page)
        InterfaceOptionsFrame_OpenToCategory(page)   -- the old panel needs two calls the first time
    end
end

-- --------------------------------------------------------------- minimap ---
-- Uses the LibDataBroker and LibDBIcon copies Questie and RestedXP already load,
-- so MinimapButtonButton and similar collectors pick it up like any other button.
function R.SetupMinimap()
    local ldb = LibStub and LibStub("LibDataBroker-1.1", true)
    local icon = LibStub and LibStub("LibDBIcon-1.0", true)
    if not (ldb and icon and ldb.NewDataObject and icon.Register) or (icon.objects and icon.objects.QuestRoute) then return end
    local obj = ldb:NewDataObject("QuestRoute", {
        type = "launcher",
        text = "QuestRoute",
        icon = "Interface\\AddOns\\QuestRoute\\icon.png",
        OnClick = function(_, button)
            if button == "RightButton" then R.OpenSettings() return end
            local d = R.db()
            d.shown = not d.shown
            pcall(R.Refresh, true)
        end,
        OnTooltipShow = function(tt)
            tt:AddLine("QuestRoute")
            local s = R.current and R.current.step
            if s then tt:AddLine(format("Next: %s", s.name or "?"), 1, 1, 1) end
            tt:AddLine("Left-click: show or hide the panel", 0.7, 0.7, 0.7)
            tt:AddLine("Right-click: settings", 0.7, 0.7, 0.7)
        end,
    })
    local d = R.db()
    d.minimap = d.minimap or { hide = false }
    icon:Register("QuestRoute", obj, d.minimap)
end
