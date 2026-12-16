-- QuestRoute panel: one window with four tabs.
--   Route  the next step, the route after it, zone advice and tips
--   Gear   auction house upgrades you can afford (Gear.lua)
--   Bags   what you can safely clear (Bags.lua)
--   Stats  this session's XP rate, what a stat point is worth, your DPS and solo ratings
-- Settings: Options > AddOns > QuestRoute (Settings.lua), the minimap button, or /qroute help.
local ADDON, R = ...
local format, floor, min, max, sqrt = string.format, math.floor, math.min, math.max, math.sqrt

local function db()
    QuestRouteDB = QuestRouteDB or {}
    local d = QuestRouteDB
    -- combat logging starts on only for ManaLog users (its data file is filled in); otherwise it would just fill
    -- the disk with combat log files nobody reads
    local defaults = { shown = true, list = true, pin = true, arrow = true, logging = type(QuestRoute_ManaLog) == "table",
                       elites = "auto", auto = true,
                       tab = "route", scale = 1, arrowScale = 1, textScale = 1, alpha = 0.9 }
    for k, v in pairs(defaults) do if d[k] == nil then d[k] = v end end
    return d
end
R.db = db

-- ------------------------------------------------------------------ look ---
local QI = "Interface\\AddOns\\Questie\\Icons\\"
local ICON = { pickup = QI .. "available", turnin = QI .. "complete",
               monster = QI .. "slay", item = QI .. "loot", object = QI .. "object", event = QI .. "interact",
               travel = "Interface\\Icons\\INV_Misc_Map_01" }
local VERB = { pickup = "Pick up", objective = "Do", turnin = "Hand in", travel = "Travel" }
local GOLD, GREY, DIM, WHITE = "|cffffd100", "|cffa0a0a0", "|cff707070", "|cffffffff"
local SOLO_TAG = { solo = "|cff33ff33Elite: soloable|r", risky = "|cffffaa33Elite: risky|r",
                   group = "|cffff5555Group|r", dungeon = "|cffff5555Dungeon|r" }
R.SOLO_TAG = SOLO_TAG
local function iconFor(s) if s.kind == "objective" then return ICON[s.otype or "monster"] or ICON.monster end return ICON[s.kind] end
local function short(s, n) s = tostring(s or "") if #s > n then return s:sub(1, n - 3) .. "..." end return s end
local function yards(d)
    if not d or d == math.huge then return "" end
    return d >= 1000 and format("%.1fk yd", d / 1000) or format("%d yd", floor(d + 0.5))
end
local function kxp(v) return v >= 1000 and format("%.1fk", v / 1000) or tostring(floor(v + 0.5)) end
local function rk(v) return v >= 20000 and format("%dk", floor(v / 5000 + 0.5) * 5) or kxp(v) end   -- zone totals: nearest 5k, so they don't flicker
local function money(c)
    if not c or c <= 0 then return "" end
    if TSM_API and TSM_API.FormatMoneyString then
        local ok, s = pcall(TSM_API.FormatMoneyString, floor(c))
        if ok then return s end
    end
    local g, s, cc = floor(c / 10000), floor(c / 100) % 100, floor(c % 100)
    return g > 0 and format("%dg %ds", g, s) or (s > 0 and format("%ds %dc", s, cc) or format("%dc", cc))
end
R.Money, R.Short, R.Yards, R.KXP = money, short, yards, kxp

local PAD = 10
local sizing               -- true while you drag the resize grip
local allRows = {}
local tabButtons, tabBar, heroIcon         -- every list row, so text size can resize them
local bagCount, bagAt = nil, 0     -- items the Bags tab would clear (the tab badge)
local BORDER = { 0.75, 0.6, 0.25 }

-- ------------------------------------------------------------------ frame ---
local panel = CreateFrame("Frame", "QuestRouteFrame", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
panel:SetSize(280, 120)
panel:SetFrameStrata("MEDIUM")
panel:SetClampedToScreen(true)
panel:SetMovable(true)
panel:EnableMouse(true)
panel:RegisterForDrag("LeftButton")
-- hold the panel by its top-left corner, so a taller page grows downward instead of up over the minimap
local function pinTop()
    local l, t = panel:GetLeft(), panel:GetTop()
    if not (l and t) then return end
    panel:ClearAllPoints()
    panel:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", l, t)
    db().pos = { "TOPLEFT", "BOTTOMLEFT", l, t }
end
panel:SetScript("OnDragStart", function(self) if not db().locked then self:StartMoving() end end)
panel:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    pinTop()
end)
panel:Hide()
R.Panel = panel
R.PanelPinTop = pinTop
panel:HookScript("OnShow", function()
    local pos = db().pos
    if not (pos and pos[1] == "TOPLEFT" and pos[2] == "BOTTOMLEFT") and C_Timer and C_Timer.After then C_Timer.After(0, pinTop) end
end)
local bg
if panel.SetBackdrop then
    panel:SetBackdrop({ bgFile = "Interface\\Tooltips\\UI-Tooltip-Background", edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
                        tile = true, tileSize = 16, edgeSize = 14, insets = { left = 3, right = 3, top = 3, bottom = 3 } })
else
    bg = panel:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
end

--- apply size and transparency (Settings.lua sliders call this too)
function R.ApplyLook()
    local d = db()
    panel:SetScale(d.scale or 1)
    if panel.SetBackdrop then
        panel:SetBackdropColor(0.04, 0.05, 0.08, d.alpha or 0.9)
        panel:SetBackdropBorderColor(BORDER[1], BORDER[2], BORDER[3], min(1, (d.alpha or 0.9) + 0.1))
    elseif bg then
        bg:SetColorTexture(0.04, 0.05, 0.08, d.alpha or 0.9)
    end
    if R.ArrowFrame then R.ArrowFrame:SetScale(d.arrowScale or 1) end
    -- text size: every text in the panel keeps its own base size, times the setting
    local ts = d.textScale or 1
    local function walk(f)
        for _, r in ipairs({ f:GetRegions() }) do
            if r.GetObjectType and r:GetObjectType() == "FontString" and r.GetFont then
                if not r.qrBase then
                    local path, size, flags = r:GetFont()
                    if path and size then r.qrBase = { path, size, flags } end
                end
                if r.qrBase then r:SetFont(r.qrBase[1], floor(r.qrBase[2] * ts + 0.5), r.qrBase[3]) end
            end
        end
        for _, c in ipairs({ f:GetChildren() }) do walk(c) end
    end
    walk(panel)
    local rh = max(16, floor(14 * ts + 3))
    for _, rows in ipairs(allRows) do
        for _, r in ipairs(rows) do r:SetHeight(rh) r.icon:SetSize(rh - 2, rh - 2) end
    end
    for _, b in ipairs(tabButtons or {}) do b:SetHeight(rh + 2) b:SetWidth(b.text:GetStringWidth() + 18) end
    if tabBar then tabBar:SetHeight(rh + 2) end
    if heroIcon then heroIcon:SetSize(floor(24 * ts), floor(24 * ts)) end
    if R.RenderTab and panel:IsShown() then pcall(R.RenderTab) end
end

-- header: title, level, XP bar
local title = panel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
title:SetPoint("TOPLEFT", PAD, -8)
title:SetText("Quest Route")
local levelText = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
levelText:SetPoint("TOPRIGHT", -PAD - 16, -9)
local closeBtn = CreateFrame("Button", nil, panel, "UIPanelCloseButton")
closeBtn:SetSize(20, 20)
closeBtn:SetPoint("TOPRIGHT", 0, 0)
closeBtn:SetScript("OnClick", function() db().shown = false panel:Hide() end)

-- resize grip, bottom right: drag to size the panel, double-click to go back to automatic sizing
panel:SetResizable(true)
if panel.SetResizeBounds then panel:SetResizeBounds(220, 60, 900, 900)
elseif panel.SetMinResize then panel:SetMinResize(220, 60) panel:SetMaxResize(900, 900) end
local grip = CreateFrame("Button", nil, panel)
grip:SetSize(16, 16)
grip:SetPoint("BOTTOMRIGHT", -3, 3)
grip:SetFrameLevel((panel:GetFrameLevel() or 1) + 10)
grip:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
grip:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
grip:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")
grip:RegisterForDrag("LeftButton")
grip:SetScript("OnDragStart", function()
    if db().locked then return end
    sizing = true
    panel:StartSizing("BOTTOMRIGHT")
end)
grip:SetScript("OnDragStop", function()
    panel:StopMovingOrSizing()
    sizing = false
    local d = db()
    d.size = { floor(panel:GetWidth() + 0.5), floor(panel:GetHeight() + 0.5) }
    pinTop()
    if R.RenderTab then pcall(R.RenderTab) end
end)
grip:SetScript("OnDoubleClick", function() db().size = nil if R.RenderTab then pcall(R.RenderTab) end end)
grip:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:AddLine("Drag to resize")
    GameTooltip:AddLine("Double-click: automatic size", 0.7, 0.7, 0.7)
    GameTooltip:Show()
end)
grip:SetScript("OnLeave", function() GameTooltip:Hide() end)

local xpBar = CreateFrame("StatusBar", nil, panel)
xpBar:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -4)
xpBar:SetPoint("RIGHT", panel, "RIGHT", -PAD, 0)
xpBar:SetHeight(3)
xpBar:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
xpBar:SetStatusBarColor(0.58, 0.3, 0.85)
local xpBg = xpBar:CreateTexture(nil, "BACKGROUND")
xpBg:SetAllPoints()
xpBg:SetColorTexture(1, 1, 1, 0.08)
local restBar = xpBar:CreateTexture(nil, "BORDER")
restBar:SetColorTexture(0.25, 0.45, 0.9, 0.55)
restBar:SetPoint("TOPLEFT") restBar:SetPoint("BOTTOMLEFT")

-- tabs
local TABS = { { "route", "Route" }, { "gear", "Gear" }, { "bags", "Vendor/AH" }, { "dungeons", "Dungeons", true }, { "stats", "Stats", true } }
tabButtons = {}
local pages = {}
tabBar = CreateFrame("Frame", nil, panel)
tabBar:SetPoint("TOPLEFT", xpBar, "BOTTOMLEFT", 0, -6)
tabBar:SetPoint("RIGHT", panel, "RIGHT", -PAD, 0)
tabBar:SetHeight(18)
local tabLine = panel:CreateTexture(nil, "ARTWORK")
tabLine:SetColorTexture(BORDER[1], BORDER[2], BORDER[3], 0.35)
tabLine:SetHeight(1)
tabLine:SetPoint("TOPLEFT", tabBar, "BOTTOMLEFT", 0, 0)
tabLine:SetPoint("TOPRIGHT", tabBar, "BOTTOMRIGHT", 0, 0)

