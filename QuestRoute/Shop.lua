-- Gear shopping list at the auction house.
-- When you open the auction house, a small window lists the upgrades in your gear plan. QuestRoute
-- looks each one up (reading listings only) and shows the cheapest listing that is still the upgrade it
-- planned. Buying is always yours: one click on Buy, then one click on Confirm, buys one listing.
-- Nothing is bought, bid on or queued without your two clicks.
local ADDON, R = ...
local format, floor, min, max = string.format, math.floor, math.min, math.max

R.SHOP_MAX_OVER = 1.25          -- show a listing up to 25% above the price the plan used (prices move)
R.SHOP_MIN_VALUE = 0.85         -- a listing with a different suffix must keep 85% of the planned value
R.boughtSlots = R.boughtSlots or {}   -- slot key -> item link, bought this session (waiting in the mailbox)

local AH = setmetatable({}, { __index = function(_, k) return C_AuctionHouse and C_AuctionHouse[k] end })   -- looked up when used
local function secret(v) return issecretvalue and issecretvalue(v) end
local function money(c) return R.Money and R.Money(c) or tostring(c) end
local function db() return R.db() end

-- ------------------------------------------------------------------- window ---
local f = CreateFrame("Frame", "QuestRouteShop", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
f:SetSize(380, 100)
f:SetFrameStrata("HIGH")
f:SetClampedToScreen(true)
f:SetMovable(true)
f:EnableMouse(true)
f:RegisterForDrag("LeftButton")
f:SetScript("OnDragStart", f.StartMoving)
f:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    local p, _, rp, x, y = self:GetPoint(1)
    db().shopPos = { p, rp, x, y }
end)
f:Hide()
if f.SetBackdrop then
    f:SetBackdrop({ bgFile = "Interface\\Tooltips\\UI-Tooltip-Background", edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
                    tile = true, tileSize = 16, edgeSize = 14, insets = { left = 3, right = 3, top = 3, bottom = 3 } })
    f:SetBackdropColor(0.04, 0.05, 0.08, 0.95)
    f:SetBackdropBorderColor(0.75, 0.6, 0.25, 1)
end
R.ShopFrame = f

local title = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
title:SetPoint("TOPLEFT", 10, -8)
title:SetText("QuestRoute: gear plan")
local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
close:SetSize(20, 20)
close:SetPoint("TOPRIGHT", 0, 0)
local sub = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
sub:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -4)
sub:SetPoint("RIGHT", f, "RIGHT", -10, 0)
sub:SetJustifyH("LEFT")
local findAll = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
findAll:SetSize(80, 18)
findAll:SetPoint("TOPRIGHT", -24, -6)
findAll:SetText("Find all")
local foot = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
foot:SetJustifyH("LEFT")
foot:SetPoint("RIGHT", f, "RIGHT", -10, 0)
foot:SetText("Find, then Buy, then Confirm (with the price) buys one listing. Each button waits a moment before it can be clicked. Bought items arrive in your mailbox.")

-- ------------------------------------------------------------------- state ---
local list = {}          -- { pick, state, listing = { auctionID, price, link, value }, note }
local byKey = {}         -- itemID -> list entry being searched
local queue = {}         -- itemIDs waiting to be looked up
local pendingBuy         -- { entry, price, money, at }

local function itemKeyFor(id) return AH and AH.MakeItemKey and AH.MakeItemKey(id) end

local rows = {}
local render

