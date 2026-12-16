-- The quest item button: the item your current quest needs you to use (a shovel, a gun, a totem), one click away.
-- A standard secure item button: you click it (or its key binding) yourself, like using the item from your bags.
-- It is only changed out of combat (the game doesn't allow it during combat); it keeps working in combat.
-- It sits in its own small panel: drag the panel to move it (unless locked). /qroute item shows or hides it,
-- /qroute item reset puts it back.
local ADDON, R = ...
local format = string.format

-- the panel (plain frame, so it can be dragged); the secure button sits inside it
local P = CreateFrame("Frame", "QuestRouteItemPanel", UIParent)
P:SetSize(210, 62)
P:SetFrameStrata("MEDIUM")
P:SetClampedToScreen(true)
P:SetMovable(true)
P:EnableMouse(true)
P:RegisterForDrag("LeftButton")
local bg = P:CreateTexture(nil, "BACKGROUND")
bg:SetAllPoints()
bg:SetColorTexture(0.05, 0.05, 0.08, 0.85)
local function edge(a, b, w, h)
    local t = P:CreateTexture(nil, "BORDER")
    t:SetColorTexture(1, 0.82, 0, 0.55)
    t:SetPoint(a) t:SetPoint(b)
    if w then t:SetWidth(w) end
    if h then t:SetHeight(h) end
end
edge("TOPLEFT", "TOPRIGHT", nil, 1) edge("BOTTOMLEFT", "BOTTOMRIGHT", nil, 1)
edge("TOPLEFT", "BOTTOMLEFT", 1, nil) edge("TOPRIGHT", "BOTTOMRIGHT", 1, nil)
local title = P:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
title:SetPoint("TOPLEFT", 6, -4)
title:SetText("Quest item")
local function dragStart()
    if not (QuestRouteDB and QuestRouteDB.locked) and not InCombatLockdown() then P:StartMoving() end
end
local function dragStop()
    P:StopMovingOrSizing()
    local p, _, rp, x, y = P:GetPoint(1)
    if p then QuestRouteDB.itemPos = { p, rp, x, y } end
end
P:SetScript("OnDragStart", dragStart)
P:SetScript("OnDragStop", dragStop)
P:Hide()

local B = CreateFrame("Button", "QuestRouteItemButton", P, "SecureActionButtonTemplate")
B:SetSize(36, 36)
B:SetPoint("BOTTOMLEFT", P, "BOTTOMLEFT", 6, 5)
-- both: the game fires secure buttons on key down or key up depending on the "Cast on key press" option
B:RegisterForClicks("AnyUp", "AnyDown")
B:SetFrameLevel(((P.GetFrameLevel and P:GetFrameLevel()) or 1) + 5)
B:EnableMouse(true)
B:RegisterForDrag("LeftButton")
B:SetScript("OnDragStart", dragStart)
B:SetScript("OnDragStop", dragStop)
R.QuestItemButton = B
R.QuestItemPanel = P

local icon = B:CreateTexture(nil, "ARTWORK")
icon:SetAllPoints()
local border = B:CreateTexture(nil, "OVERLAY")
border:SetTexture("Interface\\Buttons\\UI-ActionButton-Border")
border:SetBlendMode("ADD")
border:SetVertexColor(1, 0.82, 0)
border:SetPoint("CENTER")
border:SetSize(64, 64)
local count = B:CreateFontString(nil, "OVERLAY", "NumberFontNormal")
count:SetPoint("BOTTOMRIGHT", -2, 2)
local label = P:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
label:SetPoint("TOPLEFT", B, "TOPRIGHT", 6, -1)
label:SetPoint("RIGHT", P, "RIGHT", -6, 0)
label:SetJustifyH("LEFT") label:SetJustifyV("TOP")
label:SetHeight(34)
local cd = CreateFrame("Cooldown", nil, B, "CooldownFrameTemplate")
cd:SetAllPoints()
B:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
B:SetPushedTexture("Interface\\Buttons\\UI-Quickslot-Depress")

local shown = { id = nil }
B:SetScript("OnEnter", function(self)
    if not shown.id then return end
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:SetItemByID(shown.id)
    GameTooltip:AddLine(format("For: %s", shown.quest or "?"), 0.4, 1, 0.4)
    if shown.target then GameTooltip:AddLine(format("Use it on: %s", shown.target), 1, 0.82, 0) end
    GameTooltip:AddLine("Click to use.  Drag to move the panel.", 0.6, 0.6, 0.6)
    GameTooltip:Show()
end)
B:SetScript("OnLeave", function() GameTooltip:Hide() end)

local function place()
    local d = QuestRouteDB or {}
    P:ClearAllPoints()
    if d.itemPos then P:SetPoint(d.itemPos[1], UIParent, d.itemPos[2], d.itemPos[3], d.itemPos[4])
    else P:SetPoint("CENTER", UIParent, "CENTER", 260, -120) end
end

local pending = false
local function apply()
    if InCombatLockdown() then pending = true return end
    pending = false
    local on = not (QuestRouteDB and QuestRouteDB.itemButton == false)
    local id, st, target
    if on and R.CurrentUseItem then
        local ok, a, b, c = pcall(R.CurrentUseItem)
        if ok then id, st, target = a, b, c end
    end
    if not id then
        B:SetAttribute("type", nil) B:SetAttribute("item", nil)
        shown.id = nil
        P:Hide()
        return
    end
    if shown.id ~= id then
        B:SetAttribute("type", "item")
        B:SetAttribute("item", "item:" .. id)
        shown.id = id
        place()
    end
    shown.quest = st and st.name
    local tex = (C_Item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(id)) or (GetItemIcon and GetItemIcon(id))
    icon:SetTexture(tex or 134400)
    local n = (C_Item and C_Item.GetItemCount and C_Item.GetItemCount(id)) or 0
    count:SetText(n > 1 and n or "")
    local name = (C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(id)) or ""
    label:SetText(name .. (target and ("\n|cffffd100Use on:|r " .. target) or ""))
    shown.target = target
    P:Show()
end
R.QuestItemUpdate = apply
R.QuestItemPlace = place

local function cooldown()
    if not shown.id then return end
    local start, dur, enable
    if C_Container and C_Container.GetItemCooldown then start, dur, enable = C_Container.GetItemCooldown(shown.id)
    elseif GetItemCooldown then start, dur, enable = GetItemCooldown(shown.id) end
    if start and dur and dur > 0 then cd:SetCooldown(start, dur) else cd:Clear() end
end

local ev = CreateFrame("Frame")
for _, e in ipairs({ "PLAYER_LOGIN", "PLAYER_REGEN_ENABLED", "BAG_UPDATE_DELAYED", "QUEST_LOG_UPDATE", "BAG_UPDATE_COOLDOWN" }) do
    ev:RegisterEvent(e)
end
ev:SetScript("OnEvent", function(_, e)
    if e == "BAG_UPDATE_COOLDOWN" then cooldown() return end
    if e == "PLAYER_REGEN_ENABLED" and not pending then return end
    C_Timer.After(0.2, apply)
end)
-- the route changes the current step every few seconds: follow it (out of combat)
local acc = 0
ev:SetScript("OnUpdate", function(_, dt)
    acc = acc + dt
    if acc < 2 then return end
    acc = 0
    if not InCombatLockdown() then apply() cooldown() end
end)

-- key binding (Key Bindings > AddOns > QuestRoute)
BINDING_HEADER_QUESTROUTE = "QuestRoute"
_G["BINDING_NAME_CLICK QuestRouteItemButton:LeftButton"] = "Use the quest item"