local showTab
for i, t in ipairs(TABS) do
    local b = CreateFrame("Button", nil, tabBar)
    b:SetHeight(18)
    b.key = t[1]
    b.text = b:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    b.text:SetPoint("CENTER")
    b.text:SetText(t[2])
    b:SetWidth(b.text:GetStringWidth() + 18)
    if i == 1 then b:SetPoint("LEFT", 0, 0) else b:SetPoint("LEFT", tabButtons[#tabButtons], "RIGHT", 2, 0) end
    b.under = b:CreateTexture(nil, "OVERLAY")
    b.under:SetColorTexture(1, 0.82, 0, 0.9)
    b.under:SetHeight(2)
    b.under:SetPoint("BOTTOMLEFT", 4, 0) b.under:SetPoint("BOTTOMRIGHT", -4, 0)
    b.badge = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    b.badge:SetPoint("TOPRIGHT", 2, 4)
    local hl = b:CreateTexture(nil, "HIGHLIGHT")
    hl:SetColorTexture(1, 1, 1, 0.06)
    hl:SetAllPoints()
    b:SetScript("OnClick", function(self) showTab(self.key) end)
    if t[3] then b:Hide() else tabButtons[#tabButtons + 1] = b end   -- (journal pages: no tab here)
    local page = CreateFrame("Frame", nil, panel)
    page:SetPoint("TOPLEFT", tabLine, "BOTTOMLEFT", 0, -6)
    page:SetPoint("RIGHT", panel, "RIGHT", -PAD, 0)
    page:SetHeight(10)
    page:Hide()
    pages[t[1]] = page
end

-- the journal (Zones, Dungeons, Stats, Log cleanup) opens from a link at the end of the tab row
do
    local jb = CreateFrame("Button", nil, tabBar)
    jb:SetHeight(18)
    jb.text = jb:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    jb.text:SetPoint("CENTER")
    jb.text:SetText("|cff66ccffMore >|r")
    jb:SetWidth(jb.text:GetStringWidth() + 14)
    jb:SetPoint("LEFT", tabButtons[#tabButtons], "RIGHT", 6, 0)
    local hl = jb:CreateTexture(nil, "HIGHLIGHT") hl:SetColorTexture(1, 1, 1, 0.06) hl:SetAllPoints()
    jb:SetScript("OnClick", function() if R.ShowJournal then R.ShowJournal() end end)
    jb:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
        GameTooltip:SetText("Journal")
        GameTooltip:AddLine("Zones, Dungeons, Stats, Quest log cleanup and Tips, in their own window", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    jb:SetScript("OnLeave", function() GameTooltip:Hide() end)
end

-- every page sizes the panel: width (pages ask for what they need) and height (top of panel to the page's last line)
local fitRegion, fitQueued
local function fitHeight()
    fitQueued = nil
    if sizing then return end
    local top, bottom = panel:GetTop(), fitRegion and fitRegion:GetBottom()
    local size = db().size
    if top and bottom then panel:SetHeight(max(60, top - bottom + 10)) end
end
-- width: what the text needs (260-420), or the width you dragged it to.
-- height: always just tall enough for the text, growing down from the top edge.
local hostedFit                        -- set while a journal page draws: it sizes the journal, not this panel
local function fitPanel(width, lastRegion, minW, maxW)
    if hostedFit then return hostedFit(lastRegion) end
    if sizing then return end
    local size = db().size
    panel:SetWidth(size and size[1] or max(minW or 260, min((maxW or 420) * (db().textScale or 1), width)))
    fitRegion = lastRegion
    fitHeight()
    -- text sizes settle on the next frame: measure again then
    if not fitQueued and C_Timer and C_Timer.After then fitQueued = true C_Timer.After(0, fitHeight) end
end

-- a reusable list row: icon, left text, middle text, right text, tooltip
local function makeRows(parent, n, anchor, gap)
    local rows = {}
    allRows[#allRows + 1] = rows
    for i = 1, n do
        local r = CreateFrame("Button", nil, parent)
        r:SetHeight(16)
        r:SetPoint("LEFT", parent, "LEFT", 0, 0)
        r:SetPoint("RIGHT", parent, "RIGHT", 0, 0)
        if i == 1 then r:SetPoint("TOP", anchor, "BOTTOM", 0, -(gap or 4)) else r:SetPoint("TOP", rows[i - 1], "BOTTOM", 0, -2) end
        r.icon = r:CreateTexture(nil, "ARTWORK") r.icon:SetSize(14, 14) r.icon:SetPoint("LEFT")
        r.left = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        r.left:SetPoint("LEFT", r.icon, "RIGHT", 5, 0) r.left:SetJustifyH("LEFT") r.left:SetWordWrap(false)
        r.right = r:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        r.right:SetPoint("RIGHT") r.right:SetJustifyH("RIGHT")
        r.mid = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        r.mid:SetPoint("RIGHT", r.right, "LEFT", -8, 0) r.mid:SetJustifyH("RIGHT")
        r.left:SetPoint("RIGHT", r.mid, "LEFT", -6, 0)
        local hl = r:CreateTexture(nil, "HIGHLIGHT")
        hl:SetColorTexture(1, 1, 1, 0.05)
        hl:SetAllPoints()
        r:SetScript("OnEnter", function(self)
            if not (self.link or self.bag or self.tip) then return end
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            -- plain item info only: bag-slot tooltips are left to Blizzard's own bag buttons, so
            -- nothing QuestRoute does can get in the way of using an item from your bags
            if self.link then GameTooltip:SetHyperlink(self.link)
            else GameTooltip:AddLine(self.tip, 1, 1, 1, true) end
            if self.lines then for _, l in ipairs(self.lines) do GameTooltip:AddLine(l[1], l[2], l[3], l[4], l[5]) end end
            if self.extra then GameTooltip:AddLine(self.extra, 0.7, 0.7, 0.7, true) end
            if self.link then GameTooltip:AddLine("Alt-click: compare with another item", 0.4, 0.8, 1) end
            GameTooltip:Show()
        end)
        r:SetScript("OnLeave", function() GameTooltip:Hide() end)
        r:RegisterForClicks("LeftButtonUp", "RightButtonUp")
        r:SetScript("OnClick", function(self, button)
            if self.link and IsModifiedClick and IsModifiedClick("CHATLINK") then ChatEdit_InsertLink(self.link) return end
            if self.link and IsAltKeyDown and IsAltKeyDown() and R.AddToCompare then R.AddToCompare(self.link) return end
            if self.onClick then self.onClick(self, button) end
        end)
        r:Hide()
        rows[i] = r
    end
    return rows
end
-- a row is one line (name, middle, right) while that fits; in a narrow panel it becomes two (name on top, the
-- middle and right text under it) so nothing is cut off
local function layoutRow(r, two)
    if (r.two or false) == two then return end
    r.two = two
    r.icon:ClearAllPoints() r.left:ClearAllPoints() r.mid:ClearAllPoints() r.right:ClearAllPoints()
    if two then
        r:SetHeight(30)
        r.icon:SetPoint("TOPLEFT", r, "TOPLEFT", 0, -1)
        r.left:SetPoint("TOPLEFT", r.icon, "TOPRIGHT", 5, 1)
        r.left:SetPoint("TOPRIGHT", r, "TOPRIGHT", 0, 1)
        r.right:SetPoint("BOTTOMRIGHT", r, "BOTTOMRIGHT", 0, 1)
        r.mid:SetPoint("BOTTOMLEFT", r, "BOTTOMLEFT", 19, 1)
        r.mid:SetPoint("BOTTOMRIGHT", r.right, "BOTTOMLEFT", -8, 0)
        r.mid:SetJustifyH("LEFT") r.mid:SetWordWrap(false)
    else
        r:SetHeight(16)
        r.icon:SetPoint("LEFT")
        r.left:SetPoint("LEFT", r.icon, "RIGHT", 5, 0)
        r.right:SetPoint("RIGHT")
        r.mid:SetPoint("RIGHT", r.right, "LEFT", -8, 0)
        r.left:SetPoint("RIGHT", r.mid, "LEFT", -6, 0)
        r.mid:SetJustifyH("RIGHT")
    end
end
local function setRow(r, icon, left, mid, right, link, extra)
    r.mid:SetWidth(0) r.right:SetWidth(0)
    layoutRow(r, false)
    if r.headerRow then r.left:SetPoint("LEFT", r.icon, "RIGHT", 5, 0) r.headerRow = nil end
    r.icon:SetTexture(icon) r.left:SetText(left or "") r.mid:SetText(mid or "") r.right:SetText(right or "")
    if (mid and mid ~= "") or (right and right ~= "") then
        local rowW = (panel:GetWidth() or 300) - 2 * (PAD or 12)
        local need = r.mid:GetStringWidth() + r.right:GetStringWidth() + 14 + 90 + (icon and 19 or 0)
        if need > rowW then layoutRow(r, true) end
    end
    r.link, r.extra, r.bag, r.slot, r.tip, r.lines, r.onClick = link, extra, nil, nil, nil, nil, nil
    r:Show()
end
local function hideRows(rows, from) for i = from or 1, #rows do rows[i]:Hide() end end
local function lastShown(rows, fallback) local l = fallback for _, r in ipairs(rows) do if r:IsShown() then l = r end end return l end

-- ------------------------------------------------------------- Route tab ---
local RP = pages.route
heroIcon = RP:CreateTexture(nil, "ARTWORK")
heroIcon:SetSize(24, 24)
heroIcon:SetPoint("TOPLEFT", -2, 0)
local heroName = RP:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
heroName:SetPoint("TOPLEFT", heroIcon, "TOPRIGHT", 6, 1)
heroName:SetJustifyH("LEFT") heroName:SetWordWrap(true)
if heroName.SetMaxLines then heroName:SetMaxLines(2) end
local heroDist = RP:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
heroDist:SetPoint("TOPRIGHT", RP, "TOPRIGHT", 0, 0)
heroName:SetPoint("RIGHT", heroDist, "LEFT", -6, 0)
local heroSub = RP:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
heroSub:SetPoint("TOPLEFT", heroName, "BOTTOMLEFT", 0, -2)
heroSub:SetPoint("RIGHT", RP, "RIGHT", 0, 0)
heroSub:SetJustifyH("LEFT") heroSub:SetWordWrap(false)
local divider = RP:CreateTexture(nil, "ARTWORK")
divider:SetColorTexture(BORDER[1], BORDER[2], BORDER[3], 0.3)
divider:SetHeight(1)
divider:SetPoint("LEFT") divider:SetPoint("RIGHT")
-- what to do, in plain words: the objectives with progress, and the quest's own goal
local heroHow = RP:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
heroHow:SetPoint("TOPLEFT", heroSub, "BOTTOMLEFT", 0, -3)
heroHow:SetPoint("RIGHT", RP, "RIGHT", 0, 0)
heroHow:SetJustifyH("LEFT") heroHow:SetWordWrap(true)
heroHow:SetSpacing(2)
divider:SetPoint("TOP", heroHow, "BOTTOM", 0, -6)
-- "Quests coming up": a sub-header over a short scrolling list (click the header to fold it away)
local LIST_ROWS, ROW_H, LIST_SHOW = 9, 18, 5
local listHeader = CreateFrame("Button", nil, RP)
listHeader:SetHeight(16)
listHeader:SetPoint("TOPLEFT", divider, "BOTTOMLEFT", 0, -5) listHeader:SetPoint("RIGHT", RP, "RIGHT", 0, 0)
listHeader.text = listHeader:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
listHeader.text:SetPoint("LEFT") listHeader.text:SetJustifyH("LEFT")
local listScroll = CreateFrame("ScrollFrame", nil, RP)
listScroll:SetPoint("TOPLEFT", listHeader, "BOTTOMLEFT", 0, -3) listScroll:SetPoint("RIGHT", RP, "RIGHT", 0, 0)
listScroll:SetHeight(ROW_H * LIST_SHOW)
local listChild = CreateFrame("Frame", nil, listScroll)
listChild:SetHeight(ROW_H * LIST_ROWS) listChild:SetWidth(240)
listScroll:SetScrollChild(listChild)
listScroll:SetScript("OnSizeChanged", function(self, w) if w and w > 0 then listChild:SetWidth(w) end end)
listHeader:RegisterForClicks("LeftButtonUp")
listHeader:SetScript("OnClick", function() db().listFold = not db().listFold if R.RenderTab then R.RenderTab() end end)
listScroll:EnableMouseWheel(true)
listScroll:SetScript("OnMouseWheel", function(self, delta)
    local maxS = max(0, listChild:GetHeight() - self:GetHeight())
    self:SetVerticalScroll(max(0, min(maxS, (self:GetVerticalScroll() or 0) - delta * ROW_H)))
end)
local routeRows = makeRows(listChild, LIST_ROWS, listChild, 0)
routeRows[1]:ClearAllPoints()
routeRows[1]:SetPoint("TOPLEFT", listChild, "TOPLEFT", 0, 0) routeRows[1]:SetPoint("RIGHT", listChild, "RIGHT", 0, 0)
for i = 2, #routeRows do routeRows[i]:SetPoint("TOP", routeRows[i - 1], "BOTTOM", 0, -2) end
for _, r in ipairs(routeRows) do r:SetHeight(ROW_H - 2) end
local zoneLine = RP:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
zoneLine:SetJustifyH("LEFT") zoneLine:SetPoint("LEFT") zoneLine:SetPoint("RIGHT")
local zoneLine2 = RP:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
zoneLine2:SetJustifyH("LEFT") zoneLine2:SetPoint("TOPLEFT", zoneLine, "BOTTOMLEFT", 0, -2) zoneLine2:SetPoint("RIGHT")
-- "Zones": the best few zones by XP per minute (what /qroute zones prints), foldable
local zonesHeader = CreateFrame("Button", nil, RP)
zonesHeader:SetHeight(14)
zonesHeader.text = zonesHeader:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
zonesHeader.text:SetPoint("LEFT") zonesHeader.text:SetJustifyH("LEFT")
zonesHeader:RegisterForClicks("LeftButtonUp")
zonesHeader:SetScript("OnClick", function() db().zonesFold = not db().zonesFold if R.RenderTab then R.RenderTab() end end)
zonesHeader:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:SetText("Zones by XP per minute")
    GameTooltip:AddLine("Quests you can do there, their XP, and the time to get there are all counted.", 1, 1, 1, true)
    GameTooltip:AddLine("Includes the later quests of chains that stay in the zone. Grey and dungeon quests aren't counted.", 0.7, 0.7, 0.7, true)
    GameTooltip:AddLine("Other zones are listed only with 8+ quests to do (worth the trip), judged at your level plus how far into it you are (near a level-up: as if you had it). (x lvl) = how many levels their XP is.", 0.7, 0.7, 0.7, true)
    GameTooltip:AddLine("Click to fold. /qroute zones prints the full list.", 0.7, 0.7, 0.7, true)
    GameTooltip:Show()
end)
zonesHeader:SetScript("OnLeave", function() GameTooltip:Hide() end)
local zonesAll = CreateFrame("Button", nil, zonesHeader)
zonesAll:SetSize(60, 14)
zonesAll:SetPoint("RIGHT", zonesHeader, "RIGHT", 0, 0)
zonesAll.text = zonesAll:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
zonesAll.text:SetAllPoints() zonesAll.text:SetJustifyH("RIGHT")
zonesAll.text:SetText("|cff66ccffAll zones >|r")
zonesAll:SetScript("OnClick", function() if R.ShowZoneWindow then R.ShowZoneWindow() end end)
local zonesText = RP:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
zonesText:SetJustifyH("LEFT") zonesText:SetSpacing(2)
zonesText:SetPoint("TOPLEFT", zonesHeader, "BOTTOMLEFT", 0, -3) zonesText:SetPoint("RIGHT", RP, "RIGHT", 0, 0)
local ZONES_SHOW = 4
local function zonesList()
    local list = {}
    -- the zone you're in, then only zones with enough to stay for (a move should be worth the trip)
    local hereId = R.zoneHere and R.zoneHere.id
    for _, Z in pairs(R.zoneTable or {}) do
        if Z.n and Z.n > 0 and (Z.rate or 0) > 0
           and (Z.id == hereId or (not Z.city and Z.n + (Z.chainQ or 0) >= (R.ZONE_STAY_MIN or 8))) then list[#list + 1] = Z end
    end
    table.sort(list, function(a, b) return (a.rate or 0) > (b.rate or 0) end)
    return list
end
local sepZone = RP:CreateTexture(nil, "ARTWORK")
sepZone:SetColorTexture(BORDER[1], BORDER[2], BORDER[3], 0.25)
sepZone:SetHeight(1)
sepZone:SetPoint("BOTTOMLEFT", zoneLine, "TOPLEFT", 0, 4) sepZone:SetPoint("BOTTOMRIGHT", zoneLine, "TOPRIGHT", 0, 4)
local MAXTIPS = 4
local tips = {}
for i = 1, MAXTIPS do
    local fs = RP:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    fs:SetJustifyH("LEFT")
    fs:SetPoint("TOPLEFT", i == 1 and zoneLine2 or tips[i - 1], "BOTTOMLEFT", 0, i == 1 and -8 or -3)
    fs:SetPoint("RIGHT", RP, "RIGHT", 0, 0)
    fs:SetJustifyV("TOP")
    tips[i] = fs
end
local sepTips = RP:CreateTexture(nil, "ARTWORK")
sepTips:SetColorTexture(BORDER[1], BORDER[2], BORDER[3], 0.25)
sepTips:SetHeight(1)
sepTips:SetPoint("BOTTOMLEFT", tips[1], "TOPLEFT", 0, 4) sepTips:SetPoint("BOTTOMRIGHT", tips[1], "TOPRIGHT", 0, 4)

-- hover the hero for the solo reasoning
local heroHover = CreateFrame("Frame", nil, RP)
heroHover:SetPoint("TOPLEFT", heroIcon, "TOPLEFT") heroHover:SetPoint("BOTTOMRIGHT", heroHow, "BOTTOMRIGHT")
heroHover:EnableMouse(true)
-- right-click the current step: skip it for this session (same as /qroute skip)
heroHover:SetScript("OnMouseUp", function(_, button)
    if button ~= "RightButton" or not R.current then return end
    if R.ClearCommit then R.ClearCommit() end
    local st = R.current.step
    R.skipped[st.questId] = true
    if R.Journal then R.Journal("skip", { tostring(st.questId) .. ":" .. tostring(st.name), "right-click" }) end
    print(format("|cffffd100QuestRoute:|r skipping \"%s\" for this session (/qroute unskip to bring it back)", st.name or "?"))
    if R.MarkDirty then R.MarkDirty() end
end)
heroHover:SetScript("OnEnter", function(self)
    local s = R.current and R.current.step
    if not s then return end
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:AddLine(s.name or "?", 1, 0.82, 0)
    if s.solo then GameTooltip:AddLine(SOLO_TAG[s.solo] or s.solo) end
    if s.soloWhy then GameTooltip:AddLine(s.soloWhy, 1, 1, 1, true) end
    GameTooltip:AddLine(format("~%s XP%s", kxp(s.xp or 0), (s.chainN or 0) > 0 and format(", opens %d more in its chain", s.chainN) or ""), 0.7, 0.7, 0.7)
    local okh, hp = pcall(R.StepHelp, s)
    if okh and hp and hp.summary then GameTooltip:AddLine(hp.summary, 0.8, 0.8, 0.8, true) end
    if s.kind == "objective" and R.SpotInfo and R.current.point then
        local si = R.SpotInfo(s, R.current.point)
        if si then GameTooltip:AddLine("Spawns: " .. si, 0.6, 0.6, 0.6, true) end
    end
    GameTooltip:AddLine("Right-click: skip this one for now", 0.5, 0.8, 1)
    GameTooltip:Show()
end)
heroHover:SetScript("OnLeave", function() GameTooltip:Hide() end)
heroHover:SetScript("OnMouseDown", function() if not db().locked then panel:StartMoving() end end)
heroHover:SetScript("OnMouseUp", function() panel:GetScript("OnDragStop")(panel) end)

-- map pin
local pinned
local function pin(point)
    if not (db().pin and point and point[5] and point[6] and C_Map and C_Map.SetUserWaypoint and UiMapPoint) then return end
    local key = format("%s:%.1f:%.1f", tostring(point[4]), point[5] or 0, point[6] or 0)
    if key == pinned then return end
    local ZoneDB = QuestieLoader and QuestieLoader:ImportModule("ZoneDB")
    local uiMap = ZoneDB and ZoneDB.GetUiMapIdByAreaId and point[4] and ZoneDB:GetUiMapIdByAreaId(point[4])
    if not uiMap or (C_Map.CanSetUserWaypointOnMap and not C_Map.CanSetUserWaypointOnMap(uiMap)) then return end
    if pcall(C_Map.SetUserWaypoint, UiMapPoint.CreateFromCoordinates(uiMap, point[5] / 100, point[6] / 100)) then
        pinned = key
        -- (no super-tracking: Blizzard's own quest and item code reads that state, and an addon setting it
        --  can make the game block a later item use, like the recipe earlier. The map pin is enough.)
    end
end
R.ClearPin = function() pinned = nil end

local function zoneAdvice()
    local here, better = R.zoneHere, R.zoneBetter or R.zoneNext
    local label = R.zoneMove and "Go to:" or (R.zoneBetter and "Better zone:" or "Next zone:")
    if not (here and here.id) then
        zoneLine:SetText(R.rxpZone and (GREY .. "RestedXP at your level:|r " .. R.rxpZone) or "")
        zoneLine2:SetText("")
        return
    end
    local hereName = R.ZoneName(here.id)
    if better then
        zoneLine:SetText(format("%s%s|r %s%s|r%s  %s%d quests, ~%s XP%s|r", GOLD, label, WHITE, R.ZoneName(better.id), GREY .. (R.ZoneTag and R.ZoneTag(better) or "") .. "|r", GREY,
            better.n + (better.chainN or 0), rk(better.xp), better.travel and better.travel > 60 and
            format(", %d min %s", floor(better.travel / 60 + 0.5),
                   better.how == "fly" and ("by flight from " .. short(R.FlightName(better.from) or "?", 16))
                   or better.how == "boat" and "by boat" or "walk") or ""))
        zoneLine2:SetText(format("%s%s: ~%s XP left%s%s", hereName, R.ZoneTag and R.ZoneTag(here) or "", rk((here.turnXP or 0) + (here.workXP or 0) + (here.chainRaw or 0)),
            R.ZoneSplit and (" " .. R.ZoneSplit(here)) or "", R.zoneNext and " (nearly done)" or ""))
    else
        zoneLine:SetText(format("%s%s|r%s  %s~%s XP left%s|r", GOLD, hereName, GREY .. (R.ZoneTag and R.ZoneTag(here) or "") .. "|r", GREY,
            rk((here.turnXP or 0) + (here.workXP or 0) + (here.chainRaw or 0)), R.ZoneSplit and (" " .. R.ZoneSplit(here)) or ""))
        zoneLine2:SetText(R.rxpZone and ("RestedXP at your level: " .. R.rxpZone) or "")
    end
end

--- "(12k to hand in, 8k to do, 10k more in chains)" for a zone's leftover XP
function R.ZoneSplit(Z)
    if not Z then return "" end
    local parts = {}
    if (Z.turnXP or 0) >= 500 then parts[#parts + 1] = format("%s to hand in", rk(Z.turnXP)) end
    if (Z.workXP or 0) >= 500 then parts[#parts + 1] = format("%s to do", rk(Z.workXP)) end
    if (Z.chainRaw or 0) >= 500 then parts[#parts + 1] = format("%s in chains", rk(Z.chainRaw)) end
    return #parts > 0 and ("(" .. table.concat(parts, ", ") .. ")") or ""
end

-- tips: worked out at most every 10 seconds (some of them read bags and buffs)
local tipCache, tipAt = {}, -1e9
local function buildTips(force)
    if not force and GetTime() - tipAt < 10 then return tipCache end
    tipAt = GetTime()
    local out = {}
    local function add(s) if s and #out < MAXTIPS then out[#out + 1] = s end end
    pcall(function()
        -- a level from hand-ins: only the ones in the zone you're standing in (hand-ins spread over other towns and
        -- continents are no help right now)
        local _, _, need = R.ReadyTurnins()
        local here = R.PlayerZone and R.PlayerZone()
        for _, z in ipairs(R.HandInSpread and R.HandInSpread() or {}) do
            if z.id == here and z.n > 0 and need > 0 and z.xp >= need then
                add(format("|cff33ff33Hand in %d quest%s here: +%s XP = level %d!|r", z.n, z.n > 1 and "s" or "", kxp(z.xp), UnitLevel("player") + 1))
            end
        end
        add(R.LogTip and R.LogTip())
        local H = LibStub and LibStub("HereBeDragons-2.0", true)
        local x, y, inst
        if H then x, y, inst = H:GetPlayerWorldPosition() end
        -- a flight master you haven't talked to, close by: always worth the detour
        if x and R.FlightNodesNear then
            local fp, fd = R.FlightNodesNear(x, y, inst, 250)
            if fp then add(format("|cff66ccffFlight path:|r talk to the flight master at %s (%s)", short(R.FlightName(fp) or "?", 20), yards(fd))) end
        end
        add(R.HandInTip and R.HandInTip())
        if R.NeedsFlightMap and R.NeedsFlightMap() and UnitLevel("player") >= 10 then
            add("|cff66ccffFlights:|r open a flight master's map once, so routes can use the flight paths you know")
        end
        local _, tname, td = R.TrainAdvice(x, y, inst)
        if tname then add(format("%sTrain:|r new ranks at %s (%s)  %s/qroute train|r", GOLD, short(tname, 18), yards(td), DIM)) end
        add(R.GrindTip and R.GrindTip())
        add(R.HyjalTip and R.HyjalTip())
        local b = R.Buffs()
        if b.xp then add(format("|cff66ccffXP buff:|r %s%s", short(b.xp.name, 22), b.xp.left and format(" (%dm)", floor(b.xp.left / 60)) or ""))
        elseif b.xpItem then add(format("|cff66ccffUse|r %s for bonus XP", short(b.xpItem, 26))) end
        if not b.food and b.foodItem then add(format("|cffffaa33Eat|r %s (Well Fed)", short(b.foodItem, 26))) end
        if b.fire then add("|cffff8833Campfire buff active|r") end
        local dg = R.Dungeons()[1]
        if dg and dg.n >= 3 then
            add(format("|cffc080ffDungeon:|r %s  %d quests, ~%s XP%s", short(dg.name, 18), dg.n, kxp(dg.xp),
                #dg.pick > 0 and format(" (%d to pick up)", #dg.pick) or ""))
        end
        add(R.HearthAdvice(R.zoneBetter or R.zoneNext or R.zoneHere))
        add(R.RepairTip and R.RepairTip())
        if R.BagsTip then add(R.BagsTip()) end
        if R.BankTip then add(R.BankTip()) end
        if R.GearTip then add(R.GearTip()) end
        local adv, skill, maxSkill, sName = R.SkillAdvice and R.SkillAdvice()
        if adv then add(format("|cffffaa33%s %d/%d:|r train it on easy mobs before hard pulls", sName, skill, maxSkill)) end
        local L = R.KillAdvice()
        if L then add(format("%sKill mobs level %d+ on your way|r", GREY, L)) end
        local drop = R.DropList()
        if #drop > 0 then add(format("%s%d quest%s worth dropping  /qroute drop|r", GREY, #drop, #drop > 1 and "s" or "")) end
    end)
    tipCache = out
    return out
end

local function renderRoute(route, why)
    local d = db()
    hideRows(routeRows)
    local cur = R.current
    R.arrowPoint = nil
    if not cur then
        heroIcon:SetTexture(QI .. "available_gray")
        heroName:SetText(GREY .. (why or "Nothing worth doing nearby") .. "|r")
        heroSub:SetText(why and "" or "Check the zone advice below, or grind a bit.")
        heroHow:SetText("")
        heroDist:SetText("")
        R.ArrowSet("") R.ArrowHint("")
    else
        local s = cur.step
        heroIcon:SetTexture(iconFor(s))
        heroName:SetText(format("%s%s:|r %s", GOLD, VERB[s.kind], s.name or "?"))
        local bits = {}
        if s.solo then bits[#bits + 1] = SOLO_TAG[s.solo] or s.solo end
        -- a quest above your level: say how far above (orange, red at 4+)
        local over = s.kind ~= "turnin" and s.qlevel and (s.qlevel - UnitLevel("player")) or 0
        if over > 0 then bits[#bits + 1] = format("%slevel %d (+%d)|r", over >= 4 and "|cffff4040" or "|cffff9933", s.qlevel, over) end
        local tr = cur.travel
        if s.kind == "travel" then
            local Z = s.zone
            table.insert(bits, 1, format(s.sea and "|cff66ccffBetter zone across the sea: %d quests|r" or "|cff66ccffTime to move: %d quests there|r", s.n or 0))
            heroDist:SetText(Z and Z.travel and Z.travel < 1e8 and format("~%d min", max(1, floor(Z.travel / 60 + 0.5))) or "")
            R.ArrowSet("Travel to " .. short(s.zoneName or "?", 22))
        elseif tr and (tr.how == "hearth" or tr.how == "hearth+fly") then
            local _, bind = R.HearthPoint()
            local via = tr.how == "hearth+fly" and format(", fly %s > %s", short(R.FlightName(tr.from) or "?", 14), short(R.FlightName(tr.to) or "?", 14)) or ""
            table.insert(bits, 1, format("|cff66ff99Hearth to %s%s|r", short(bind or "your inn", 16), via))
            R.ArrowSet("Use your Hearthstone")
            heroDist:SetText(format("~%d min", max(1, floor(tr.time / 60 + 0.5))))
        elseif tr and tr.from and tr.to then
            R.arrowPoint = { tr.from.x, tr.from.y, tr.from.inst }
            local fromName, toName = R.FlightName(tr.from) or "flight master", R.FlightName(tr.to) or "?"
            table.insert(bits, 1, format("|cff66ff99Fly %s > %s|r", short(fromName, 16), short(toName, 16)))
            R.ArrowSet("Flight master: " .. short(fromName, 22))
            heroDist:SetText(format("~%d min", max(1, floor(tr.time / 60 + 0.5))))
        else
            -- on foot: the zones on the way when it's not in the one you're in, and the time when it's a trek
            local H = LibStub and LibStub("HereBeDragons-2.0", true)
            local px, py, pinst
            if H then px, py, pinst = H:GetPlayerWorldPosition() end
            local p = cur.point
            local path = (px and p and p[3] == pinst and R.ZonesAlong) and R.ZonesAlong(px, py, p[1], p[2], pinst) or {}
            local spd = (IsMounted and IsMounted()) and (R.MOUNT_SPEED or 11) or (R.SPEED or 7)
            local secs = cur.dist and cur.dist < 1e8 and cur.dist / spd
            if #path >= 2 then
                local names = {}
                for i, z in ipairs(path) do names[i] = short(z, 16) end
                local doubt
                for _, z in ipairs(path) do if R.HARD_WALK and R.HARD_WALK[z] then doubt = z end end
                table.insert(bits, 1, format("|cff66ff99%s %s|r%s", #path > 2 and "Through" or "To", table.concat(names, " > "),
                    doubt and format(" |cffffaa33(not sure there's a way through %s)|r", doubt) or ""))
                R.ArrowSet("|cff66ff99In " .. short(path[#path], 24) .. "|r")   -- the line under says what to do; the quest name would repeat the tracker
            else
                R.ArrowSet("")
            end
            heroDist:SetText(secs and secs >= 120 and format("%s ~%d min", yards(cur.dist), floor(secs / 60 + 0.5)) or yards(cur.dist))
        end
        -- a flight master you don't have yet where you're going: say so (it's part of why this step was picked)
        if cur.newFP and not R.KnownFlights()[cur.newFP.id] then
            local p = cur.point
            local d = p and sqrt((cur.newFP.x - p[1]) ^ 2 + (cur.newFP.y - p[2]) ^ 2)
            table.insert(bits, 1, format("|cff66ccffAlso grab the %s flight path%s|r", short(R.FlightName(cur.newFP) or "new", 18),
                d and d > 60 and format(" (%s from it)", yards(d)) or ""))
        end
        -- the route line under the name: travel first, then who and what
        heroSub:SetWordWrap(true)
        heroSub:SetText(GREY .. table.concat(bits, "  -  ") .. "|r")
        -- the plain-words part
        local ok, help = pcall(R.StepHelp, s)
        help = ok and help or nil
        local how = {}
        for i, l in ipairs(help and help.lines or {}) do if i <= 8 then how[#how + 1] = "|cffffd100>|r " .. l end end
        -- the other quests worked in this area: one short line each, "Also here" (same spot) or "On the way"
        do
            local list = {}
            for _, a in ipairs(cur.alsoHere or {}) do list[#list + 1] = { a, "Also here" } end
            if R.OnTheWay then
                for _, w in ipairs(R.OnTheWay(2)) do list[#list + 1] = { w.step, "On the way" } end
            end
            for k, e in ipairs(list) do
                if k > 4 then how[#how + 1] = format("%s+%d more nearby|r", GREY, #list - 4) break end
                local a = e[1]
                local total, left = a.rtotal or a.total or 0, a.left or 0
                local prog = (total > 0 and left > 0 and left <= total) and format(" %d/%d", total - left, total) or (left > 0 and format(" (%d left)", left) or "")
                local front = (total > 0 and left > 0 and left <= total) and format("%d/%d ", total - left, total) or ""
                local verb = (a.otype == "monster" or not a.otype) and "kill" or "get"
                -- a quest with several kill targets (15 of each of four mobs): each with its own count, not one sum
                if verb == "kill" and a.objs and #a.objs > 1 then
                    local parts = {}
                    for oi, o in ipairs(a.objs) do
                        if oi > 5 then parts[#parts + 1] = format("+%d more", #a.objs - 5) break end
                        parts[#parts + 1] = (o.need > 1 and format("%d/%d ", o.got, o.need) or "") .. short(o.name ~= "" and o.name or (a.who or "?"), 22)
                    end
                    how[#how + 1] = format("|cff66ccff%s:|r kill %s", e[2], table.concat(parts, ", "))
                elseif verb == "get" then
                    if a.item and a.name and a.item ~= a.name then
                        how[#how + 1] = format("|cff66ccff%s:|r %s%s  %s(%s)|r", e[2], front, short(a.item, 24), GREY, short(a.name, 22))
                    else
                        how[#how + 1] = format("|cff66ccff%s:|r %s%s", e[2], front, short(a.name or a.item or a.who, 28))
                    end
                else
                    how[#how + 1] = format("|cff66ccff%s:|r %s %s%s", e[2], verb, front, short(a.who or a.name, 24))
                end
            end
        end
        -- where the mobs are: how crowded this spot is and where the other camps lie
        if s.kind == "objective" and R.SpotInfo then
            local si = R.SpotInfo(s, cur.point)
            local iv = R.InViewCount and R.InViewCount(s)
            if iv and iv > 0 then how[#how + 1] = format("|cff66ff99%d %s in view now|r", iv, short(s.who or "mobs", 22)) end
            local ti2 = R.TourInfo and R.TourInfo()
            if ti2 then how[#how + 1] = "|cff66ccff" .. ti2 .. "|r" end

        end
        -- a hand-in: the other quests that can be handed in at the same stop
        if s.kind == "turnin" and R.HandInsHere then
            local hh = R.HandInsHere()
            if hh and #hh > 0 then
                local names, xp = {}, s.xp or 0
                for k, a in ipairs(hh) do
                    xp = xp + (a.xp or 0)
                    if k <= 3 then names[#names + 1] = WHITE .. short(a.name, 24) .. "|r" end
                end
                how[#how + 1] = format("|cff66ccffAlso hand in here:|r %s%s  %s(+%s XP in all)|r", table.concat(names, ", "),
                    #hh > 3 and format(" +%d", #hh - 3) or "", GREY, kxp(xp))
            end
        end
        local iq = (not s.itemStart) and R.ItemQuestLines and R.ItemQuestLines()
        if iq then for k = #iq, 1, -1 do table.insert(how, 1, iq[k]) end end
        local lk = R.LookoutLines and R.LookoutLines()
        if lk then for k = #lk, 1, -1 do table.insert(how, 1, lk[k]) end end
        local dl = R.DetourLine and R.DetourLine()
        if dl then table.insert(how, 1, dl) end
        local zh = R.ZoneHeadsUp and R.ZoneHeadsUp(cur)
        if zh then table.insert(how, 1, zh) end
        heroHow:SetText(table.concat(how, "\n"))
        R.ArrowHint(help and help.action or "")
        -- on a flight: the time left and what comes next
        local ti = R.TaxiInfo and R.TaxiInfo()
        if ti then
            heroName:SetText(format("%sFlying to|r %s", GOLD, short(ti.to or "?", 26)))
            heroDist:SetText(ti.left and format("%d:%02d left", floor(ti.left / 60), floor(ti.left % 60)) or format("%d:%02d in", floor(ti.elapsed / 60), floor(ti.elapsed % 60)))
            local nxt = {}
            for i = 1, min(#route, 3) do nxt[#nxt + 1] = short(route[i].step.name or "?", 20) end
            heroHow:SetText(format("|cffffd100>|r After landing: %s\n|cffffd100>|r %s", table.concat(nxt, " > "),
                ti.learned and "Good time to eat, sort bags, or look at the Gear tab" or "Timing this flight so the next one shows a countdown"))
        end
        pin(cur.point)
        if d.list and #route > 1 then
          if not d.listFold then
            for i = 2, min(#route, #routeRows + 1) do
                local e = route[i]
                local warn = e.step.solo == "risky" and " |cffffaa33(risky)|r" or (e.step.solo == "solo" and " |cff33ff33(elite)|r" or "")
                local dist = e.step.kind == "travel" and (e.step.sea and "|cff66ccffacross the sea|r" or "|cff66ccffmove zones|r")
                             or e.travel and format("|cff66ff99%s|r ~%dm", e.travel.how == "fly" and "fly" or "hearth", max(1, floor(e.travel.time / 60 + 0.5)))
                             or ("+" .. yards(e.dist))
                local zn = ""
                if e.point and R.ZoneAtWorld and cur.point then
                    local z, zc = R.ZoneAtWorld(e.point[1], e.point[2], e.point[3]), R.ZoneAtWorld(cur.point[1], cur.point[2], cur.point[3])
                    if z and z ~= zc then zn = " " .. DIM .. "(" .. short(z, 14) .. ")|r" end
                end
                setRow(routeRows[i - 1], iconFor(e.step), format("%s%s|r %s%s%s", GREY, VERB[e.step.kind], short(e.step.name, 60), warn, zn), "", dist)
                routeRows[i - 1].tip = e.step.name
            end
          end
        end
    end
    -- the sub-header and the scrolling list
    local nList = (cur and d.list and not d.listFold) and min(#route - 1, #routeRows) or 0
    local anyList = cur and d.list and #route > 1
    if anyList then
        listHeader.text:SetText(format("%s%s Quests coming up|r %s(%d)|r", GOLD, d.listFold and "[+]" or "[-]", GREY, #route - 1))
        listHeader:Show()
    else listHeader:Hide() end
    if nList > 0 then
        local vis = min(nList, LIST_SHOW)
        listScroll:SetHeight(ROW_H * vis)
        listChild:SetHeight(ROW_H * nList)
        listScroll:SetVerticalScroll(0)
        listScroll:Show()
    else listScroll:Hide() end
    zoneLine:ClearAllPoints()
    zoneLine:SetPoint("LEFT", RP, "LEFT") zoneLine:SetPoint("RIGHT", RP, "RIGHT")
    zoneLine:SetPoint("TOP", nList > 0 and listScroll or (anyList and listHeader or divider), "BOTTOM", 0, -8)
    zoneAdvice()
    -- the zones list
    local zl = zonesList()
    local zonesOn = #zl > 0
    zonesHeader:ClearAllPoints()
    zonesHeader:SetPoint("TOPLEFT", (zoneLine2:GetText() or "") ~= "" and zoneLine2 or zoneLine, "BOTTOMLEFT", 0, -6)
    zonesHeader:SetPoint("RIGHT", RP, "RIGHT", 0, 0)
    if zonesOn then
        zonesHeader.text:SetText(format("%s%s Zones|r %s(XP per minute, incl. getting there)|r", GOLD, d.zonesFold and "[+]" or "[-]", GREY))
        zonesHeader:Show()
        if d.zonesFold then zonesText:SetText("") zonesText:Hide()
        else
            local hereId = R.zoneHere and R.zoneHere.id
            local lines = {}
            for i = 1, min(ZONES_SHOW, #zl) do
                local Z = zl[i]
                local dq = 0
                for _ in pairs(Z.dungeonQ or {}) do dq = dq + 1 end
                local trip = (Z.id == hereId) and "here" or format("%d min%s", floor((Z.travel or 0) / 60 + 0.5),
                    Z.how == "fly" and " fly" or Z.how == "boat" and " boat" or "")
                local xpMax = UnitXPMax("player") or 0
                local lvls = xpMax > 0 and (Z.xp or 0) / xpMax or 0
                lines[#lines + 1] = format("%s%d.|r %s%s|r  %d quests, ~%s%s, %s  %s%.1fk/min|r%s", GREY, i, Z.id == hereId and GOLD or WHITE,
                    short(R.ZoneName(Z.id), 18), Z.n + (Z.chainQ or 0), rk(Z.xp or 0),
                    lvls >= 0.2 and format(" (%.1f lvl)", lvls) or "", trip, GREY, (Z.rate or 0) * 60 / 1000,
                    dq > 0 and format(" %s+%d dungeon|r", GREY, dq) or "")
            end
            zonesText:SetText(table.concat(lines, "\n"))
            zonesText:Show()
        end
    else zonesHeader:Hide() zonesText:Hide() end
    local zonesLast = zonesOn and ((not d.zonesFold) and zonesText or zonesHeader) or nil
    tips[1]:ClearAllPoints()
    tips[1]:SetPoint("TOPLEFT", zonesLast or ((zoneLine2:GetText() or "") ~= "" and zoneLine2 or zoneLine), "BOTTOMLEFT", 0, -8)
    tips[1]:SetPoint("RIGHT", RP, "RIGHT", 0, 0)
    local tl = buildTips()
    for i = 1, MAXTIPS do tips[i]:SetText(tl[i] or "") end
    if tl[1] then sepTips:Show() else sepTips:Hide() end
    -- width: what the longest line needs
    local w = 0
    local function need(fs, extra) local sw = (fs.GetUnboundedStringWidth and fs:GetUnboundedStringWidth()) or fs:GetStringWidth() or 0 w = max(w, sw + extra) end
    need(heroName, 30 + 60) need(heroSub, 30)
    for _, r in ipairs(routeRows) do if r:IsShown() then need(r.left, 19 + 60) end end
    need(zoneLine, 0) need(zoneLine2, 0)
    for i = 1, MAXTIPS do if (tips[i]:GetText() or "") ~= "" then need(tips[i], 0) end end
    local last = zonesLast or ((zoneLine2:GetText() or "") ~= "" and zoneLine2 or zoneLine)
    for i = 1, MAXTIPS do if (tips[i]:GetText() or "") ~= "" then last = tips[i] end end
    fitPanel(w + PAD * 2, last, 250, 300)          -- the Route tab stays narrow; long lines wrap instead
end

-- -------------------------------------------------------------- Gear tab ---
local GP = pages.gear
-- budget box: how much gold the plan may spend (blank = everything above your reserve)
local budgetLabel = GP:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
budgetLabel:SetPoint("TOPLEFT", 0, -29)      -- second row: the view buttons are above
budgetLabel:SetText("Budget")
local budgetBox = CreateFrame("EditBox", nil, GP, "InputBoxTemplate")
budgetBox:SetSize(46, 16)
budgetBox:SetPoint("LEFT", budgetLabel, "RIGHT", 10, 0)
budgetBox:SetAutoFocus(false)
budgetBox:SetNumeric(true)
budgetBox:SetMaxLetters(6)
local budgetHint = GP:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
budgetHint:SetPoint("LEFT", budgetBox, "RIGHT", 4, 0)
local function budgetText()
    local b = db().gearBudget
    budgetBox:SetText(b and tostring(b) or "")
    budgetHint:SetText("g")
end
-- the most gold an upgrade may cost per 1% it adds (blank: the default for your level)
local valueLabel = GP:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
valueLabel:SetPoint("LEFT", budgetHint, "RIGHT", 14, 0)
valueLabel:SetText("Max per 1%")
local valueBox = CreateFrame("EditBox", nil, GP, "InputBoxTemplate")
valueBox:SetSize(34, 16)
valueBox:SetPoint("LEFT", valueLabel, "RIGHT", 8, 0)
valueBox:SetAutoFocus(false)
valueBox:SetMaxLetters(5)
local valueHint = GP:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
valueHint:SetPoint("LEFT", valueBox, "RIGHT", 4, 0)
local function valueText()
    local v = db().gearGoldPerPct
    valueBox:SetText(v and tostring(v) or "")
    valueHint:SetText(v and "g" or format("g %s(%.1f)|r", DIM, R.GearGoldPerPct and R.GearGoldPerPct() or 0))
end
valueBox:SetScript("OnEnterPressed", function(self)
    local n = tonumber(self:GetText())
    db().gearGoldPerPct = (n and n > 0) and n or nil
    self:ClearFocus()
    valueText()
    if R.GearChanged then R.GearChanged() end
end)
valueBox:SetScript("OnEscapePressed", function(self) self:ClearFocus() valueText() end)
valueBox:SetScript("OnEditFocusLost", function() valueText() end)
valueBox:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:AddLine("Worth it?")
    GameTooltip:AddLine("The most gold an upgrade may cost for each 1% it adds to your gear. Pricier ones aren't listed: while leveling, gear is replaced again soon. Leave it blank for the default (a tenth of your level).", 1, 1, 1, true)
    GameTooltip:Show()
end)
valueBox:SetScript("OnLeave", function() GameTooltip:Hide() end)
R.ValueBoxText = valueText
budgetBox:SetScript("OnEnterPressed", function(self)
    local n = tonumber(self:GetText())
    db().gearBudget = (n and n > 0) and n or nil
    self:ClearFocus()
    budgetText()
    if R.GearChanged then R.GearChanged() end
end)
budgetBox:SetScript("OnEscapePressed", function(self) self:ClearFocus() budgetText() end)
budgetBox:SetScript("OnEditFocusLost", function() budgetText() end)
budgetBox:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:AddLine("Gear budget")
    GameTooltip:AddLine("The most gold the plan will spend. Type a number and press Enter. Leave it blank to use everything above your reserve.", 1, 1, 1, true)
    GameTooltip:Show()
end)
budgetBox:SetScript("OnLeave", function() GameTooltip:Hide() end)

local gearHead = GP:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
gearHead:SetPoint("TOPLEFT", budgetLabel, "BOTTOMLEFT", 0, -8) gearHead:SetPoint("RIGHT") gearHead:SetJustifyH("LEFT")
local gearRows = makeRows(GP, 24, gearHead, 6)
local gearOpen = {}     -- slot key -> showing its alternatives
local gearFoot = GP:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
gearFoot:SetJustifyH("LEFT")
gearFoot:SetWordWrap(true)
gearFoot:SetText("|cff33ff33Green|r buy now  -  |cffffd100Gold|r a quest in your log rewards it  -  |cffff7777Red|r save up  -  Gray: later level. The auction house opens a shopping list for the green ones. Prices: lowest listing (TradeSkillMaster, or Auctionator's last scan).")
local rescan = CreateFrame("Button", nil, GP, "UIPanelButtonTemplate")
rescan:SetSize(70, 18)
rescan:SetText("Rescan")
rescan:SetScript("OnClick", function()
    if db().gearMode ~= "60" and R.GearScan.state == "scanning" then return end     -- already scanning
    if db().gearMode == "60" then R.PrepStart() else R.GearStart() end
    R.RenderTab()
end)
-- three views: Buy (upgrades to buy now), Lv 60 (what to work toward), Swap (your other spec's gear)
local MODES = {
    { "now", "Buy", "Upgrades you can buy now, within your budget" },
    { "60", "Lv 60", "The best gear to work toward for level 60, per slot, scored for your spec at 60: dungeon drops and dungeon quests (Dungeon Journal addon) and the auction house" },
    { "swap", "Swap", "The best gear you already own (worn, bags, bank) for each of your specs, and what to change when you switch" },
}
local modeButtons = {}
for i, m in ipairs(MODES) do
    local b = CreateFrame("Button", nil, GP, "UIPanelButtonTemplate")
    b:SetSize(58, 20)
    b:SetText(m[2])
    b:SetScript("OnClick", function()
        db().gearMode = m[1]
        if m[1] == "60" and R.Prep.state == "idle" then R.PrepStart() end
        R.RenderTab()
    end)
    b:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine(m[2])
        GameTooltip:AddLine(m[3], 1, 1, 1, true)
        GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    modeButtons[i] = b
end
local modeBtn = modeButtons[1]          -- the left-most, for anchoring

-- one gear row: the item, what it adds, its price, and a tooltip comparing it with what you wear
-- a short price for gear rows: 54g 70s, 5g, 70s
local function coin(c)
    if not c or c <= 0 then return "" end
    local g, sv = floor(c / 10000), floor(c / 100) % 100
    if g >= 100 then return format("%dg", g) end
    if g >= 1 then return sv > 0 and format("%dg %ds", g, sv) or format("%dg", g) end
    return sv > 0 and format("%ds", sv) or format("%dc", floor(c % 100))
end

local function fillGearRow(row, it, val, kind, priceColor, hitAfter, prefix, hint)
    local p = { hitAfter = hitAfter }
    local total = R.TotalScore and R.TotalScore() or 0
    local pct = total > 0 and val / total * 100 or nil
    local up = pct and format("|cff33ff33+%.1f%%|r", pct) or format("|cff33ff33+%d|r", floor(val + 0.5))
    local price = priceColor .. coin(it.cost) .. "|r"
    if kind == "later" then price = price .. format(" |cffa0a0a0L%d|r", it.minLevel or 0) end
    setRow(row, it.icon, (prefix or "") .. (it.link or ("item " .. it.id)), up, price, it.link, hint)
    row.mid:SetWidth(44)
    row.right:SetWidth(kind == "later" and 70 or 52)
    -- tooltip: what it adds to you as a whole, what it replaces, and the stat-by-stat difference
    local L = { { " " } }
    L[#L + 1] = { format("QuestRoute: +%d points%s%s", floor(val + 0.5),
        pct and format(" (+%.1f%% of your gear's %d)", pct, floor(total + 0.5)) or "", it.empty and ", fills an empty slot" or ""), 0.2, 1, 0.2 }
    if R.HitNow and (it.dh or 0) ~= 0 then
        local cap = R.HitCap()
        local now = R.HitNow()
        local planHit = R.gearPlan and R.PlanHit(R.gearPlan) or now
        local function hc(h) return h >= cap and "|cff33ff33" or "|cffff7777" end
        L[#L + 1] = { format("Hit: this item %s%d%%. You: %s%.0f%%|r now, %s%.0f%%|r with %s (need %.1f%% to stop missing)",
            it.dh > 0 and "+" or "", it.dh, hc(now), now, hc(p.hitAfter or now), p.hitAfter or now,
            kind == "buy" and "the whole plan" or "this and the plan", cap), 1, 1, 1, true }
        -- the planned items that make up lost hit
        if it.dh < 0 and kind == "buy" then
            local help = {}
            for _, q in pairs(R.gearPlan or {}) do if q ~= it and (q.dh or 0) > 0 then help[#help + 1] = (q.link or "?") .. format(" +%d%%", q.dh) end end
            if #help > 0 then L[#L + 1] = { "Made up by " .. table.concat(help, ", "), 0.4, 1, 0.4, true } end
        end
        if now >= cap and it.dh > 0 then L[#L + 1] = { "You're already at the cap, so this hit adds little.", 1, 0.8, 0.3, true } end
    end
    local ok, replaced, lines = pcall(R.ScoreBreakdown, it.link, it.slot)
    if ok and replaced then
        L[#L + 1] = { #replaced > 0 and ("Replaces " .. table.concat(replaced, " + ")) or "Fills an empty slot", 1, 1, 1 }
        for j, l in ipairs(lines) do
            if j > 8 then break end
            local good = l[3] > 0.05 or (l[3] >= -0.05 and l[2] > 0)
            L[#L + 1] = { format("  %s%s %s  =  %s%.1f pts", l[2] > 0 and "+" or "", (l[2] % 1 == 0) and format("%d", l[2]) or format("%.1f", l[2]),
                l[1], l[3] >= 0 and "+" or "", l[3]), good and 0.4 or 1, good and 1 or 0.4, 0.4 }
        end
        L[#L + 1] = { "Points use RestedXP's weights, with hit past the cap worth little. On-hit and \"Equip:\" effects aren't counted.", 0.6, 0.6, 0.6, true }
    end
    local src = it.id and R.ItemSources and R.ItemSources(it.id)
    if src then L[#L + 1] = { src, 0.7, 0.7, 1, true } end
    row.lines = L
end

local renderGear
local prepOpen = {}
local function prepTotal(w)
    local t = 0
    for slot = 1, 18 do
        local l = slot ~= 4 and GetInventoryItemLink("player", slot)
        if l then t = t + (R.WithWeights(w, R.ItemScore, l) or 0) end
    end
    return t
end

local function renderPrep()
    local P = R.Prep
    hideRows(gearRows)
    budgetLabel:Hide() budgetBox:Hide() budgetHint:Hide() valueLabel:Hide() valueBox:Hide() valueHint:Hide()
    gearHead:ClearAllPoints()
    gearHead:SetPoint("TOPLEFT", GP, "TOPLEFT", 0, -28) gearHead:SetPoint("RIGHT", GP, "RIGHT", 0, 0)
    if P.state == "scanning" then
        gearHead:SetText(format("Level 60 prep: looking through %d / %d items...", P.done, P.total))
    elseif P.state == "blocked" then
        gearHead:SetText("|cffff5555Can't build the level 60 list:|r " .. (P.why or "?"))
    else
        local w = P.weights
        gearHead:SetText(format("Level 60 prep for %s%s", w and (w.Spec or "your spec") or "?",
            P.why and ("\n|cffffaa33" .. P.why .. "|r") or "") .. format("\n%sBest per slot vs what you wear, scored at level 60. Click a slot for more.|r", GREY))
    end
    local total = P.weights and prepTotal(P.weights) or 0
    local n = 0
    for _, s in ipairs(R.PrepPicks()) do
        local open = prepOpen[s.slot]
        for i, it in ipairs(s.items) do
            if i > 1 and not open then break end
            n = n + 1
            if n > #gearRows then break end
            local row = gearRows[n]
            local pct = total > 0 and it.gain / total * 100 or nil
            local up = pct and format("|cff33ff33+%.1f%%|r", pct) or ""
            local src = it.source or ""
            local short = src == "Auction house" and (R.Money(it.cost or 0) ~= "" and ("AH " .. R.Money(it.cost)) or "AH")
                          or src:match("^Quest") and "|cffffd100quest|r" or ("|cffa0a0ff" .. R.Short(src:match("^([^:]+)") or src, 18) .. "|r")
            local label = i == 1 and format("%s%-9s|r ", GREY, s.name) or "            |cffa0a0a0or|r "
            setRow(row, it.icon, label .. (it.link or it.name or ("item " .. it.id)), up, short, it.link,
                src .. ((it.minLevel or 0) > UnitLevel("player") and format("  (level %d)", it.minLevel) or ""))
            if type(row.vs) == "table" then row.vs:Hide() row.vsArrow:Hide() end
            row.onClick = function(_, button)
                if button == "LeftButton" then prepOpen[s.slot] = not prepOpen[s.slot] or nil renderGear() end
            end
        end
    end
    if n == 0 and P.state == "done" then
        gearHead:SetText(gearHead:GetText() .. "\n" .. WHITE .. "Nothing found that beats what you wear.|r")
    end
    gearFoot:SetText("Sources: dungeon loot and quests from the Dungeon Journal addon (dungeons for level "
        .. R.PREP_MIN_DUNGEON_LEVEL .. "+), and the auction house list. Hover an item for where it comes from.")
    gearFoot:ClearAllPoints()
    gearFoot:SetPoint("TOPLEFT", lastShown(gearRows, gearHead), "BOTTOMLEFT", 0, -8)
    gearFoot:SetPoint("RIGHT", GP, "RIGHT", 0, 0)
    fitPanel(420 * (db().textScale or 1), gearFoot)
end
local function renderSwap()
    hideRows(gearRows)
    budgetLabel:Hide() budgetBox:Hide() budgetHint:Hide() valueLabel:Hide() valueBox:Hide() valueHint:Hide()
    gearHead:ClearAllPoints()
    gearHead:SetPoint("TOPLEFT", GP, "TOPLEFT", 0, -28) gearHead:SetPoint("RIGHT", GP, "RIGHT", 0, 0)
    local mine, other = R.MySpec and R.MySpec(), R.OtherSpec and R.OtherSpec()
    local n = 0
    local function section(spec, title)
        local list, hasBank = R.SwapList(spec)
        n = n + 1
        if n > #gearRows then return end
        local h = gearRows[n]
        setRow(h, nil, GOLD .. title .. "|r", "", #list == 0 and "|cff33ff33nothing to change|r" or format("%d change%s", #list, #list > 1 and "s" or ""))
        if type(h.vs) == "table" then h.vs:Hide() h.vsArrow:Hide() end
        for _, c in ipairs(list) do
            n = n + 1
            if n > #gearRows then return end
            local r = gearRows[n]
            local where = c.item.where == "bank" and "|cffffaa33bank|r" or (c.item.where == "bags" and "bags" or "worn")
            setRow(r, (C_Item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(tonumber(c.item.link:match("item:(%d+)")) or 0)),
                format("%s%-9s|r ", GREY, R.SLOT_NAMES[c.slot] or "?") .. (c.item.link or "?"), "", where, c.item.link,
                c.worn and ("Instead of " .. c.worn) or "Fills an empty slot")
            if type(r.vs) == "table" then r.vs:Hide() r.vsArrow:Hide() end
        end
        return hasBank
    end
    local hasBank = mine and section(mine, format("Now (%s): better gear you own", mine))
    if other then section(other, format("If you switch to %s", other)) end
    -- cheap auction house buys for the other spec, on their own small budget
    local os = R.OffSpecScan
    if other and os then
        if os.state == "idle" then R.OffSpecStart() end
        n = n + 1
        if n <= #gearRows then
            local h = gearRows[n]
            local picks, spent, cap = R.OffSpecPicks()
            local right = os.state == "scanning" and format("looking... %d/%d", os.done, os.total)
                or os.state == "blocked" and ("|cffff5555" .. (os.why or "?") .. "|r")
                or (#picks == 0 and "nothing cheap" or format("%s of %s", money(spent), money(cap)))
            setRow(h, nil, GOLD .. format("Cheap buys for %s", other) .. "|r", "", right, nil,
                format("Auction house upgrades for %s over the best you own for it, planned on %s (/qroute gear offspec N to change).",
                    other, money(cap)))
            if type(h.vs) == "table" then h.vs:Hide() h.vsArrow:Hide() end
            for _, r in ipairs(picks) do
                n = n + 1
                if n > #gearRows then break end
                local row = gearRows[n]
                setRow(row, r.icon, format("%s%-9s|r ", GREY, R.SLOT_NAMES[r.slot] or "?") .. (r.link or "?"),
                    "", "|cff33ff33" .. money(r.cost) .. "|r", r.link,
                    r.empty and "Fills an empty slot for this spec." or "Better than the best you own for this spec.")
                if type(row.vs) == "table" then row.vs:Hide() row.vsArrow:Hide() end
            end
        end
    end
    gearHead:SetText(format("Gear swap for your specs, from what you wear, your bags and your bank.%s",
        hasBank == nil and "\n|cffffaa33No bank copy yet: open your bank once.|r" or ""))
    gearFoot:SetText("Bank items: get them out before you need them. Nothing is moved or equipped for you.")
    gearFoot:ClearAllPoints()
    gearFoot:SetPoint("TOPLEFT", lastShown(gearRows, gearHead), "BOTTOMLEFT", 0, -8)
    gearFoot:SetPoint("RIGHT", GP, "RIGHT", 0, 0)
    fitPanel(400 * (db().textScale or 1), gearFoot)
end

R.PrepChanged = function() if panel:IsShown() and db().tab == "gear" and db().gearMode == "60" then renderGear() end end

renderGear = function()
    rescan:ClearAllPoints()
    rescan:SetPoint("TOPRIGHT", GP, "TOPRIGHT", 0, 0)
    -- the three views sit together on the left of the top row, Rescan on the right; the budget has the row below
    rescan:SetSize(70, 20)
    for i = 1, #modeButtons do
        local b = modeButtons[i]
        b:ClearAllPoints()
        if i == 1 then b:SetPoint("TOPLEFT", GP, "TOPLEFT", 0, 0) else b:SetPoint("LEFT", modeButtons[i - 1], "RIGHT", 3, 0) end
        b:SetEnabled(MODES[i][1] ~= (db().gearMode or "now"))
    end
    rescan:SetShown(db().gearMode ~= "swap")
    if db().gearMode == "60" then return renderPrep() end
    if db().gearMode == "swap" then return renderSwap() end
    budgetLabel:Show() budgetBox:Show() budgetHint:Show() valueLabel:Show() valueBox:Show() valueHint:Show()
    gearHead:ClearAllPoints()
    gearHead:SetPoint("TOPLEFT", budgetLabel, "BOTTOMLEFT", 0, -8) gearHead:SetPoint("RIGHT")
    local scan = R.GearScan
    if scan.state == "idle" then R.GearStart() end
    hideRows(gearRows)
    local w = R.Weights and R.Weights()
    local scored = w and format("%sScored for %s (%s)|r", GREY, w.Spec or "your class", w.Title or w.Kind or "?") or ""
    if scan.state == "scanning" then
        -- while it scans, just the progress: planning a list from half the results every half second is the slow part
        if scan.phase == "filter" then
            gearHead:SetText(format("Narrowing the auction house list to what you could use...\n%s", scored))
        else
            gearHead:SetText(format("Checking %d auction house items you could use...  %d / %d\n%s", scan.total, scan.done, scan.total, scored))
        end
        gearFoot:SetText("")
        gearFoot:ClearAllPoints()
        gearFoot:SetPoint("TOPLEFT", gearHead, "BOTTOMLEFT", 0, -8)
        gearFoot:SetPoint("RIGHT", GP, "RIGHT", 0, 0)
        if not budgetBox:HasFocus() then budgetText() end
        if not valueBox:HasFocus() then valueText() end
        fitPanel(390 * (db().textScale or 1), gearFoot)
        return
    end
    local picks, budget, planned = R.GearPicks()
    if scan.state == "blocked" then
        gearHead:SetText("|cffff5555Can't build the list:|r " .. (scan.why or "?"))
    else
        gearHead:SetText(scored .. (R.GearBudget() and "" or format("%s, keeping %s back|r", GREY, coin(R.GearReserve())))
            .. "\n|cff66ccffAlt-click two items to compare them|r")
    end
    local tagColor = { buy = "|cff33ff33", save = "|cffff7777", later = "|cffa0a0a0", quest = "|cffffd100", owned = "|cff66ccff" }
    local hidden = 0
    for _ in pairs(R.GearHidden()) do hidden = hidden + 1 end
    local n = 0
    local function nextRow() n = n + 1 return gearRows[n] end
    -- the list in groups, each under a short heading
    local counts = {}
    for _, p in ipairs(picks) do counts[p.kind] = (counts[p.kind] or 0) + 1 end
    local HEAD = {
        owned = function() return "Put these on", "you own them" end,
        buy   = function() return "Buy now", format("%s of %s", coin(planned) ~= "" and coin(planned) or "0", coin(budget) ~= "" and coin(budget) or "0g") end,
        quest = function() return "From quests in your log", "" end,
        save  = function() return "Save up for", "" end,
        later = function() return "Later levels", "" end,
    }
    -- each group folds up under its heading (click it); the "save up" and "later" groups start folded, since they're
    -- the far-off pieces
    local FOLD_DEFAULT = { save = true, later = true }
    local function isFolded(kind)
        local f = db().gearFold and db().gearFold[kind]
        if f == nil then return FOLD_DEFAULT[kind] or false end
        return f
    end
    local lastKind, folded
    for _, p in ipairs(picks) do
        if n >= #gearRows - 1 then break end
        if p.kind ~= lastKind and HEAD[p.kind] then
            lastKind = p.kind
            local title, right = HEAD[p.kind]()
            local h = nextRow()
            local fk = p.kind
            folded = isFolded(fk)
            setRow(h, nil, (folded and "|cffa0a0a0+|r " or "|cffa0a0a0-|r ") .. (tagColor[p.kind] or GOLD) .. format("%s (%d)", title, counts[p.kind] or 0) .. "|r", "", GREY .. right .. "|r",
                nil, folded and "Click to show these." or "Click to fold these away.")
            h.left:SetPoint("LEFT", h.icon, "LEFT", 0, 0)
            h.headerRow = true
            h.onClick = function()
                db().gearFold = db().gearFold or {}
                db().gearFold[fk] = not isFolded(fk)
                renderGear()
            end
        end
        if not folded then
        local it, key = p.item, p.key
        local alts = p.alts or {}
        local pinned = R.gearPins[key] == it.id
        local open = gearOpen[key]
        local prefix = #alts > 0 and (open and "|cffa0a0a0- |r" or "|cffa0a0a0+ |r") or "   "
        local hint = (#alts > 0 and (open and "Click: hide the alternatives." or format("Click: the next %d best for this slot.", math.min(#alts, 2))) or "No other upgrades for this slot.")
            .. (pinned and "  Right-click: let QuestRoute choose again." or "  Right-click: hide this item from the list.")
        local row = nextRow()
        if p.kind == "owned" then
            hint = (it.owned == "bank" and "You have this in your bank (as of your last visit): put it on, no need to buy. " or
                    "You have this in your bags: put it on, no need to buy. ") .. hint
        end
        if p.kind == "quest" then
            prefix, hint = "   ", p.notTaken
                and format("Reward of \"%s\", a quest the route has you pick up here: no need to buy this slot.", p.quest or "?")
                or format("Reward%s from your quest \"%s\": no need to buy this slot.", p.choice and " (one of the choices)" or "", p.quest or "?")
        end
        fillGearRow(row, it, p.value or it.gain or 0, p.kind, tagColor[p.kind], p.hitAfter,
            prefix .. (pinned and "|cff66ccff*|r " or ""), hint)
        if p.kind == "quest" then row.right:SetText("|cffffd100quest|r") end
        if p.kind == "owned" then row.right:SetText(it.owned == "bank" and "|cff66ccffbank|r" or "|cff66ccffbags|r") end
        row.onClick = function(_, button)
            if button == "RightButton" then
                if pinned then R.GearUnpin(key) else R.GearHide(it.id) end
            else
                gearOpen[key] = not gearOpen[key] or nil
                renderGear()
            end
        end
        if open then
            -- what's left to spend if this slot's pick were swapped for an alternative
            local room = budget - planned + (p.kind == "buy" and it.cost or 0)
            for ai_i, a in ipairs(alts) do
                if n >= #gearRows or ai_i > 2 then break end      -- the top three for the slot: the pick and two more
                local ar = nextRow()
                local ai = a.item
                fillGearRow(ar, ai, a.value, "alt", ai.cost <= room and "|cff33ff33" or "|cffff7777", nil, "      |cffa0a0a0or|r ",
                    "Click: use this one for the slot instead (the rest of the plan adjusts).")
                ar.onClick = function(_, button)
                    if button == "LeftButton" then gearOpen[key] = nil R.GearPin(key, ai.id) end
                end
            end
        end
        end
    end
    gearFoot:SetText(GREY .. "Click a heading to fold it  -  Click an item: the next best for its slot  -  Right-click: hide  -  Hover: why"
        .. (hidden > 0 and format("\n%d hidden: /qroute gear unhide", hidden) or "")
        .. ((counts.buy or 0) > 0 and "\nThe Buy now items open as a shopping list at the auction house." or "") .. "|r")
    local last = lastShown(gearRows, gearHead)
    gearFoot:ClearAllPoints()
    gearFoot:SetPoint("TOPLEFT", last, "BOTTOMLEFT", 0, -8)
    gearFoot:SetPoint("RIGHT", GP, "RIGHT", 0, 0)
    rescan:ClearAllPoints()
    rescan:SetPoint("TOPRIGHT", GP, "TOPRIGHT", 0, 0)
    if not budgetBox:HasFocus() then budgetText() end
    fitPanel(390 * (db().textScale or 1), gearFoot)
end

-- -------------------------------------------------------------- Bags tab ---
local BP = pages.bags
local bagHead = BP:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
bagHead:SetPoint("TOPLEFT") bagHead:SetPoint("RIGHT") bagHead:SetJustifyH("LEFT")
local bagRows = makeRows(BP, 14, bagHead, 6)
local bagFoot = BP:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
bagFoot:SetJustifyH("LEFT")
bagFoot:SetWordWrap(true)
bagFoot:SetText("Hover an item to see it and where it is. Nothing is deleted or sold for you.")
local ACTION = { delete = "|cffff5555Delete|r", vendor = "|cffffd100Vendor|r", ah = "|cff33ff33Sell on AH|r" }

local function renderBags()
    hideRows(bagRows)
    local list, free, total = R.BagCleanup()
    bagCount, bagAt = #list, GetTime()
    local vend = 0
    for _, e in ipairs(list) do if e.action == "vendor" then vend = vend + (e.value or 0) end end
    bagHead:SetText(format("%d of %d slots free  -  %d items to clear%s", free, total, #list,
        vend > 0 and ("  -  vendor value " .. money(vend)) or ""))
    for i, e in ipairs(list) do
        if i > #bagRows then break end
        local r = bagRows[i]
        setRow(r, e.icon, (e.link or "?") .. (e.count > 1 and (" x" .. e.count) or ""), GREY .. e.why .. "|r",
            ACTION[e.action] .. (e.value and e.value > 0 and ("  " .. money(e.value)) or ""), e.link,
            format("Bag %d, slot %d", e.bag + 1, e.slot))
        r.bag, r.slot = e.bag, e.slot
    end
    if #list == 0 then bagHead:SetText(bagHead:GetText() .. "\n" .. WHITE .. "Nothing to clear - your bags are tidy.|r") end
    bagFoot:ClearAllPoints()
    bagFoot:SetPoint("TOPLEFT", lastShown(bagRows, bagHead), "BOTTOMLEFT", 0, -8)
    bagFoot:SetPoint("RIGHT", BP, "RIGHT", 0, 0)
    fitPanel(390 * (db().textScale or 1), bagFoot)
end


-- ------------------------------------------------------------- Stats tab ---
-- this session: XP gained, per hour, and time to the next level. Kept through /reload (and a quick relog): it picks up
-- where it left off when the last save was under 10 minutes ago, else a new session starts. A log of recent XP gains
-- (6 hours, in the saved data) gives "the last hour" whatever the sessions did.
local session = { start = nil, xp = 0, lastXP = nil, lastMax = nil, lastLevel = nil }   -- start is a time() value
local SESSION_GAP, XPLOG_KEEP = 600, 6 * 3600
local function charDB() QuestRouteCharDB = QuestRouteCharDB or {} return QuestRouteCharDB end
local function saveSession()
    if not session.start then return end
    local d, rs = charDB(), R.session or {}
    d.sess = { start = session.start, xp = session.xp, seen = time(), xpNow = session.lastXP, level = session.lastLevel,
               turnins = rs.turnins, questXP = rs.questXP, levels = rs.levels,
               gold = session.gold or 0, net = session.net or 0, moneyNow = session.lastMoney }
end
local function logXP(g)
    if not (g and g > 0) then return end
    local d, now = charDB(), time()
    local log = d.xpLog
    if type(log) ~= "table" then log = {} d.xpLog = log end
    local last = log[#log]
    if last and now - last.t <= 20 then last.xp = last.xp + g else log[#log + 1] = { t = now, xp = g } end
    while log[1] and log[1].t < now - XPLOG_KEEP do table.remove(log, 1) end
end
local function logGold(g)
    if not (g and g > 0) then return end
    local d, now = charDB(), time()
    local log = d.goldLog
    if type(log) ~= "table" then log = {} d.goldLog = log end
    local last = log[#log]
    if last and now - last.t <= 20 then last.g = last.g + g else log[#log + 1] = { t = now, g = g } end
    while log[1] and log[1].t < now - XPLOG_KEEP do table.remove(log, 1) end
end
-- gold earned (copper) in the last `secs` seconds: money that came in, not counting what you spent
function R.GoldSince(secs)
    local log, now, sum = charDB().goldLog, time(), 0
    if type(log) ~= "table" then return 0 end
    for _, e in ipairs(log) do if e.t >= now - secs then sum = sum + e.g end end
    return sum
end
local function trackMoney()
    local m = GetMoney and GetMoney()
    if not (m and session.start) then return end
    if session.lastMoney then
        local d = m - session.lastMoney
        if d ~= 0 then
            session.net = (session.net or 0) + d
            if d > 0 then session.gold = (session.gold or 0) + d logGold(d) end
        end
    end
    session.lastMoney = m
    saveSession()
end
-- XP gained in the last `secs` seconds (from the saved log)
function R.XPSince(secs)
    local log, now, sum = charDB().xpLog, time(), 0
    if type(log) ~= "table" then return 0 end
    for _, e in ipairs(log) do if e.t >= now - secs then sum = sum + e.xp end end
    return sum
end
local function trackXP()
    local cur, mx, lvl = UnitXP("player") or 0, UnitXPMax("player") or 0, UnitLevel("player")
    if not session.start then
        local sv, now = charDB().sess, time()
        if sv and sv.start and sv.seen and now >= sv.seen and now - sv.seen <= SESSION_GAP then
            session.start, session.xp = sv.start, sv.xp or 0
            session.gold, session.net, session.lastMoney = sv.gold or 0, sv.net or 0, sv.moneyNow
            if R.session then R.session.turnins, R.session.questXP, R.session.levels = sv.turnins or 0, sv.questXP or 0, sv.levels or 0 end
            -- XP earned between the last save and now (a relog)
            if sv.level == lvl and sv.xpNow and cur > sv.xpNow then session.xp = session.xp + (cur - sv.xpNow) logXP(cur - sv.xpNow) end
        else
            session.start, session.xp = now, 0
        end
        session.lastXP, session.lastMax, session.lastLevel = cur, mx, lvl
        if not session.lastMoney then session.lastMoney = GetMoney and GetMoney() end
        saveSession()
        trackMoney()
        return
    end
    local g
    if lvl > session.lastLevel then g = (session.lastMax - session.lastXP) + cur
    else g = max(0, cur - session.lastXP) end
    session.xp = session.xp + g
    logXP(g)
    session.lastXP, session.lastMax, session.lastLevel = cur, mx, lvl
    saveSession()
end

-- ---------------------------------------------------------- Dungeons tab ---
local DP = pages.dungeons
local dungHead = DP:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
dungHead:SetPoint("TOPLEFT") dungHead:SetPoint("RIGHT") dungHead:SetJustifyH("LEFT") dungHead:SetWordWrap(true)
local dungRows = makeRows(DP, 22, dungHead, 6)
local dungFoot = DP:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
dungFoot:SetJustifyH("LEFT") dungFoot:SetWordWrap(true)
local dungOpen = {}
local renderDungeons

renderDungeons = function()
    hideRows(dungRows)
    local plan, why = R.DungeonPlan()
    if not plan then
        dungHead:SetText(why or "")
    else
        dungHead:SetText(format("Dungeons for level %d, best first: quest XP (share of a level) and upgrades that drop.%s",
            UnitLevel("player"), #plan == 0 and ("\n" .. WHITE .. "Nothing in reach worth a run right now.|r") or ""))
    end
    local n = 0
    local function row() n = n + 1 return dungRows[n] end
    local shownSoon = false
    for _, e in ipairs(plan or {}) do
        if n >= #dungRows - 1 then break end
        local r = row()
        local open = dungOpen[e.name]
        local open_n = #e.quests - (e.locked or 0)
        local q = open_n > 0 and format("%d quest%s, %s%% of a level", open_n, open_n > 1 and "s" or "", floor(e.xpPct + 0.5)) or "no quests to pick up now"
        if (e.locked or 0) > 0 then q = q .. format("  |cff66ccff+%d via chain|r", e.locked) end
        local g = e.upgrades > 0 and format("|cff33ff33%d upgrade%s|r (best +%.1f%%)", e.upgrades, e.upgrades > 1 and "s" or "", e.best) or "no upgrades"
        if e.soon and not shownSoon then
            shownSoon = true
            local h = r
            setRow(h, nil, GREY .. "Soon (a few levels to go)|r", "", "")
            r = row()
            if not r then break end
        end
        setRow(r, nil, (open and "|cffa0a0a0- |r" or "|cffa0a0a0+ |r") .. (e.soon and GREY or WHITE) .. e.name .. "|r " .. GREY .. e.lo .. "-" .. e.hi .. "|r",
            e.soon and format("%sfrom level %d|r", GREY, e.lo) or q, e.soon and "" or g, nil, "Click: the quests to grab and the upgrades that drop")
        r.tip = e.name
        r.onClick = function(_, button) if button == "LeftButton" then dungOpen[e.name] = not dungOpen[e.name] or nil renderDungeons() end end
        if open then
            for _, qq in ipairs(e.quests) do
                if n >= #dungRows then break end
                local qr = row()
                local status = qq.have and "|cff33ff33in your log|r" or (qq.requires > UnitLevel("player") and format("|cffff7777at %d|r", qq.requires) or "|cffffd100pick up|r")
                local extra = qq.pickup and ("Pick up: " .. qq.pickup) or nil
                if qq.chain then
                    -- behind an earlier quest in its chain: say which, and where it starts (the Dungeon Journal has the rest)
                    status = "|cff66ccffchain|r"
                    extra = format("Chain quest: finish \"%s\" first%s. The Dungeon Journal has the full chain.", qq.chain.name or "an earlier quest",
                        qq.chain.start and (" (starts at " .. qq.chain.start .. ")") or "")
                end
                setRow(qr, nil, "      " .. GOLD .. "Quest:|r " .. (qq.name or "?"), qq.chain and (GREY .. "not counted yet|r") or format("%s XP", R.KXP(qq.xp)), status, nil, extra)
                qr.tip = qq.name
            end
            for i, l in ipairs(e.loot) do
                if i > 4 or n >= #dungRows then break end
                local lr = row()
                local _, link, _, _, _, _, _, _, _, icon = ((C_Item and C_Item.GetItemInfo) or GetItemInfo)("item:" .. l.id)
                setRow(lr, icon, "      " .. (link or l.name or "?"), format("|cff33ff33+%.1f%%|r", l.pct), GREY .. R.Short(l.boss or "", 18) .. "|r",
                    link, "Drops from " .. (l.boss or "?"))
            end
        end
    end
    -- elite and group quests the route holds back (folded by default; click the header)
    local gq = R.GroupQuests and R.GroupQuests() or {}
    if #gq > 0 and n < #dungRows then
        local open = db().groupOpen
        local hr = row()
        setRow(hr, nil, (open and "|cffa0a0a0- |r" or "|cffa0a0a0+ |r") .. "|cffff9955Needs a group|r " .. GREY .. "(" .. #gq .. ")|r",
            "", "", nil, "Elite or group quests the route holds back or ranks low. Click to open or fold.")
        hr.onClick = function(_, button) if button == "LeftButton" then db().groupOpen = not db().groupOpen or nil renderDungeons() end end
        if open then
            for _, e in ipairs(gq) do
                if n >= #dungRows then break end
                local gr = row()
                local tag = e.verdict == "group" and "|cffff5555group|r" or "|cffffaa33risky solo|r"
                setRow(gr, nil, "      " .. (e.have and WHITE or GREY) .. (e.name or "?") .. "|r", e.zone and (GREY .. e.zone .. "|r") or "", tag, nil,
                    (e.why or "Elite or group quest") .. (e.have and "" or ". Not in your log yet.")
                    .. ((R.GroupBundle and R.GroupBundle(e) or "") ~= "" and ("\n" .. R.GroupBundle(e)) or ""))
                gr.tip = e.name
            end
        end
    end
    dungFoot:SetText("From the Dungeon Journal addon (quests, bosses, loot) and your quest log. Upgrades are scored like the "
        .. "Gear tab; a drop isn't certain, so they count half toward the order.")
    dungFoot:ClearAllPoints()
    dungFoot:SetPoint("TOPLEFT", lastShown(dungRows, dungHead), "BOTTOMLEFT", 0, -8)
    dungFoot:SetPoint("RIGHT", DP, "RIGHT", 0, 0)
    fitPanel(420 * (db().textScale or 1), dungFoot)
end

local SP = pages.stats
-- the Stats tab: foldable sections with a colored bar, and two-column rows (what on the left, the number on the right)
local SECTION_COLOR = { session = { 0.4, 0.8, 1 }, time = { 1, 0.7, 0.3 }, stats = { 0.6, 0.9, 0.5 }, fight = { 1, 0.45, 0.45 } }
local statRows = {}
local function statRow(i)
    local r = statRows[i]
    if r then return r end
    r = CreateFrame("Button", nil, SP)
    r:SetHeight(16)
    r.bg = r:CreateTexture(nil, "BACKGROUND") r.bg:SetAllPoints()
    r.left = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.left:SetJustifyH("LEFT") r.left:SetWordWrap(true)
    r.right = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.right:SetJustifyH("RIGHT")
    r:RegisterForClicks("LeftButtonUp")
    r:SetScript("OnClick", function(self)
        if not self.key then return end
        local f = db().statsFold or {}
        db().statsFold = f
        local now = f[self.key]
        if now == nil then now = (self.key == "time") end
        f[self.key] = not now
        if R.RenderTab then R.RenderTab() end
    end)
    r:SetScript("OnEnter", function(self)
        if not self.tip then return end
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:SetText(self.tip, 1, 1, 1, 1, true)
        GameTooltip:Show()
    end)
    r:SetScript("OnLeave", function() GameTooltip:Hide() end)
    statRows[i] = r
    return r
end

local function renderStats()
    local rows = {}            -- { kind = "head"/"kv"/"text", ... }
    local saved, cur = db().statsFold or {}, nil
    local DEFAULT_FOLD = { time = true }           -- interesting, not essential: folded until you open it
    local folded = setmetatable({}, { __index = function(_, k) if saved[k] == nil then return DEFAULT_FOLD[k] end return saved[k] end })
    local function head(key, title)
        cur = key
        rows[#rows + 1] = { kind = "head", key = key, title = title }
    end
    local function kv(label, value, tip)
        if folded[cur] then return end
        rows[#rows + 1] = { kind = "kv", label = label, value = value, tip = tip }
    end
    local function text(s, tip)
        if folded[cur] then return end
        rows[#rows + 1] = { kind = "text", text = s, tip = tip }
    end

    -- this session
    head("session", "This session")
    local hours = session.start and (time() - session.start) / 3600 or 0
    local rate = hours > 0.02 and session.xp / hours or nil
    kv("XP gained", kxp(session.xp) .. (rate and format("  %s(%s/h)|r", GREY, kxp(rate)) or ""))
    local h1 = R.XPSince(3600)
    if h1 > 0 then kv("Last hour / 15 min", format("%s / %s", kxp(h1), kxp(R.XPSince(900)))) end
    do
        local earned = session.gold or 0
        local gh = R.GoldSince(3600)
        if earned > 0 or gh > 0 then
            kv("Gold earned", (money(earned) ~= "" and money(earned) or "0")
                .. (hours > 0.02 and earned > 0 and format("  %s(%s/h)|r", GREY, money(earned / hours)) or ""))
        end
    end
    local ss = R.session
    if ss and (ss.turnins > 0 or ss.levels > 0) then
        kv("Quests handed in", format("%d  %s(%s XP)|r", ss.turnins, GREY, kxp(ss.questXP)))
        if ss.levels > 0 then kv("Levels gained", tostring(ss.levels)) end
    end
    local left = (UnitXPMax("player") or 0) - (UnitXP("player") or 0)
    local mins = rate and rate > 0 and floor(left / rate * 60 + 0.5) or nil
    kv("Next level", mins and (mins >= 90 and format("~%.1f h", mins / 60) or format("~%d min", mins)) or (GREY .. "play a bit longer|r"),
       "At this session's pace")
    local pace = R.XPPace and R.XPPace()
    if pace then
        local lvl = UnitLevel("player")
        local function hrs(h) return h and (h < 1 and format("%dm", floor(h * 60 + 0.5)) or format("%.1fh", h)) end
        kv("Usual pace", kxp(pace) .. " XP/h", "XP per hour of play, AFK time left out")
        for _, t in ipairs({ math.ceil((lvl + 1) / 5) * 5, 60 }) do
            if t > lvl and t <= 60 then
                local h = hrs(R.HoursTo(t))
                if h then kv("Level " .. t, "~" .. h) end
                if t == 60 then break end
            end
        end
    else
        kv("Usual pace", GREY .. "after ~10 min of play|r")
    end
    local rested = GetXPExhaustion and GetXPExhaustion() or 0
    kv("Rested XP", rested > 0 and kxp(rested) or (GREY .. "none|r"), "Kills give double XP while it lasts")

    -- where your time goes
    if R.TimeLines then
        local parts, advice = R.TimeLines()
        head("time", "Where your time goes")
        if parts then
            text(parts)
            if advice then text("|cffffaa33" .. advice .. "|r") end
        else
            text(GREY .. "After about 10 minutes of play|r")
        end
    end

    -- what a stat point gives
    head("stats", "Stats")
    local v = R.StatValues and R.StatValues() or {}
    local names = { manaPerInt = "Mana per Intellect", hpPerSta = "Health per Stamina", apPerStr = "Attack power per Strength",
                    critPerAgi = "Crit per Agility", spellCritPerInt = "Spell crit per Intellect" }
    for _, k in ipairs({ "hpPerSta", "manaPerInt", "apPerStr", "critPerAgi", "spellCritPerInt" }) do
        local e = v[k]
        if e then
            local val = (k == "critPerAgi" or k == "spellCritPerInt") and format("1%% per %.1f", 1 / e[1]) or format("%.1f", e[1])
            local src = e[2] == "Classic" and "Classic default (not measured yet)"
                or e[2] == "game" and "from the game"
                or format("%s, %d samples", e[2] == "ManaLog" and "from your combat logs" or "measured when your gear changed", e[3])
            kv(names[k], val .. (e[2] == "Classic" and (DIM .. " *|r") or ""),
               "What one more point gives. " .. src .. ". Base health and mana from your level aren't counted.")
        end
    end
    if R.HitNow then
        local cap, src = R.HitCap()
        local h = R.HitNow()
        kv("Hit chance", format("%s%.0f%%|r / %.1f%%", h >= cap and "|cff33ff33" or "|cffffaa33", h, cap),
           "Hit you have, out of what you need to stop missing (" .. tostring(src) .. ")")
        local skill, maxSkill, sName = R.WeaponSkill()
        if skill and maxSkill then
            local adv = R.SkillAdvice()
            kv(sName .. " skill", format("%d / %d", skill, maxSkill), adv)
            if adv then text("|cffffaa33" .. adv .. "|r") end
        end
    end

    -- draw
    local prev, wd, shade = nil, 0, 0
    for i, e in ipairs(rows) do
        local r = statRow(i)
        r:ClearAllPoints()
        r:SetPoint("LEFT", SP, "LEFT", 0, 0) r:SetPoint("RIGHT", SP, "RIGHT", 0, 0)
        if prev then r:SetPoint("TOP", prev, "BOTTOM", 0, e.kind == "head" and -6 or 0) else r:SetPoint("TOP", SP, "TOP", 0, 0) end
        r.left:ClearAllPoints() r.right:ClearAllPoints()
        r.key, r.tip = nil, e.tip
        if e.kind == "head" then
            local c = SECTION_COLOR[e.key] or { 1, 0.82, 0 }
            r.bg:SetColorTexture(c[1], c[2], c[3], 0.15) r.bg:Show()
            r:SetHeight(18)
            r.left:SetPoint("LEFT", 4, 0)
            r.left:SetFontObject("GameFontNormalSmall")
            r.left:SetText(format("%s %s", folded[e.key] and "+" or "-", e.title))
            r.left:SetTextColor(c[1], c[2], c[3])
            r.right:SetText("")
            r.key = e.key
            shade = 0
        elseif e.kind == "kv" then
            shade = shade + 1
            r.bg:SetColorTexture(1, 1, 1, 0.04) r.bg:SetShown(shade % 2 == 0)
            r:SetHeight(15)
            r.left:SetFontObject("GameFontHighlightSmall") r.left:SetTextColor(0.85, 0.85, 0.85)
            r.left:SetPoint("LEFT", 8, 0) r.left:SetPoint("RIGHT", r.right, "LEFT", -6, 0)
            r.right:SetPoint("RIGHT", -4, 0)
            r.left:SetText(e.label) r.right:SetText(WHITE .. e.value .. "|r")
            local lw = (r.left.GetUnboundedStringWidth and r.left:GetUnboundedStringWidth()) or 0
            local rw = (r.right.GetUnboundedStringWidth and r.right:GetUnboundedStringWidth()) or 0
            wd = max(wd, lw + rw + 30)
        else
            r.bg:Hide()
            r.left:SetFontObject("GameFontHighlightSmall") r.left:SetTextColor(1, 1, 1)
            r.left:SetPoint("LEFT", 8, 0) r.left:SetPoint("RIGHT", -4, 0)
            r.left:SetText(e.text) r.right:SetText("")
            local h = r.left:GetStringHeight() or 12
            r:SetHeight(max(15, h + 3))
        end
        r:Show()
        prev = r
    end
    for i = #rows + 1, #statRows do statRows[i]:Hide() end
    fitPanel(max(wd, 260) + PAD * 2, prev, 260, 340)
end

-- --------------------------------------------------------------- zone planner ---
-- A window of its own (not another tab): every zone with quests left for you, its quest levels and the level it
-- suits best, what it's worth and how far it is. /qroute zones, or "All zones" on the Route tab. Escape closes it.
local ZW
local ZW_ROWS = 16
local ZW_REC = 78                      -- room for the recommendation box above the table
local ZCOLS = { { "Zone", 150, "LEFT" }, { "Quests", 62, "RIGHT" }, { "XP", 52, "RIGHT" }, { "Levels", 62, "RIGHT" },
                { "Best at", 52, "RIGHT" }, { "Trip", 70, "RIGHT" }, { "XP/min", 56, "RIGHT" } }
local J                                -- the journal window (pages: zones, dungeons, stats, cleanup)
local buildJournal
local function buildZoneWindow()
    ZW = CreateFrame("Frame", nil, J)
    ZW:SetPoint("TOPLEFT", J, "TOPLEFT", 0, -40) ZW:SetPoint("RIGHT", J, "RIGHT", 0, 0)
    ZW:SetHeight(10)
    ZW.title = ZW:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    ZW.title:SetPoint("TOPLEFT", 14, -12)
    ZW.title:SetText("Zone planner")
    ZW.sub = ZW:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    ZW.sub:SetPoint("TOPLEFT", ZW.title, "BOTTOMLEFT", 0, -3)
    ZW.sub:SetText("XP per minute includes travel. Grey and dungeon quests aren't counted. Click a column to sort.")
    local cl = CreateFrame("Button", nil, ZW)
    cl:SetSize(160, 16)
    cl:SetPoint("TOPRIGHT", -34, -14)
    cl.text = cl:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    cl.text:SetAllPoints() cl.text:SetJustifyH("RIGHT")
    cl.text:SetText("|cff66ccffQuest log cleanup >|r")
    cl:SetScript("OnClick", function() if R.ShowJournal then R.ShowJournal("cleanup", true) end end)
    -- column headers
    local x = 14
    ZW.heads = {}
    for i, c in ipairs(ZCOLS) do
        -- click a column heading to sort by it; click again to turn the order around
        local hb = CreateFrame("Button", nil, ZW)
        hb:SetSize(c[2], 14)
        hb:SetPoint("TOPLEFT", ZW, "TOPLEFT", x, -50 - ZW_REC)
        local fs = hb:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        fs:SetAllPoints() fs:SetJustifyH(c[3])
        fs:SetText(c[1])
        local hl = hb:CreateTexture(nil, "HIGHLIGHT") hl:SetAllPoints() hl:SetColorTexture(1, 1, 1, 0.08)
        hb:SetScript("OnClick", function()
            local st = db().zwSort
            if st and st[1] == i then st[2] = not st[2] else db().zwSort = { i, i == 1 or i == 4 or i == 5 or i == 6 } end
            R.RenderZoneWindow()
        end)
        hb.fs = fs
        ZW.heads[i] = hb
        x = x + c[2] + 8
    end
    -- recommendations: up to three zones to go to (or stay in), with the reason, above the full table
    ZW.rec = CreateFrame("Frame", nil, ZW)
    ZW.rec:SetPoint("TOPLEFT", ZW, "TOPLEFT", 8, -44) ZW.rec:SetPoint("RIGHT", ZW, "RIGHT", -8, 0)
    ZW.rec:SetHeight(ZW_REC - 6)
    ZW.rec.bg = ZW.rec:CreateTexture(nil, "BACKGROUND") ZW.rec.bg:SetAllPoints() ZW.rec.bg:SetColorTexture(0.4, 0.8, 1, 0.08)
    ZW.rec.title = ZW.rec:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    ZW.rec.title:SetPoint("TOPLEFT", 6, -4) ZW.rec.title:SetText("|cff66ccffRecommended|r")
    ZW.rec.lines = {}
    for i = 1, 3 do
        local fs = ZW.rec:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        fs:SetPoint("TOPLEFT", ZW.rec, "TOPLEFT", 10, -4 - i * 16) fs:SetPoint("RIGHT", ZW.rec, "RIGHT", -6, 0)
        fs:SetJustifyH("LEFT") fs:SetWordWrap(false)
        ZW.rec.lines[i] = fs
    end
    ZW.rows = {}
    for r = 1, ZW_ROWS do
        local row = CreateFrame("Frame", nil, ZW)
        row:SetHeight(17)
        row:SetPoint("TOPLEFT", ZW, "TOPLEFT", 8, -68 - ZW_REC - (r - 1) * 17)
        row:SetPoint("RIGHT", ZW, "RIGHT", -8, 0)
        row.bg = row:CreateTexture(nil, "BACKGROUND") row.bg:SetAllPoints()
        row.bg:SetColorTexture(1, 1, 1, r % 2 == 0 and 0.04 or 0)
        row.cells = {}
        local cx = 6
        for i, c in ipairs(ZCOLS) do
            local fs = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            fs:SetWidth(c[2]) fs:SetJustifyH(c[3]) fs:SetWordWrap(false)
            fs:SetPoint("LEFT", row, "LEFT", cx, 0)
            row.cells[i] = fs
            cx = cx + c[2] + 8
        end
        row:EnableMouse(true)
        row:SetScript("OnEnter", function(self)
            if not self.tip then return end
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            for i, l in ipairs(self.tip) do if i == 1 then GameTooltip:SetText(l) else GameTooltip:AddLine(l, 1, 1, 1, true) end end
            GameTooltip:Show()
        end)
        row:SetScript("OnLeave", function() GameTooltip:Hide() end)
        row:SetScript("OnMouseUp", function(self)
            if self.heading then db().zwSmall = not db().zwSmall R.RenderZoneWindow() end
        end)
        row.hl = row:CreateTexture(nil, "HIGHLIGHT") row.hl:SetAllPoints() row.hl:SetColorTexture(1, 1, 1, 0.07)
        ZW.rows[r] = row
    end
    ZW.foot = ZW:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    ZW.foot:SetJustifyH("LEFT")
    ZW:Hide()
end

local function lvColor(l, me)
    if not l then return GREY end
    local d = l - me
    if d >= 4 then return "|cffff4040" elseif d >= 2 then return "|cffff9933" elseif d >= -2 then return "|cffffff00" end
    if d >= -(R.FIT_BELOW or 5) then return "|cff33ff33" end
    return GREY
end

function R.RenderZoneWindow()
    if not (ZW and ZW:IsVisible()) then return end
    local me = UnitLevel("player")
    local hereId = R.zoneHere and R.zoneHere.id
    local stayMin = R.ZONE_STAY_MIN or 8
    local here, big, small = nil, {}, {}
    for _, Z in pairs(R.zoneTable or {}) do
        if Z.n and Z.n > 0 and (not Z.city or Z.id == hereId) then        -- (capital cities aren't places to quest)
            if Z.id == hereId then here = Z
            elseif Z.n + (Z.chainQ or 0) >= stayMin then big[#big + 1] = Z
            else small[#small + 1] = Z end
        end
    end
    -- the order: your choice of column (ascending or descending), else XP per minute, best first
    local st = db().zwSort or { 7, false }
    local KEY = {
        function(Z) return R.ZoneName(Z.id) end,
        function(Z) return Z.n + (Z.chainQ or 0) end,
        function(Z) return Z.xp or 0 end,
        function(Z) return Z.lvMin or 99 end,
        function(Z) return Z.lvMid or 99 end,
        function(Z) return Z.travel or 0 end,
        function(Z) return Z.rate or 0 end,
    }
    local kf, asc = KEY[st[1]] or KEY[7], st[2]
    local byRate = function(a, b)
        local x, y = kf(a), kf(b)
        if x == y then return (a.rate or 0) > (b.rate or 0) end
        if asc then return x < y end
        return x > y
    end
    table.sort(big, byRate) table.sort(small, byRate)
    for i, hb in ipairs(ZW.heads) do
        hb.fs:SetText(ZCOLS[i][1] .. (st[1] == i and (asc and " ^" or " v") or ""))
        hb.fs:SetTextColor(st[1] == i and 1 or 1, st[1] == i and 1 or 0.82, st[1] == i and 1 or 0)
    end
    -- recommendations: zones worth a trip whose quests suit you now (their "best at" level near yours), by XP per
    -- minute; the zone you're in first when it still pays as well as the best of them
    do
        local me = UnitLevel("player")
        local function fit(Z)
            local d = Z.lvMid and (Z.lvMid - me) or 0
            if d >= -2 and d <= 3 then return 1 elseif d >= -4 and d <= 5 then return 0.7 end
            return 0.4
        end
        local cands = {}
        for _, Z in ipairs(big) do cands[#cands + 1] = { Z = Z, v = (Z.rate or 0) * fit(Z) } end
        table.sort(cands, function(a, b) return a.v > b.v end)
        local recs = {}
        local hereGood = here and here.n + (here.chainQ or 0) >= 3 and cands[1] and (here.rate or 0) >= cands[1].v * 0.8
        if hereGood then recs[#recs + 1] = { Z = here, why = "you're here and it still pays: finish it first" } end
        for _, c in ipairs(cands) do
            if #recs >= 3 then break end
            local Z = c.Z
            local why = {}
            if R.zoneMove == Z or R.zoneBetter == Z then why[#why + 1] = "the route's pick"
            elseif R.zoneAway == Z then why[#why + 1] = "the route's pick across the sea" end
            if Z.lvMid then why[#why + 1] = format("quests suit level %d", Z.lvMid) end
            local lv = (UnitXPMax("player") or 0) > 0 and (Z.xp or 0) / UnitXPMax("player") or 0
            if lv >= 0.5 then why[#why + 1] = format("%.1f levels of XP", lv) end
            recs[#recs + 1] = { Z = Z, why = table.concat(why, ", ") }
        end
        for i = 1, 3 do
            local e = recs[i]
            if e then
                local Z = e.Z
                local trip = Z.id == hereId and "here" or format("%d min%s", floor((Z.travel or 0) / 60 + 0.5),
                    Z.how == "fly" and " by air" or Z.how == "boat" and " by boat" or "")
                ZW.rec.lines[i]:SetText(format("%s%d.|r %s%s|r  %s%d quests, ~%s, %s|r  %s%s|r", GREY, i, i == 1 and GOLD or WHITE,
                    R.ZoneName(Z.id), GREY, Z.n + (Z.chainQ or 0), rk(Z.xp or 0), trip, DIM, e.why))
            else
                ZW.rec.lines[i]:SetText(i == 1 and (GREY .. "Nothing stands out yet: play a bit or check the table|r") or "")
            end
        end
    end
    -- rows: the zone you're in, the zones worth a trip, then the small ones under a heading you can open
    local list = {}
    if here then list[#list + 1] = here end
    for _, Z in ipairs(big) do list[#list + 1] = Z end
    if #small > 0 then
        list[#list + 1] = { heading = format("%s %d small zones (under %d quests: not worth a trip on their own)",
            db().zwSmall and "-" or "+", #small, stayMin) }
        if db().zwSmall then for _, Z in ipairs(small) do list[#list + 1] = Z end end
    end
    for r = 1, ZW_ROWS do
        local row, Z = ZW.rows[r], list[r]
        row.heading = Z and Z.heading and true or nil
        if Z and Z.heading then
            local c = row.cells
            c[1]:SetWidth(520)
            c[1]:SetText("|cff66ccff" .. Z.heading .. "|r")
            for i = 2, #c do c[i]:SetText("") end
            row.tip = { "Small zones", "Click to show or hide them" }
            row:Show()
        elseif Z then
            row.cells[1]:SetWidth(ZCOLS[1][2])
            local small = Z.id ~= hereId and Z.n + (Z.chainQ or 0) < stayMin
            local dq = 0
            for _ in pairs(Z.dungeonQ or {}) do dq = dq + 1 end
            local nameCol = (Z.id == hereId and GOLD) or (small and GREY) or WHITE
            local c = row.cells
            c[1]:SetText(nameCol .. short(R.ZoneName(Z.id), 24) .. "|r")
            c[2]:SetText(format("%d%s", Z.n, (Z.chainQ or 0) > 0 and format(" %s+%d|r", GREY, Z.chainQ) or ""))
            c[3]:SetText(rk(Z.xp or 0))
            c[4]:SetText(Z.lvMin and (Z.lvMin == Z.lvMax and (lvColor(Z.lvMin, me) .. Z.lvMin .. "|r")
                or format("%s%d|r-%s%d|r", lvColor(Z.lvMin, me), Z.lvMin, lvColor(Z.lvMax, me), Z.lvMax)) or (GREY .. "?|r"))
            c[5]:SetText(Z.lvMid and (lvColor(Z.lvMid, me) .. Z.lvMid .. "|r") or (GREY .. "?|r"))
            c[6]:SetText(Z.id == hereId and (GOLD .. "here|r") or format("%d min%s", floor((Z.travel or 0) / 60 + 0.5),
                Z.how == "fly" and " fly" or Z.how == "boat" and " boat" or Z.how and Z.how:find("hearth") and " hearth" or ""))
            c[7]:SetText(format("%.1fk", (Z.rate or 0) * 60 / 1000))
            local tip = { R.ZoneName(Z.id) }
            tip[#tip + 1] = format("%d quests you can take or have%s, ~%s XP", Z.n,
                (Z.chainQ or 0) > 0 and format(", +%d more later in their chains", Z.chainQ) or "", kxp(Z.xp or 0))
            if Z.lvMid then tip[#tip + 1] = format("Quest levels %d to %d; most suit level %d", Z.lvMin, Z.lvMax, Z.lvMid) end
            if dq > 0 then tip[#tip + 1] = format("+%d dungeon quests, not counted", dq) end
            if small then tip[#tip + 1] = format("Fewer than %d quests: not worth a trip on its own", stayMin) end
            if R.ZoneTag then local t = R.ZoneTag(Z) if t ~= "" then tip[#tip + 1] = t:gsub("^ %(", ""):gsub("%)$", "") end end
            if R.zoneAway == Z then tip[#tip + 1] = "The route's pick across the sea" end
            row.tip = tip
            row:Show()
        else
            row:Hide()
        end
    end
    local shown = min(ZW_ROWS, #list)
    ZW.foot:ClearAllPoints()
    ZW.foot:SetPoint("TOPLEFT", ZW, "TOPLEFT", 14, -72 - ZW_REC - shown * 17)
    ZW.foot:SetText(format("Levels: |cffff4040red|r 4+ above you, |cffff9933orange|r 2-3 above, |cffffff00yellow|r about your level, " ..
        "|cff33ff33green|r below. Best at = the level most of its quests suit.%s", ""))
    ZW.foot:SetWidth(570)
    ZW:SetHeight(72 + ZW_REC + shown * 17 + 34)
    J:SetHeight(40 + 72 + ZW_REC + shown * 17 + 40)
end

-- --------------------------------------------------------------- log cleanup ---
-- Quests you can drop, in a window of its own: safe ones first, then "your call", with the reason. Each has its own
-- Drop button (one click drops that one quest; nothing is dropped any other way). Quests worth keeping are counted
-- at the bottom; "show all" lists them too. /qroute cleanup, or "Log cleanup" in the zone planner.
local CW
local CW_ROWS = 20
local VCOLOR = { safe = "|cff33ff33", maybe = "|cffffd100", keep = "|cff808080" }
local VWORD = { safe = "safe", maybe = "your call", keep = "keep" }
local function buildCleanupWindow()
    CW = CreateFrame("Frame", nil, J)
    CW:SetPoint("TOPLEFT", J, "TOPLEFT", 0, -40) CW:SetPoint("RIGHT", J, "RIGHT", 0, 0)
    CW:SetHeight(10)
    CW.title = CW:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    CW.title:SetPoint("TOPLEFT", 14, -12)
    CW.title:SetText("Quest log cleanup")
    CW.sub = CW:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    CW.sub:SetPoint("TOPLEFT", CW.title, "BOTTOMLEFT", 0, -3)
    CW.all = CreateFrame("Button", nil, CW)
    CW.all:SetSize(80, 16)
    CW.all:SetPoint("TOPRIGHT", -34, -14)
    CW.all.text = CW.all:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    CW.all.text:SetAllPoints() CW.all.text:SetJustifyH("RIGHT")
    CW.all:SetScript("OnClick", function() db().cleanupAll = not db().cleanupAll R.RenderCleanup() end)
    CW.rows = {}
    for r = 1, CW_ROWS do
        local row = CreateFrame("Frame", nil, CW)
        row:SetHeight(18)
        row:SetPoint("TOPLEFT", CW, "TOPLEFT", 8, -50 - (r - 1) * 18)
        row:SetPoint("RIGHT", CW, "RIGHT", -8, 0)
        row.bg = row:CreateTexture(nil, "BACKGROUND") row.bg:SetAllPoints()
        row.bg:SetColorTexture(1, 1, 1, r % 2 == 0 and 0.04 or 0)
        row.verdict = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.verdict:SetWidth(64) row.verdict:SetJustifyH("LEFT") row.verdict:SetPoint("LEFT", 6, 0)
        row.name = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.name:SetWidth(200) row.name:SetJustifyH("LEFT") row.name:SetWordWrap(false) row.name:SetPoint("LEFT", row.verdict, "RIGHT", 4, 0)
        row.why = row:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        row.why:SetJustifyH("LEFT") row.why:SetWordWrap(false)
        row.why:SetPoint("LEFT", row.name, "RIGHT", 6, 0)
        row.drop = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
        row.drop:SetSize(52, 16)
        row.drop:SetPoint("RIGHT", row, "RIGHT", -2, 0)
        row.drop:SetText("Drop")
        row.drop:SetScript("OnClick", function(self)
            local id = self:GetParent().questId
            if not id then return end
            local ok, done = pcall(R.AbandonQuestById, id)
            if not (ok and done) then print("|cffffd100QuestRoute:|r couldn't drop that one from here: use your quest log's Abandon button") end
            if C_Timer and C_Timer.After then C_Timer.After(0.5, function() if R.RenderCleanup then R.RenderCleanup() end end) end
        end)
        row.why:SetPoint("RIGHT", row.drop, "LEFT", -6, 0)
        row:EnableMouse(true)
        row:SetScript("OnEnter", function(self)
            if not self.tip then return end
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            for i, l in ipairs(self.tip) do if i == 1 then GameTooltip:SetText(l) else GameTooltip:AddLine(l, 1, 1, 1, true) end end
            GameTooltip:Show()
        end)
        row:SetScript("OnLeave", function() GameTooltip:Hide() end)
        CW.rows[r] = row
    end
    CW.foot = CW:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    CW.foot:SetJustifyH("LEFT") CW.foot:SetWidth(570)
    CW:Hide()
end

function R.RenderCleanup()
    if not (CW and CW:IsVisible()) then return end
    local all = R.LogCleanup and R.LogCleanup() or {}
    local showAll = db().cleanupAll
    local list, kept, nSafe, nMaybe = {}, 0, 0, 0
    for _, e in ipairs(all) do
        if e.verdict == "keep" then kept = kept + 1 end
        if e.verdict == "safe" then nSafe = nSafe + 1 elseif e.verdict == "maybe" then nMaybe = nMaybe + 1 end
        if showAll or e.verdict ~= "keep" then list[#list + 1] = e end
    end
    local n = R.LogCount and R.LogCount() or #all
    CW.sub:SetText(format("%d/%d quests in your log:  %s%d safe to drop|r,  %s%d your call|r,  %s%d to keep|r", n, R.LOG_MAX or 40,
        VCOLOR.safe, nSafe, VCOLOR.maybe, nMaybe, GREY, kept))
    CW.all.text:SetText(showAll and "|cff66ccffhide kept|r" or "|cff66ccffshow all|r")
    for r = 1, CW_ROWS do
        local row, e = CW.rows[r], list[r]
        if e then
            row.questId = e.id
            row.verdict:SetText(VCOLOR[e.verdict] .. VWORD[e.verdict] .. "|r")
            row.name:SetText(format("%s[%d]|r %s", GREY, e.level, e.name))
            row.why:SetText(e.why)
            row.drop:SetShown(e.verdict ~= "keep")
            row.tip = { e.name, format("Level %d, %s", e.level, e.zone), e.why,
                        e.verdict ~= "keep" and "Drop: removes this one quest from your log (you can pick it up again later)." or nil }
            row:Show()
        else
            row.questId = nil
            row:Hide()
        end
    end
    local shown = min(CW_ROWS, #list)
    CW.foot:ClearAllPoints()
    CW.foot:SetPoint("TOPLEFT", CW, "TOPLEFT", 14, -54 - shown * 18)
    CW.foot:SetText(#list == 0 and "Nothing to drop: every quest in your log is worth keeping."
        or "Safe = grey, or green in a zone the route isn't sending you back to. Your call = done but far away, starts a chain, dungeon, or needs a group. Dropped quests can be picked up again.")
    CW:SetHeight(54 + shown * 18 + 40)
    J:SetHeight(40 + 54 + shown * 18 + 44)
end

-- ------------------------------------------------------------------ compare ---
-- Two items side by side: what each adds over what you wear (the Gear tab's score), stat by stat, price, and the
-- hit cap. /qroute compare, then shift-click the two items into the chat line.
local CMP
local CMP_ROWS = 16
local function buildCompare()
    CMP = CreateFrame("Frame", "QuestRouteCompare", UIParent, "BackdropTemplate")
    CMP:SetSize(460, 200)
    CMP:SetPoint("CENTER", 0, 80)
    CMP:SetFrameStrata("DIALOG")
    CMP:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
                      edgeSize = 14, insets = { left = 3, right = 3, top = 3, bottom = 3 } })
    CMP:SetBackdropColor(0.06, 0.06, 0.09, 0.98)
    CMP:SetBackdropBorderColor(BORDER[1], BORDER[2], BORDER[3], 1)
    CMP:EnableMouse(true) CMP:SetMovable(true) CMP:SetClampedToScreen(true)
    CMP:RegisterForDrag("LeftButton")
    CMP:SetScript("OnDragStart", CMP.StartMoving)
    CMP:SetScript("OnDragStop", CMP.StopMovingOrSizing)
    if UISpecialFrames then tinsert(UISpecialFrames, "QuestRouteCompare") end
    local close = CreateFrame("Button", nil, CMP, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", -2, -2)
    CMP.title = CMP:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    CMP.title:SetPoint("TOPLEFT", 14, -12) CMP.title:SetText("Compare")
    -- the two items: alt-click one in the Gear or Vendor/AH list, or drop one from your bags onto a slot
    CMP.slots = {}
    for i = 1, 2 do
        local b = CreateFrame("Button", nil, CMP)
        b:SetSize(110, 30)
        b:SetPoint("TOPLEFT", CMP, "TOPLEFT", 8 + 196 + (i - 1) * 114, -8)
        b.bg = b:CreateTexture(nil, "BACKGROUND") b.bg:SetAllPoints() b.bg:SetColorTexture(1, 1, 1, 0.06)
        b.text = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        b.text:SetPoint("TOPLEFT", 3, -3) b.text:SetPoint("BOTTOMRIGHT", -3, 3) b.text:SetJustifyH("CENTER")
        b.text:SetWordWrap(true)
        b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
        local function take(self)
            local kind, _, link = GetCursorInfo()
            if kind == "item" and link then
                ClearCursor()
                CMP.links[self.idx] = link
                R.ShowCompare()
            end
        end
        b:SetScript("OnReceiveDrag", take)
        b:SetScript("OnClick", function(self, button)
            if GetCursorInfo() then return take(self) end
            if button == "RightButton" then CMP.links[self.idx] = nil R.ShowCompare() end
        end)
        b:SetScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
            local l = CMP.links[self.idx]
            if l then GameTooltip:SetHyperlink(l) GameTooltip:AddLine("Right-click: clear", 0.4, 0.8, 1)
            else GameTooltip:SetText("Empty") GameTooltip:AddLine("Alt-click gear in your bags or in the Gear or Vendor/AH list, or drop one from your bags here.", 1, 1, 1, true) end
            GameTooltip:Show()
        end)
        b:SetScript("OnLeave", function() GameTooltip:Hide() end)
        b.idx = i
        CMP.slots[i] = b
    end
    CMP.links = {}
    local function cell(parent, w, just)
        local fs = parent:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        fs:SetWidth(w) fs:SetJustifyH(just) fs:SetWordWrap(false)
        return fs
    end
    CMP.rows = {}
    for r = 1, CMP_ROWS do
        local row = CreateFrame("Frame", nil, CMP)
        row:SetHeight(17)
        row:SetPoint("TOPLEFT", CMP, "TOPLEFT", 8, -44 - (r - 1) * 17)
        row:SetPoint("RIGHT", CMP, "RIGHT", -8, 0)
        row.bg = row:CreateTexture(nil, "BACKGROUND") row.bg:SetAllPoints()
        row.a = cell(row, 190, "LEFT") row.a:SetPoint("LEFT", 6, 0)
        row.b = cell(row, 110, "RIGHT") row.b:SetPoint("LEFT", row.a, "RIGHT", 4, 0)
        row.c = cell(row, 110, "RIGHT") row.c:SetPoint("LEFT", row.b, "RIGHT", 4, 0)
        CMP.rows[r] = row
    end
    CMP.foot = CMP:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    CMP.foot:SetJustifyH("LEFT") CMP.foot:SetWidth(430)
    CMP:Hide()
end

-- Alt-click a piece of gear in your bags (Blizzard's or Bagnon's) or on your character to add it to the comparison.
-- A post-hook on the game's modified-click handler: it only reads the link, the click itself goes on as normal.
-- Skipped while a trade, mail, vendor or auction window is open, where a modified click may mean something else.
if hooksecurefunc and rawget(_G, "HandleModifiedItemClick") then
    hooksecurefunc("HandleModifiedItemClick", function(link)
        if not (IsAltKeyDown and IsAltKeyDown()) or (IsShiftKeyDown and IsShiftKeyDown())
           or (IsControlKeyDown and IsControlKeyDown()) then return end
        if type(link) ~= "string" or not link:find("item:", 1, true) then return end
        for _, n in ipairs({ "TradeFrame", "MailFrame", "SendMailFrame", "MerchantFrame", "AuctionHouseFrame", "AuctionFrame" }) do
            local f = rawget(_G, n)
            if f and f.IsShown and f:IsShown() then return end
        end
        local equip = (C_Item and C_Item.IsEquippableItem) or rawget(_G, "IsEquippableItem")
        if equip and not equip(link) then return end
        if R.AddToCompare then pcall(R.AddToCompare, link) end
    end)
end

--- add an item to the comparison (the first empty side, else it replaces the older one) and show it
function R.AddToCompare(link)
    if not CMP then buildCompare() end
    local L = CMP.links
    if not L[1] then L[1] = link elseif not L[2] then L[2] = link else L[1], L[2] = L[2], link end
    R.ShowCompare()
end

function R.ShowCompare(la, lb)
    if not CMP then buildCompare() end
    if la then CMP.links[1] = la end
    if lb then CMP.links[2] = lb end
    la, lb = CMP.links[1], CMP.links[2]
    for i = 1, 2 do
        local l = CMP.links[i]
        local nm = l and ((C_Item and C_Item.GetItemInfo) or GetItemInfo)(l)
        CMP.slots[i].text:SetText(l and (nm or "item") or (GREY .. (i == 1 and "first item" or "second item") .. "|r"))
    end
    if not (la and lb) then
        for _, row in ipairs(CMP.rows) do row:Hide() end
        CMP.foot:ClearAllPoints()
        CMP.foot:SetPoint("TOPLEFT", CMP, "TOPLEFT", 14, -50)
        CMP.foot:SetText("Alt-click gear in your bags, on your character, or in the Gear or Vendor/AH list (or drop one on a slot above) to add it. " ..
            "Two items: they're compared side by side.")
        CMP:SetHeight(110)
        CMP:Show()
        return
    end
    local total = R.TotalScore and R.TotalScore() or 0
    local function info(link)
        local name, _, quality = ((C_Item and C_Item.GetItemInfo) or GetItemInfo)(link)
        local ratio, slot, _, gain = R.CompareToWorn(link)
        local _, lines = R.ScoreBreakdown(link, nil)
        local id = tonumber(link:match("item:(%d+)"))
        local cost = id and R.GearPrice and R.HasPrices and R.HasPrices() and R.GearPrice(id) or nil
        local hit = R.ItemStats and (R.ItemStats(link) or {}).ITEM_MOD_HIT_RATING_SHORT or 0
        local color = quality and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[quality] and ITEM_QUALITY_COLORS[quality].hex or WHITE
        return { name = name and (color .. name .. "|r") or link, gain = gain, slot = slot, lines = lines or {}, cost = cost, hit = hit or 0,
                 pct = (gain and total > 0) and gain / total * 100 or nil, ratio = ratio }
    end
    local A, B = info(la), info(lb)
    -- every stat either has, with each item's points (stat x its weight)
    local rows, byName = {}, {}
    for side, it in ipairs({ A, B }) do
        for _, l in ipairs(it.lines) do
            local e = byName[l[1]]
            if not e then e = { name = l[1] } byName[l[1]] = e rows[#rows + 1] = e end
            e[side] = l
        end
    end
    table.sort(rows, function(x, y)
        local function m(e) return math.max(math.abs(e[1] and e[1][3] or 0), math.abs(e[2] and e[2][3] or 0)) end
        return m(x) > m(y)
    end)
    local list = { { head = true, a = GREY .. "Stat (points to you)|r", b = "", c = "" } }
    local function fmtLine(l)
        if not l then return GREY .. "-|r" end
        local v = l[2]
        local vs = (math.abs(v - math.floor(v)) > 0.01) and format("%.1f", v) or tostring(math.floor(v + 0.5))
        return format("%s %s(%+.1f)|r", vs, GREY, l[3])
    end
    for _, e in ipairs(rows) do
        if #list >= CMP_ROWS - 4 then break end
        list[#list + 1] = { a = e.name, b = fmtLine(e[1]), c = fmtLine(e[2]) }
    end
    local function pctTxt(it) return it.pct and format("%s%+.1f%%|r", it.pct > 0 and "|cff33ff33" or "|cffff5555", it.pct) or (GREY .. "?|r") end
    list[#list + 1] = { sep = true, a = GOLD .. "Upgrade over what you wear|r", b = pctTxt(A), c = pctTxt(B) }
    list[#list + 1] = { a = "Auction price", b = A.cost and coin(A.cost) or (GREY .. "-|r"), c = B.cost and coin(B.cost) or (GREY .. "-|r") }
    local per = R.GearGoldPerPct and R.GearGoldPerPct()
    local function perTxt(it)
        if not (it.cost and it.pct and it.pct > 0) then return GREY .. "-|r" end
        local g = it.cost / 10000 / it.pct
        return format("%s%.1fg|r", (per and g <= per) and "|cff33ff33" or "|cffff9933", g)
    end
    list[#list + 1] = { a = "Gold per 1% gained", b = perTxt(A), c = perTxt(B) }
    for r = 1, CMP_ROWS do
        local row, e = CMP.rows[r], list[r]
        if e then
            row.a:SetText(e.a) row.b:SetText(e.b) row.c:SetText(e.c)
            row.bg:SetColorTexture(1, 1, 1, (e.head or e.sep) and 0.08 or (r % 2 == 0 and 0.03 or 0))
            row:Show()
        else row:Hide() end
    end
    -- the verdict, and the hit cap (hit past the melee cap is worth little while questing)
    local notes = {}
    if A.pct and B.pct then
        local better, worse = A, B
        if B.pct > A.pct then better, worse = B, A end
        notes[#notes + 1] = format("%s is the bigger upgrade, by %.1f%% of your gear.", better.name, better.pct - worse.pct)
    end
    if R.HitNow and R.HitCap then
        local now, cap = R.HitNow(), R.HitCap()
        for _, it in ipairs({ A, B }) do
            if it.hit > 0 and now + it.hit > cap then
                notes[#notes + 1] = format("%s: %.1f%% of its hit would be past your %.1f%% melee cap: worth little while questing "
                    .. "(spells against bosses and higher-level mobs still use some).", it.name, now + it.hit - cap, cap)
            end
        end
        if #notes < 3 then notes[#notes + 1] = format("%sYour hit now: %.1f%% of %.1f%%. Hit and crit are per 1%%; points = stat x weight.|r", GREY, now, cap) end
    end
    local shown = math.min(CMP_ROWS, #list)
    CMP.foot:ClearAllPoints()
    CMP.foot:SetPoint("TOPLEFT", CMP, "TOPLEFT", 14, -50 - shown * 17)
    CMP.foot:SetText(table.concat(notes, "\n"))
    CMP:SetHeight(50 + shown * 17 + (CMP.foot:GetStringHeight() or 30) + 20)
    CMP:Show()
end

-- ---------------------------------------------------------------------- tips ---
-- A page of tips in the journal: things worth knowing that the panel doesn't say. Static text; nothing pops up.
local TW
local TIPS = {
    { "Auto turn-in:", "talking to an NPC accepts your route's quests and hands in finished ones. Hold Shift to do it yourself, or turn it off in Options > AddOns > QuestRoute." },
    { "This journal:", "More > on the QuestRoute panel, or the QuestRoute box beside your quest log." },
    { "Zones:", "where your XP per minute is best. The recommended box is at the top." },
    { "Quest log cleanup:", "quests that are safe to drop, and why. One Drop click drops one quest." },
    { "Alt-click", "two pieces of gear (in your bags, on your character, or in the Gear or Vendor/AH list) to compare them." },
    { "Max per 1%", "(Gear tab): the most gold you'll pay per 1% of upgrade. Leveling gear is replaced fast, so cheap is usually better." },
    { "Open your bank once", "so the Gear tab knows what's in it." },
    { "Found a bug?", "Options > AddOns > QuestRoute > Bug reports: type the name of whoever shared QuestRoute with you, and your errors reach them quietly." },
}
local function buildTipsWindow()
    TW = CreateFrame("Frame", nil, J)
    TW:SetPoint("TOPLEFT", J, "TOPLEFT", 0, -40) TW:SetPoint("RIGHT", J, "RIGHT", 0, 0)
    TW:SetHeight(10)
    TW.title = TW:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    TW.title:SetPoint("TOPLEFT", 14, -12)
    TW.title:SetText("Tips")
    TW.lines = {}
    local prev = TW.title
    for i, t in ipairs(TIPS) do
        local fs = TW:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        fs:SetJustifyH("LEFT") fs:SetWidth(580)
        fs:SetPoint("TOPLEFT", prev, "BOTTOMLEFT", 0, i == 1 and -12 or -10)
        fs:SetText(format("|cffffd100%s|r %s", t[1], t[2]))
        TW.lines[i] = fs
        prev = fs
    end
    TW:Hide()
end
function R.RenderTips()
    if not (TW and TW:IsVisible()) then return end
    local top, last = TW:GetTop(), TW.lines[#TW.lines]
    local h = (top and last:GetBottom()) and (top - last:GetBottom() + 16) or (40 + #TIPS * 30)
    TW:SetHeight(h)
    J:SetHeight(40 + h + 4)
end

-- ----------------------------------------------------------- bug reports ---
-- Errors other players' copies sent you (only if they filled in your name in their settings). The tab shows only
-- when there are some.
local RW
local RW_LINES = 15
local function buildReportsWindow()
    RW = CreateFrame("Frame", nil, J)
    RW:SetPoint("TOPLEFT", J, "TOPLEFT", 0, -40) RW:SetPoint("RIGHT", J, "RIGHT", 0, 0)
    RW:SetHeight(10)
    RW.title = RW:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    RW.title:SetPoint("TOPLEFT", 14, -12)
    RW.title:SetText("Bug reports")
    RW.clear = CreateFrame("Button", nil, RW)
    RW.clear:SetSize(60, 16) RW.clear:SetPoint("TOPRIGHT", -34, -14)
    RW.clear.text = RW.clear:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    RW.clear.text:SetAllPoints() RW.clear.text:SetJustifyH("RIGHT")
    RW.clear.text:SetText("|cff66ccffclear|r")
    RW.clear:SetScript("OnClick", function() if QuestRouteDB then QuestRouteDB.reports = nil end R.ShowJournal("zones", true) end)
    RW.lines = {}
    local prev = RW.title
    for i = 1, RW_LINES do
        local fs = RW:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        fs:SetJustifyH("LEFT") fs:SetWidth(580)
        fs:SetPoint("TOPLEFT", prev, "BOTTOMLEFT", 0, i == 1 and -10 or -6)
        RW.lines[i] = fs
        prev = fs
    end
    RW:Hide()
end
function R.RenderReports()
    if not (RW and RW:IsVisible()) then return end
    local list = QuestRouteDB and QuestRouteDB.reports or {}
    local last = RW.title
    for i, fs in ipairs(RW.lines) do
        local r = list[i]
        if r then
            fs:SetText(format("%s%s  %s  v%s%s|r  %s", GREY, date("%m-%d %H:%M", r.t or 0), r.from or "?", r.v or "?",
                (r.n or 1) > 1 and format("  x%d", r.n) or "", r.text or ""))
            fs:Show() last = fs
        else fs:SetText("") fs:Hide() end
    end
    local top = RW:GetTop()
    local h = (top and last:GetBottom()) and (top - last:GetBottom() + 16) or 200
    RW:SetHeight(h)
    J:SetHeight(40 + h + 4)
end
function R.ReportsChanged() if R.RenderJournal then pcall(R.RenderJournal) end end

-- ------------------------------------------------------------------ journal ---
-- One window for what isn't needed while questing: Zones, Dungeons, Stats, Log cleanup (tabs along the top).
-- The main panel keeps Route, Gear and Bags. Drag to move, Escape or X to close. /qroute journal, zones, dungeons,
-- stats, cleanup open it on that page.
local JTABS = { { "zones", "Zones" }, { "dungeons", "Dungeons" }, { "stats", "Stats" }, { "cleanup", "Quest log cleanup" }, { "tips", "Tips" }, { "reports", "Bug reports" } }
local jPage
buildJournal = function()
    J = CreateFrame("Frame", "QuestRouteJournal", UIParent, "BackdropTemplate")
    J:SetSize(620, 200)
    J:SetPoint("CENTER", 0, 60)
    J:SetFrameStrata("DIALOG")
    J:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
                    edgeSize = 14, insets = { left = 3, right = 3, top = 3, bottom = 3 } })
    J:SetBackdropColor(0.06, 0.06, 0.09, 0.98)        -- solid, so the world doesn't show through the text
    J:SetBackdropBorderColor(BORDER[1], BORDER[2], BORDER[3], 1)
    J:EnableMouse(true) J:SetMovable(true) J:SetClampedToScreen(true)
    J:RegisterForDrag("LeftButton")
    J:SetScript("OnDragStart", J.StartMoving)
    J:SetScript("OnDragStop", J.StopMovingOrSizing)
    if UISpecialFrames then tinsert(UISpecialFrames, "QuestRouteJournal") end
    local close = CreateFrame("Button", nil, J, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", -2, -2)
    J.jtabs = {}
    for i, t in ipairs(JTABS) do
        local b = CreateFrame("Button", nil, J)
        b:SetHeight(20)
        b.key = t[1]
        b.text = b:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        b.text:SetPoint("CENTER") b.text:SetText(t[2])
        b:SetWidth(b.text:GetStringWidth() + 22)
        if i == 1 then b:SetPoint("TOPLEFT", J, "TOPLEFT", 10, -10) else b:SetPoint("LEFT", J.jtabs[i - 1], "RIGHT", 4, 0) end
        b.under = b:CreateTexture(nil, "OVERLAY")
        b.under:SetColorTexture(1, 0.82, 0, 0.9) b.under:SetHeight(2)
        b.under:SetPoint("BOTTOMLEFT", 4, 0) b.under:SetPoint("BOTTOMRIGHT", -4, 0)
        local hl = b:CreateTexture(nil, "HIGHLIGHT") hl:SetColorTexture(1, 1, 1, 0.06) hl:SetAllPoints()
        b:SetScript("OnClick", function(self) R.ShowJournal(self.key, true) end)
        J.jtabs[i] = b
    end
    local line = J:CreateTexture(nil, "ARTWORK")
    line:SetColorTexture(BORDER[1], BORDER[2], BORDER[3], 0.35) line:SetHeight(1)
    line:SetPoint("TOPLEFT", J, "TOPLEFT", 10, -31) line:SetPoint("TOPRIGHT", J, "TOPRIGHT", -10, -31)
    buildZoneWindow()
    buildCleanupWindow()
    buildTipsWindow()
    buildReportsWindow()
    J:SetScript("OnShow", function() if R.RenderJournal then R.RenderJournal() end end)
    J:SetScript("OnHide", function() if R.JournalHosting then R.JournalHosting() end end)
    J:Hide()
end

-- the Dungeons and Stats pages live in the journal while it's open on them; otherwise they're hidden
function R.JournalHosting()
    for _, key in ipairs({ "dungeons", "stats" }) do
        local pg = pages[key]
        if J and J:IsShown() and jPage == key then
            if pg:GetParent() ~= J then
                pg:SetParent(J)
                pg:ClearAllPoints()
                pg:SetPoint("TOPLEFT", J, "TOPLEFT", 14, -42)
                pg:SetPoint("RIGHT", J, "RIGHT", -14, 0)
            end
            pg:Show()
        else
            pg:Hide()
        end
    end
end

function R.RenderJournal()
    if not (J and J:IsShown()) then return end
    local haveReports = QuestRouteDB and QuestRouteDB.reports and #QuestRouteDB.reports > 0
    if jPage == "reports" and not haveReports then jPage = "zones" end
    for _, b in ipairs(J.jtabs) do
        if b.key == "reports" then b:SetShown(haveReports and true or false) end
        local on = b.key == jPage
        b.under:SetShown(on)
        b.text:SetTextColor(on and 1 or 0.65, on and 0.82 or 0.65, on and 0 or 0.65)
    end
    ZW:SetShown(jPage == "zones")
    CW:SetShown(jPage == "cleanup")
    TW:SetShown(jPage == "tips")
    RW:SetShown(jPage == "reports")
    R.JournalHosting()
    if jPage == "zones" then R.RenderZoneWindow()
    elseif jPage == "cleanup" then R.RenderCleanup()
    elseif jPage == "reports" then
        R.RenderReports()
        if C_Timer and C_Timer.After then C_Timer.After(0, R.RenderReports) end
    elseif jPage == "tips" then
        R.RenderTips()
        if C_Timer and C_Timer.After then C_Timer.After(0, R.RenderTips) end     -- text heights settle a frame later
    else
        -- the page draws as it does in the panel, but sizes the journal: top of the journal to its last line
        hostedFit = function(last)
            local function fit()
                local top, bottom = J:GetTop(), last and last:GetBottom()
                if top and bottom then J:SetHeight(max(120, top - bottom + 16)) end
            end
            fit()
            if C_Timer and C_Timer.After then C_Timer.After(0, fit) end
        end
        local ok, err = pcall(jPage == "dungeons" and renderDungeons or renderStats)
        hostedFit = nil
        if not ok then R.err = err end
    end
end

--- open the journal on a page (or close it when it's already open there; keepOpen: just switch)
function R.ShowJournal(page, keepOpen)
    if not J then buildJournal() end
    page = page or db().journalPage or "zones"
    if J:IsShown() and jPage == page and not keepOpen then J:Hide() return end
    jPage = page
    db().journalPage = page
    if J:IsShown() then R.RenderJournal() else J:Show() end
end
function R.ShowZoneWindow() R.ShowJournal("zones") end
function R.ShowCleanupWindow() R.ShowJournal("cleanup") end

-- ------------------------------------------------------- quest log buttons ---
-- A small QuestRoute strip on the outside edge of the game's quest log (the world map's quest list; the old-style
-- quest log window on clients that have one): Zones, Log cleanup, Tips. It shows only while the quest log is open
-- and only opens journal pages.
local QL_BUTTONS = { { "zones", "Zones" }, { "cleanup", "Quest log cleanup" }, { "tips", "Tips" } }
local qlStrip
local function buildQuestLogStrip()
    if qlStrip then return true end
    local host = rawget(_G, "QuestMapFrame") or rawget(_G, "QuestLogFrame")
    local edge = rawget(_G, "QuestMapFrame") and rawget(_G, "WorldMapFrame") or host
    if not (host and edge) then return false end
    qlStrip = CreateFrame("Frame", nil, host, "BackdropTemplate")    -- a child of the quest list: shown with it
    qlStrip:SetPoint("TOPLEFT", edge, "TOPRIGHT", 2, -26)
    qlStrip:SetFrameStrata("HIGH")
    qlStrip:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
                          edgeSize = 12, insets = { left = 3, right = 3, top = 3, bottom = 3 } })
    qlStrip:SetBackdropColor(0.06, 0.06, 0.09, 0.95)
    qlStrip:SetBackdropBorderColor(BORDER[1], BORDER[2], BORDER[3], 1)
    local head = qlStrip:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    head:SetPoint("TOPLEFT", 8, -7)
    head:SetText("QuestRoute")
    local width, prev = head:GetStringWidth(), head
    for i, t in ipairs(QL_BUTTONS) do
        local b = CreateFrame("Button", nil, qlStrip)
        b:SetHeight(18)
        b.text = b:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        b.text:SetPoint("LEFT", 0, 0) b.text:SetText(t[2])
        b:SetWidth(b.text:GetStringWidth() + 4)
        b:SetPoint("TOPLEFT", prev, "BOTTOMLEFT", 0, i == 1 and -4 or -1)
        local hl = b:CreateTexture(nil, "HIGHLIGHT") hl:SetColorTexture(1, 1, 1, 0.08) hl:SetAllPoints()
        b:SetScript("OnClick", function() R.ShowJournal(t[1], true) end)
        width = max(width, b:GetWidth())
        prev = b
    end
    qlStrip:SetSize(width + 16, 7 + 12 + 4 + #QL_BUTTONS * 19 + 8)
    return true
end
do
    local f = CreateFrame("Frame")
    f:RegisterEvent("PLAYER_LOGIN")
    f:RegisterEvent("ADDON_LOADED")
    f:SetScript("OnEvent", function(self, event)
        local ok, done = pcall(buildQuestLogStrip)
        if ok and done then self:UnregisterAllEvents() end
    end)
end

-- ------------------------------------------------------------- refreshing ---
local function header()
    local lvl = UnitLevel("player")
    local cur, maxXP = UnitXP("player") or 0, UnitXPMax("player") or 1
    local rested = GetXPExhaustion and GetXPExhaustion() or 0
    levelText:SetText(format("Lv %d  %s%d%%|r", lvl, GREY, floor(cur / max(1, maxXP) * 100)))
    xpBar:SetMinMaxValues(0, max(1, maxXP))
    xpBar:SetValue(cur)
    local bw = xpBar:GetWidth() or 0
    if rested and rested > 0 and bw > 0 then restBar:Show() restBar:SetWidth(max(1, bw * min(1, (cur + rested) / max(1, maxXP)))) else restBar:Hide() end
end

-- the route is planned again when something changed: you moved 30+ yards, a quest changed, or 20 seconds passed
local plan = { dirty = true, x = nil, y = nil, at = -1e9 }
function R.MarkDirty() plan.dirty = true end
local function needsPlan()
    if plan.dirty then return true end
    if GetTime() - plan.at > 20 then return true end
    local H = LibStub and LibStub("HereBeDragons-2.0", true)
    local x, y
    if H then x, y = H:GetPlayerWorldPosition() end
    if not (x and plan.x) then return true end
    return (x - plan.x) ^ 2 + (y - plan.y) ^ 2 > 900
end

local lastRoute, lastWhy
function R.Refresh(force)
    local d = db()
    if not d.shown then panel:Hide() else panel:Show() end
    header()
    if force or needsPlan() then
        lastRoute, lastWhy = R.Plan()
        R.current = lastRoute and lastRoute[1]
        plan.dirty, plan.at = false, GetTime()
        local H = LibStub and LibStub("HereBeDragons-2.0", true)
        if H then plan.x, plan.y = H:GetPlayerWorldPosition() end
    end
    R.ArrowShow(d.arrow)
    -- the arrow's target and words are set while drawing the Route tab: on another tab (or with the panel closed)
    -- draw it anyway, out of sight, so the arrow never points at a step that's already done. The visible tab is
    -- drawn after it, so the panel keeps that tab's size.
    if not d.shown or d.tab ~= "route" then pcall(renderRoute, lastRoute, lastWhy) end
    if R.RenderJournal then pcall(R.RenderJournal) end
    if not d.shown then return end
    R.RenderTab()
end

function R.RenderTab()
    local t = db().tab
    if t == "dungeons" or t == "stats" then t = "route" db().tab = t end
    for _, b in ipairs(tabButtons) do
        local on = b.key == t
        b.under:SetShown(on)
        b.text:SetTextColor(on and 1 or 0.65, on and 0.82 or 0.65, on and 0 or 0.65)
        pages[b.key]:SetShown(on)
    end
    if R.JournalHosting then R.JournalHosting() end     -- (keeps the journal's pages out of the panel)
    -- little counts on the tabs
    local gearN = 0
    if R.GearScan and R.GearScan.state == "done" then for _, p in ipairs((R.GearPicks())) do if p.kind == "buy" then gearN = gearN + 1 end end end
    tabButtons[2].badge:SetText(gearN > 0 and ("|cff33ff33" .. gearN .. "|r") or "")
    if not bagCount or GetTime() - bagAt > 60 then        -- the bag check reads every slot: not every refresh
        local ok, n = pcall(function() return #(R.BagCleanup()) end)
        bagCount, bagAt = ok and n or 0, GetTime()
    end
    tabButtons[3].badge:SetText(bagCount > 0 and ("|cffffd100" .. bagCount .. "|r") or "")
    local fn = ({ route = function() renderRoute(lastRoute, lastWhy) end, gear = renderGear, bags = renderBags,
                  dungeons = renderDungeons, stats = renderStats })[t]
    local okr, err = pcall(fn)
    if not okr then R.err = err end
end

showTab = function(key)
    db().tab = key
    R.RenderTab()
end
R.ShowTab = function(key) db().shown = true panel:Show() showTab(key) end
R.BagsChanged = function() bagCount = nil if panel:IsShown() and db().tab == "bags" then renderBags() end end
R.GearChanged = function() if panel:IsShown() and db().tab == "gear" then renderGear() end end

local planAcc, gearAcc = 0, 0
local ticker = CreateFrame("Frame")
ticker:SetScript("OnUpdate", function(_, dt)
    planAcc, gearAcc = planAcc + dt, gearAcc + dt
    local scanning = (R.GearScan and R.GearScan.state == "scanning") or (db().gearMode == "60" and R.Prep and R.Prep.state == "scanning")
    if gearAcc > 1 and db().tab == "gear" and scanning and panel:IsShown() then
        gearAcc = 0 pcall(renderGear)
    end
    if planAcc < 3 then return end
    planAcc = 0
    if InCombatLockdown() then return end          -- replan after the fight (the arrow keeps pointing)
    local ok, err = pcall(R.Refresh)
    if not ok then R.err = err end
end)

local function soon() plan.dirty = true planAcc = 2.5 end
local ev = CreateFrame("Frame")
for _, e in ipairs({ "PLAYER_LOGIN", "QUEST_LOG_UPDATE", "PLAYER_LEVEL_UP", "ZONE_CHANGED_NEW_AREA", "PLAYER_XP_UPDATE",
                    "PLAYER_REGEN_ENABLED", "PLAYER_MONEY" }) do
    ev:RegisterEvent(e)
end
ev:SetScript("OnEvent", function(_, event)
    if event == "PLAYER_MONEY" then pcall(trackMoney) return end
    if event == "PLAYER_LOGIN" then
        local d = db()
        -- the panel is now meant to be narrow: a width dragged out wide before gets narrowed once (resize it again any time)
        if not d.narrowV1 then
            d.narrowV1 = true
            if d.size and d.size[1] and d.size[1] > 275 then d.size[1] = 262 end
        end
        panel:ClearAllPoints()
        if d.pos then panel:SetPoint(d.pos[1], UIParent, d.pos[2], d.pos[3], d.pos[4])
        else panel:SetPoint("RIGHT", UIParent, "RIGHT", -60, 120) end
        -- older saved spots were held by the middle: switch to the top-left corner once the screen is laid out
        if C_Timer and C_Timer.After then C_Timer.After(0, function() if panel:IsShown() then pinTop() end end) end
        R.ArrowPlace()
        R.ApplyLook()
        trackXP()
        if Questie and Questie.API and Questie.API.RegisterOnReady then
            Questie.API.RegisterOnReady(function()
                R.Init()
                if Questie.API.RegisterForQuestUpdates then Questie.API.RegisterForQuestUpdates(soon) end
                pcall(R.Refresh, true)
            end)
        end
        if R.SetupSettings then pcall(R.SetupSettings) end
        if R.SetupMinimap then pcall(R.SetupMinimap) end
    elseif event == "PLAYER_XP_UPDATE" or event == "PLAYER_LEVEL_UP" then
        trackXP()
        header()
        if event == "PLAYER_XP_UPDATE" then return end
    end
    soon()
end)

-- ----------------------------------------------------------------- slash ---
local HELP = {
    "/qroute - show or hide the panel     /qroute route | gear | bags | stats - open a tab",
    "/qroute arrow | list | pin | lock | auto | log | elites - turn a feature on or off",
    "/qroute skip | unskip - skip this quest for the session     /qroute train - arrow to your trainer",
    "/qroute solo | drop - lists in chat     /qroute dungeons | swap - those pages     /qroute gear budget 25 - spend at most 25g     /qroute gear offspec 5 - Holy cheap buys budget",
    "/qroute shop - the auction house shopping list on or off     /qroute options - the settings page     /qroute why - the last error",
    "/qroute journal on | off | clear - the record of route choices (for tuning the route)     /qroute width 260 | auto, compact - panel width     /qroute pvp - battleground quests in or out     /qroute zones - the zone comparison     /qroute item - the quest item button",
}
SLASH_QUESTROUTE1 = "/qroute"
SlashCmdList.QUESTROUTE = function(msg)
    local msg2 = msg                                 -- as typed (item links keep their case)
    local d = db()
    local rest = (msg or ""):lower()
    msg = rest:match("^%s*(%S*)") or ""
    local say = function(s) print("|cffffd100QuestRoute:|r " .. s) end
    if msg == "swap" then d.gearMode = "swap" R.ShowTab("gear") return end
    if msg == "dungeons" and not rest:find("dungeons%s+chat") then R.ShowJournal("dungeons") return end
    if msg == "stats" then R.ShowJournal("stats") return end
    if msg == "route" or msg == "gear" or msg == "bags" then
        if rest:find("unhide") then R.GearUnhideAll() say("every hidden gear item is back in the list") end
        local b = rest:match("budget%s*(%S*)")
        if b then
            d.gearBudget = (tonumber(b) or 0) > 0 and tonumber(b) or nil
            say(d.gearBudget and format("gear budget: %dg", d.gearBudget) or "gear budget off (all but your reserve)")
        end
        local ob = tonumber(rest:match("offspec%s+(%d+)"))
        if ob then
            d.offspecBudget = ob
            if R.OffSpecScan then R.OffSpecScan.state = "idle" end
            say(format("other spec cheap buys: up to %dg in all", ob))
        end
        local n = tonumber(rest:match("reserve%s+(%d+)"))
        if n then d.gearReserve = n say(format("keeping %dg back when choosing gear", n)) end
        R.ShowTab(msg)
        return
    elseif msg == "shop" then
        d.shop = d.shop == false
        say("auction house shopping list " .. (d.shop and "on" or "off"))
        return
    elseif msg == "help" then for _, l in ipairs(HELP) do say(l) end return
    elseif msg == "options" or msg == "settings" or msg == "config" then if R.OpenSettings then R.OpenSettings() end return
    elseif msg == "lookout" then d.noLookout = not d.noLookout R.MarkDirty() print("|cffffd100QuestRoute:|r rare/roaming targets: " .. (d.noLookout and "routed to like any other" or "shown as \"keep an eye out\" notes"))
    elseif msg == "itemquests" then d.noItemQuests = not d.noItemQuests print("|cffffd100QuestRoute:|r item quest hints " .. (d.noItemQuests and "off" or "on"))
    elseif msg == "mark" then d.noMark = not d.noMark print("|cffffd100QuestRoute:|r mob marker " .. (d.noMark and "off" or "on"))
    elseif msg == "list" then d.list = not d.list
    elseif msg == "arrow" then d.arrow = not d.arrow say("arrow " .. (d.arrow and "on" or "off"))
    elseif msg == "pin" then
        d.pin = not d.pin pinned = nil
        if not d.pin and C_Map and C_Map.ClearUserWaypoint then C_Map.ClearUserWaypoint() end
        say("map pin " .. (d.pin and "on" or "off"))
    elseif msg == "lock" then d.locked = not d.locked say(d.locked and "locked" or "unlocked")
    elseif msg == "skip" then
        if R.ClearCommit then R.ClearCommit() end
        if R.current then R.skipped[R.current.step.questId] = true say("skipping " .. tostring(R.current.step.name)) end
        plan.dirty = true
    elseif msg == "journal" then
        local arg = rest:match("journal%s+(%S+)")
        if arg == "off" then d.journal = false say("route journal off")
        elseif arg == "on" then d.journal = nil say("route journal on")
        elseif arg == "clear" then if QuestRouteCharDB then QuestRouteCharDB.journal = {} end say("route journal cleared")
        else
            local j = QuestRouteCharDB and QuestRouteCharDB.journal or {}
            say(format("route journal %s, %d entries (saved at logout or /reload). /qroute journal on | off | clear",
                d.journal == false and "off" or "on", #j))
        end
        return
    elseif msg == "cleanup" or msg == "abandon" then if R.ShowCleanupWindow then R.ShowCleanupWindow() end return
    elseif msg == "tips" or msg == "help" then R.ShowJournal("tips", true) return
    elseif msg == "autoinspect" then if R.ToggleAutoInspect then R.ToggleAutoInspect() end return
    elseif msg == "compare" then
        local links = {}
        for l in (msg2 or ""):gmatch("|H(item:[^|]+)|h") do links[#links + 1] = l end
        if #links < 2 then if R.ShowCompare then R.ShowCompare(links[1]) end return end
        if R.ShowCompare then local ok, err = pcall(R.ShowCompare, links[1], links[2]) if not ok then say("couldn't compare: " .. tostring(err)) end end
        return
    elseif msg == "value" then
        local v = tonumber(rest:match("value%s+([%d%.]+)"))
        d.gearGoldPerPct = (v and v > 0) and v or nil
        if R.GearChanged then R.GearChanged() end
        say(format("gear: worth up to %.1fg per 1%% of upgrade%s", R.GearGoldPerPct(), v and "" or " (default for your level)"))
        return
    elseif msg == "talentprobe" then if R.TalentProbe then R.TalentProbe() end return
    elseif msg == "zones" and not rest:find("chat") then if R.ShowZoneWindow then R.ShowZoneWindow() end return
    elseif msg == "zones" then
        -- the zone comparison behind "better zone" and the travel step, best first
        local list = {}
        for _, Z in pairs(R.zoneTable or {}) do if Z.n and Z.n > 0 then list[#list + 1] = Z end end
        table.sort(list, function(a, b) return (a.rate or 0) > (b.rate or 0) end)
        say(format("zones by XP per minute (incl. getting there); across the sea needs %.0f%% better and %d+ quests:",
            (R.BETTER_BY - 1) * 100, R.AWAY_MIN))
        for i = 1, min(8, #list) do
            local Z = list[i]
            print(format("  %d. %s: %d quests%s, ~%dk XP, %d min to get there%s, %.1fk XP/min%s", i, R.ZoneName(Z.id), Z.n,
                (Z.chainQ or 0) > 0 and format(" +%d in chains", Z.chainQ) or "",
                floor((Z.xp or 0) / 1000), floor((Z.travel or 0) / 60 + 0.5), Z.how and (" (" .. Z.how .. ")") or "",
                (Z.rate or 0) * 60 / 1000, (R.zoneAway == Z) and "  <- travel step" or "")
                .. (Z.dungeonQ and next(Z.dungeonQ) and format(" |cff808080(+%d dungeon quests, not counted)|r", (function() local c = 0 for _ in pairs(Z.dungeonQ) do c = c + 1 end return c end)()) or ""))
        end
        return
    elseif msg == "item" then
        if rest:match("item%s+reset") then
            d.itemPos, d.itemButton = nil, nil
            if R.QuestItemPlace then R.QuestItemPlace() end
            say("quest item panel back to its default spot")
        else
            d.itemButton = (d.itemButton == false) and nil or false
            say("quest item panel " .. (d.itemButton == false and "off" or "on (drag it to move; Key Bindings > AddOns > QuestRoute for a key)"))
        end
        if R.QuestItemUpdate then R.QuestItemUpdate() end
        return
    elseif msg == "width" or msg == "compact" then
        local w = tonumber(rest:match("width%s+(%d+)")) or (msg == "compact" and 250 or nil)
        if rest:find("auto") then
            d.size = nil say("panel width: automatic (narrow)")
        elseif w then
            w = max(200, min(700, w))
            d.size = { w, (d.size and d.size[2]) or 300 }
            say("panel width " .. w)
        else
            say("/qroute width 260 (200-700), /qroute width auto, /qroute compact - or drag the bottom-right corner")
            return
        end
        if R.RenderTab then pcall(R.RenderTab) end
        return
    elseif msg == "pvp" then
        d.pvpQuests = not d.pvpQuests
        say("PvP and battleground quests " .. (d.pvpQuests and "included in the route" or "left out of the route"))
        plan.dirty = true
        return
    elseif msg == "unskip" then wipe(R.skipped) plan.dirty = true
    elseif msg == "elites" then
        d.elites = d.elites == "all" and "auto" or "all"
        say(d.elites == "all" and "showing every elite quest (risky ones marked)" or "elite quests: only ones you can solo")
        plan.dirty = true
    elseif msg == "log" then
        d.logging = not d.logging
        say("combat logging while questing " .. (d.logging and "on" or "off"))
        if d.logging and not IsInInstance() and LoggingCombat then LoggingCombat(true) end
    elseif msg == "auto" then
        d.auto = not d.auto
        say("auto accept/turn-in for route quests " .. (d.auto and "on (hold Shift to do it yourself)" or "off"))
    elseif msg == "solo" then
        local Q = QuestieLoader and QuestieLoader:ImportModule("QuestLogCache")
        local n = 0
        for questId in pairs(Q and Q.questLog_DO_NOT_MODIFY or {}) do
            local ok, v, why = pcall(R.SoloCheck, questId)
            if ok and v then
                local q = QuestieLoader:ImportModule("QuestieDB").GetQuest(questId)
                say(format("%s: %s  %s", q and q.name or questId, SOLO_TAG[v] or v, why or ""))
                n = n + 1
            end
        end
        local dps, src = R.MyDPS()
        say(format("%d elite/group quests in your log. Your DPS: ~%d (%s).", n, floor(dps or 0), src or "?"))
        return
    elseif msg == "drop" then
        local list = R.DropList()
        if #list == 0 then say("nothing worth dropping") end
        for _, e in ipairs(list) do say(format("%s  (%s)", e[2] or e[1], e[3])) end
        return
    elseif msg == "dungeons" then
        for i, dg in ipairs(R.Dungeons()) do
            if i > 5 then break end
            say(format("%s: %d quests, ~%s XP. To pick up: %s", dg.name, dg.n, kxp(dg.xp),
                #dg.pick > 0 and table.concat(dg.pick, ", ") or "none, you have them all"))
        end
        return
    elseif msg == "train" then
        local H = LibStub and LibStub("HereBeDragons-2.0", true)
        local x, y, inst
        if H then x, y, inst = H:GetPlayerWorldPosition() end
        local p, name = R.TrainAdvice(x, y, inst)
        if R.arrowOverride or not p then R.arrowOverride = nil say(p and "arrow back on the route" or "no training due")
        else R.arrowOverride = { point = p, label = "Trainer: " .. (name or "?") } say("arrow pointing to " .. (name or "trainer")) end
    elseif msg == "stats-chat" then R.StatReport(say) return
    elseif msg == "xp" then
        local lines = R.XPLearned and R.XPLearned() or {}
        if #lines == 0 then say("nothing learned yet: each hand-in of a quest below your level adds to it") end
        for _, l in ipairs(lines) do say(l) end
    elseif msg == "ready" then
        -- the quests the addon counts as finished and waiting to be handed in (what the "hand in N quests" lines add up)
        local QL = rawget(_G, "QuestieLoader")
        local DB, QQ, LC = QL and QL:ImportModule("QuestieDB"), QL and QL:ImportModule("QuestieQuest"), QL and QL:ImportModule("QuestLogCache")
        local log = LC and LC.questLog_DO_NOT_MODIFY or {}
        local n, total = 0, 0
        for id in pairs(log) do
            total = total + 1
            local q = DB and DB.GetQuest(id)
            local ok, ready = pcall(QQ.IsReadyToTurnIn, q)
            if q and ok and ready then
                n = n + 1
                local fin = q.Finisher and q.Finisher.NPC and q.Finisher.NPC[1]
                local who = fin and DB.QueryNPCSingle and DB.QueryNPCSingle(fin, "name")
                local zid = fin and DB.QueryNPCSingle and DB.QueryNPCSingle(fin, "zoneID")
                say(format("ready: %s (%s)%s", tostring(q.name), tostring(id), who and (" - hand in to " .. who .. ((zid and R.ZoneName) and (" in " .. tostring(R.ZoneName(zid))) or "")) or ""))
            end
        end
        say(format("%d of %d quests in the log count as ready to hand in", n, total))
        return
    elseif msg == "why" then say(R.err and ("last error: " .. tostring(R.err)) or (R.ready and "no errors" or "Questie not ready yet")) return
    else d.shown = not d.shown end
    pcall(R.Refresh, true)
end
