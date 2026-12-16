-- QuestRoute's arrow: its own small frame you can put anywhere, pointing at the current step.
-- Drag it to move (unless locked). /qroute arrow shows or hides it.
local ADDON, R = ...
local format, floor = string.format, math.floor

local A = CreateFrame("Frame", "QuestRouteArrow", UIParent)
A:SetSize(64, 84)
A:SetFrameStrata("MEDIUM")
A:SetClampedToScreen(true)
A:SetMovable(true)
A:EnableMouse(true)
A:RegisterForDrag("LeftButton")
A:SetScript("OnDragStart", function(self) if not (QuestRouteDB and QuestRouteDB.locked) then self:StartMoving() end end)
A:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    local p, _, rp, x, y = self:GetPoint(1)
    QuestRouteDB.arrowPos = { p, rp, x, y }
end)
A:Hide()
R.ArrowFrame = A

-- a soft dark disc behind the arrow so it reads on any ground
local disc = A:CreateTexture(nil, "BACKGROUND")
disc:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
disc:SetSize(58, 58)
disc:SetPoint("TOP", 0, -2)
disc:SetVertexColor(0, 0, 0, 0.45)

local arrow = A:CreateTexture(nil, "ARTWORK")
arrow:SetTexture("Interface\\Minimap\\MinimapArrow")
arrow:SetSize(56, 56)
arrow:SetPoint("CENTER", disc, "CENTER")

-- "you're there": a check mark instead of the arrow
local here = A:CreateTexture(nil, "ARTWORK")
here:SetTexture("Interface\\RaidFrame\\ReadyCheck-Ready")
here:SetSize(34, 34)
here:SetPoint("CENTER", disc, "CENTER")
here:Hide()

local dist = A:CreateFontString(nil, "OVERLAY", "GameFontNormal")
dist:SetPoint("TOP", disc, "BOTTOM", 0, 1)

local label = A:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
label:SetPoint("TOP", dist, "BOTTOM", 0, -1)
label:SetWidth(250)
label:SetWordWrap(true)
label:SetMaxLines(2)
label:SetJustifyH("CENTER")

local ARRIVED = 12      -- yards
local IN_AREA = 50      -- yards: for mobs and objects to collect, this close to one of their spots is "in the area"

-- a second line: what to do there, in a few words
local hint = A:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
hint:SetPoint("TOP", label, "BOTTOM", 0, -1)
hint:SetWidth(270)
hint:SetWordWrap(true)
hint:SetMaxLines(3)
hint:SetJustifyH("CENTER")

function R.ArrowSet(text)
    label:SetText(text or "")
end
function R.ArrowHint(text)
    hint:SetText(text or "")
end

local acc = 0
A:SetScript("OnUpdate", function(self, dt)
    acc = acc + dt
    if acc < 0.03 then return end
    acc = 0
    local cur = R.current
    local ov = R.arrowOverride
    local mp = (not ov and not R.arrowPoint and R.MobArrowPoint) and R.MobArrowPoint(cur) or nil
    local tp, tkind
    if not ov and not R.arrowPoint and not mp and R.TourArrowPoint then tp, tkind = R.TourArrowPoint(cur) end
    local T = ov and ov.point or (cur and (R.arrowPoint or mp or tp or cur.point)) or nil
    R.arrowTarget = T
    -- blocked straight line (the detour warning fired): aim at a point on a route the guides walk instead
    local via = (not ov and T and R.PathVia) and R.PathVia(T) or nil
    R.arrowAim = via
    local turn, d = R.Bearing(T)
    if via then turn = R.Bearing(via) end
    if ov then
        label:SetText(ov.label)
        hint:SetText("")
        if d and d <= ARRIVED then R.arrowOverride = nil end
    end
    if not d then
        arrow:Hide() here:Hide()
        dist:SetText(cur and "|cff808080other zone|r" or "")
        return
    end
    if d <= ARRIVED then
        arrow:Hide() here:Show()
        dist:SetText("|cff33ff33here|r")
        return
    end
    -- a kill or collect step: once you're among its spots, the arrow steps aside instead of chasing single spawns
    -- (only for mobs, or things with many spots: a lone object or a few fixed spots keep the arrow until you're on it)
    local st = cur and cur.step
    local roams = st and (st.otype == "monster" or #(st.points or {}) >= 4) and not (tp and tkind == "object")
    if not ov and st and st.kind == "objective" and roams and not R.arrowPoint and d <= IN_AREA then
        arrow:Hide() here:Show()
        dist:SetText("|cff33ff33in the area|r")
        return
    end
    here:Hide() arrow:Show()
    if turn then arrow:SetRotation(turn) end
    -- white far away, turning green as you close in
    local t = math.max(0, math.min(1, (d - ARRIVED) / 150))
    arrow:SetVertexColor(0.3 + 0.7 * t, 1, 0.3 + 0.7 * t)
    dist:SetText((d >= 1000 and format("%.1fk yd", d / 1000) or format("%d yd", floor(d + 0.5))) .. (via and " |cff66ccffvia route|r" or ""))
end)

function R.ArrowPlace()
    local d = QuestRouteDB
    A:ClearAllPoints()
    if d.arrowPos then A:SetPoint(d.arrowPos[1], UIParent, d.arrowPos[2], d.arrowPos[3], d.arrowPos[4])
    else A:SetPoint("CENTER", UIParent, "CENTER", 0, 180) end
end

function R.ArrowShow(show)
    if show and R.current then A:Show() else A:Hide() end
end