local function makeRow(i)
    local r = CreateFrame("Frame", nil, f)
    r:SetHeight(20)
    r:SetPoint("LEFT", 10, 0)
    r:SetPoint("RIGHT", -10, 0)
    if i == 1 then r:SetPoint("TOP", sub, "BOTTOM", 0, -8) else r:SetPoint("TOP", rows[i - 1], "BOTTOM", 0, -2) end
    r.icon = r:CreateTexture(nil, "ARTWORK") r.icon:SetSize(18, 18) r.icon:SetPoint("LEFT")
    r.buy = CreateFrame("Button", nil, r, "UIPanelButtonTemplate")
    r.buy:SetSize(96, 18)
    r.buy:SetPoint("RIGHT")
    r.price = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.price:SetPoint("RIGHT", r.buy, "LEFT", -6, 0)
    r.price:SetJustifyH("RIGHT")
    r.name = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.name:SetPoint("LEFT", r.icon, "RIGHT", 5, 0)
    r.name:SetPoint("RIGHT", r.price, "LEFT", -6, 0)
    r.name:SetJustifyH("LEFT")
    r.name:SetWordWrap(false)
    local hover = CreateFrame("Frame", nil, r)
    hover:SetPoint("TOPLEFT") hover:SetPoint("BOTTOMRIGHT", r.price, "BOTTOMRIGHT")
    hover:EnableMouse(true)
    hover:SetScript("OnEnter", function(self)
        local e = r.entry
        if not e then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        local link = e.listing and e.listing.link or e.pick.item.link
        if link then GameTooltip:SetHyperlink(link) end
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine(format("Planned at %s (%s lowest price)", money(e.pick.item.cost), R.HasPrices and R.HasPrices() or "auction"), 0.7, 0.7, 0.7)
        if e.note then GameTooltip:AddLine(e.note, 1, 0.8, 0.3, true) end
        GameTooltip:Show()
    end)
    hover:SetScript("OnLeave", function() GameTooltip:Hide() end)
    r.buy:SetScript("OnClick", function() if r.entry then R.ShopClick(r.entry) end end)
    rows[i] = r
    return r
end

-- ----------------------------------------------------------------- looking up ---
local function search(e)
    local id = e.pick.item.id
    if not (AH and AH.SendSearchQuery) then e.state, e.note = "error", "This client's auction house can't be searched." return end
    if AH.IsThrottledMessageSystemReady and not AH.IsThrottledMessageSystemReady() then
        table.insert(queue, 1, id)           -- try again in a moment
        return
    end
    local key = itemKeyFor(id)
    if not key then e.state, e.note = "error", "Couldn't make a search for this item." return end
    byKey[id] = e
    e.state, e.listing, e.note, e.tries = "searching", nil, nil, 0
    local ok, err = pcall(AH.SendSearchQuery, key, {}, true)
    if not ok then e.state, e.note = "error", tostring(err) end
end

local function readResults(id)
    local e = byKey[id]
    if not e then return end
    local key = itemKeyFor(id)
    local n = AH.GetNumItemSearchResults and AH.GetNumItemSearchResults(key) or 0
    if secret(n) then e.state, e.note = "error", "Listings are hidden right now." return end
    if AH.HasFullItemSearchResults and not AH.HasFullItemSearchResults(key) and (e.tries or 0) < 3 and AH.RequestMoreItemSearchResults then
        e.tries = (e.tries or 0) + 1
        pcall(AH.RequestMoreItemSearchResults, key)
        return                                 -- ITEM_SEARCH_RESULTS_ADDED brings us back
    end
    byKey[id] = nil
    local it = e.pick.item
    local planned = e.pick.value or it.gain or 0
    local best
    for i = 1, n do
        local ok, info = pcall(AH.GetItemSearchResultInfo, key, i)
        if ok and info and info.buyoutAmount and not secret(info.buyoutAmount) and not info.containsOwnerItem then
            local price = info.buyoutAmount
            local link = info.itemLink or it.link
            -- a listing can carry a different random suffix ("of the Bear"), so score the listing itself
            local value = planned
            if link ~= it.link and R.ValueInPlan and R.gearPlan then
                local ok2, v = pcall(R.ValueInPlan, R.gearPlan, e.pick.key, { link = link, slot = it.slot, cost = price })
                value = ok2 and v or 0
            end
            if value >= planned * R.SHOP_MIN_VALUE and (not best or price < best.price) then
                best = { auctionID = info.auctionID, price = price, link = link, value = value }
            end
        end
    end
    if not best then
        e.state, e.note = "none", n > 0 and "Listed, but not with the stats the plan wants." or "Nobody is selling it right now."
    elseif best.price > it.cost * R.SHOP_MAX_OVER then
        e.state, e.listing = "pricey", best
        e.note = format("Cheapest is %s, well above the %s planned. Check again later.", money(best.price), money(it.cost))
    else
        e.state, e.listing = "found", best
    end
end

-- ------------------------------------------------------------------ buying ---
--- Buy is two clicks: the first arms the button, the second (Confirm) places one buyout.
--- PlaceBid needs your click; QuestRoute never calls it any other way.
R.SHOP_SETTLE = 1.5     -- seconds Buy and Confirm stay greyed after they appear, so a quick double click can't buy
local function settling(e) return (e.state == "found" or e.state == "pricey" or e.state == "confirm")
    and GetTime() - (e.changedAt or 0) < R.SHOP_SETTLE end
function R.ShopClick(e)
    if settling(e) then return end
    if e.state == "found" or e.state == "pricey" then
        if not e.listing then return end
        if e.listing.price > (GetMoney() or 0) then e.note = "Not enough gold." render() return end
        local budget = R.GearSpendable and R.GearSpendable() or GetMoney()
        if e.listing.price > budget then e.note = "Over your budget (see the Gear tab)." end
        e.state = "confirm"
        e.armedAt = GetTime()
    elseif e.state == "confirm" then
        if GetTime() - (e.armedAt or 0) > 10 then e.state = "found" render() return end   -- went stale
        if InCombatLockdown() then return end
        pendingBuy = { entry = e, price = e.listing.price, money = GetMoney(), at = GetTime() }
        e.state = "buying"
        local ok, err = pcall(AH.PlaceBid, e.listing.auctionID, e.listing.price)
        if not ok then e.state, e.note, pendingBuy = "found", "Couldn't buy: " .. tostring(err), nil end
    elseif e.state == "idle" or e.state == "none" or e.state == "error" then
        search(e)
    end
    render()
end

local function bought(e)
    e.state = "bought"
    e.note = "Bought. It's in your mailbox."
    R.boughtSlots[tostring(e.pick.key)] = e.listing and e.listing.link or true
    pendingBuy = nil
    if R.MarkDirty then R.MarkDirty() end
    render()
end

-- --------------------------------------------------------------------- drawing ---
local LABEL = { idle = "Find", searching = "...", found = "Buy", pricey = "Buy", confirm = "|cffff5555Confirm|r",
                buying = "...", bought = "Done", none = "Retry", error = "Retry" }

render = function()
    local spend = R.GearSpendable and R.GearSpendable() or 0
    local left = 0
    for _, e in ipairs(list) do if e.state ~= "bought" then left = left + (e.listing and e.listing.price or e.pick.item.cost) end end
    sub:SetText(format("Budget %s  -  still to buy about %s", money(spend), money(left)))
    for i, e in ipairs(list) do
        local r = rows[i] or makeRow(i)
        r.entry = e
        local it = e.pick.item
        r.icon:SetTexture(it.icon)
        r.name:SetText((e.listing and e.listing.link or it.link or ("item " .. it.id)) ..
            (e.state == "bought" and " |cff33ff33bought|r" or ""))
        local p = e.listing and e.listing.price
        if p then
            local color = p > spend and "|cffff5555" or (p <= it.cost and "|cff33ff33" or "|cffffd100")
            r.price:SetText(color .. money(p) .. "|r")
        else
            r.price:SetText("|cffa0a0a0" .. ((e.state == "none" and "none") or (e.state == "searching" and "looking...") or money(it.cost)) .. "|r")
        end
        if e.state ~= e.lastState then e.lastState, e.changedAt = e.state, GetTime() end
        local label = LABEL[e.state] or "Find"
        if e.state == "confirm" and p and p >= 10000 then label = format("|cffff5555Confirm %dg|r", math.floor(p / 10000)) end
        r.buy:SetText(label)
        local wait = settling(e)
        r.buy:SetEnabled(not wait and e.state ~= "searching" and e.state ~= "buying" and e.state ~= "bought")
        if wait and C_Timer and C_Timer.After then C_Timer.After(R.SHOP_SETTLE + 0.05, function() if f:IsShown() then render() end end) end
        r:Show()
    end
    for i = #list + 1, #rows do rows[i]:Hide() end
    local last = list[#list] and rows[#list] or sub
    foot:ClearAllPoints()
    foot:SetPoint("TOPLEFT", last, "BOTTOMLEFT", 0, -8)
    foot:SetPoint("RIGHT", f, "RIGHT", -10, 0)
    local top, bottom = f:GetTop(), foot:GetBottom()
    f:SetHeight((top and bottom) and (top - bottom + 10) or (60 + 22 * #list))
end
R.ShopList = function() return list end
R.ShopRender = function() if f:IsShown() then render() end end

--- fill the list from the gear plan's "buy now" picks
function R.ShopOpen()
    wipe(list) wipe(byKey) wipe(queue)
    local picks = R.GearPicks and R.GearPicks() or {}
    for _, p in ipairs(picks) do
        if p.kind == "buy" then list[#list + 1] = { pick = p, state = "idle" } end
    end
    f:ClearAllPoints()
    local pos = db().shopPos
    if pos then f:SetPoint(pos[1], UIParent, pos[2], pos[3], pos[4]) else f:SetPoint("LEFT", UIParent, "LEFT", 40, 60) end
    f:Show()
    if #list == 0 then
        sub:SetText(R.GearScan and R.GearScan.state == "done" and "Nothing in your gear plan to buy right now."
            or "Your gear list isn't ready yet (Gear tab).")
    end
    render()
end

findAll:SetScript("OnClick", function()
    for _, e in ipairs(list) do
        if e.state == "idle" or e.state == "none" or e.state == "error" then queue[#queue + 1] = e.pick.item.id end
    end
end)

-- one lookup at a time, as the auction house allows (lookups only read listings)
local tick = 0
f:SetScript("OnUpdate", function(_, dt)
    tick = tick + dt
    if tick < 0.5 then return end
    tick = 0
    if pendingBuy and GetTime() - pendingBuy.at > 10 then          -- no answer: let the player look again
        pendingBuy.entry.state, pendingBuy.entry.note = "idle", "No answer from the auction house. Find it again."
        pendingBuy = nil
        render()
    end
    for _, e in ipairs(list) do
        if e.state == "confirm" and GetTime() - (e.armedAt or 0) > 10 then e.state = "found" render() end
    end
    if next(byKey) or #queue == 0 then return end
    local id = table.remove(queue, 1)
    for _, e in ipairs(list) do if e.pick.item.id == id then search(e) render() break end end
end)

-- ---------------------------------------------------------------------- events ---
local ev = CreateFrame("Frame")
for _, name in ipairs({ "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED", "ITEM_SEARCH_RESULTS_UPDATED", "ITEM_SEARCH_RESULTS_ADDED",
                        "UI_ERROR_MESSAGE", "PLAYER_MONEY", "PLAYER_EQUIPMENT_CHANGED" }) do
    pcall(ev.RegisterEvent, ev, name)
end
pcall(ev.RegisterEvent, ev, "AUCTION_HOUSE_PURCHASE_COMPLETED")
ev:SetScript("OnEvent", function(_, event, a, b)
    if event == "AUCTION_HOUSE_SHOW" then
        if db().shop ~= false then R.ShopOpen() end
    elseif event == "AUCTION_HOUSE_CLOSED" then
        f:Hide() wipe(queue) wipe(byKey) pendingBuy = nil
    elseif event == "ITEM_SEARCH_RESULTS_UPDATED" or event == "ITEM_SEARCH_RESULTS_ADDED" then
        if secret(a) then return end
        local id = type(a) == "table" and a.itemID
        if event == "ITEM_SEARCH_RESULTS_ADDED" then   -- this event carries no key: finish whatever is open
            for k in pairs(byKey) do id = k break end
        end
        if id and byKey[id] then pcall(readResults, id) render() end
    elseif event == "PLAYER_MONEY" then
        if pendingBuy and (pendingBuy.money - (GetMoney() or 0)) >= pendingBuy.price * 0.99 then bought(pendingBuy.entry) end
    elseif event == "AUCTION_HOUSE_PURCHASE_COMPLETED" then
        if pendingBuy and not secret(a) and pendingBuy.entry.listing and a == pendingBuy.entry.listing.auctionID then bought(pendingBuy.entry) end
    elseif event == "UI_ERROR_MESSAGE" then
        if pendingBuy and not secret(b) and type(b) == "string" then
            for _, k in ipairs({ "ERR_AUCTION_DATABASE_ERROR", "ERR_AUCTION_HIGHER_BID", "ERR_ITEM_NOT_FOUND",
                                 "ERR_AUCTION_BID_OWN", "ERR_NOT_ENOUGH_MONEY", "ERR_ITEM_MAX_COUNT" }) do
                if _G[k] and b == _G[k] then
                    local e = pendingBuy.entry
                    e.state, e.note = "idle", "Couldn't buy: " .. b .. " Find it again."
                    e.listing = nil
                    pendingBuy = nil
                    render()
                    return
                end
            end
        end
    elseif event == "PLAYER_EQUIPMENT_CHANGED" then
        -- you put something on: that slot is no longer waiting on a purchase
        if not secret(a) and a then R.boughtSlots[tostring(a)] = nil end
    end
end)
