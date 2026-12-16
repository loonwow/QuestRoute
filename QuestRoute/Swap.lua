-- Spec swap checklist: the best gear you already own (worn, bags, bank) for each of your specs, and what to change.
-- Bank contents: QuestRoute's own copy from the last time you opened the bank (else Bagnon's saved copy).
-- Lists only: it never moves or equips anything.
local ADDON, R = ...
local format = string.format

local SPECS = { PALADIN = { "Retribution", "Holy" } }
local GEAR_SLOTS = { 1, 2, 3, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18 }
local SLOT_FOR = {
    INVTYPE_HEAD = { 1 }, INVTYPE_NECK = { 2 }, INVTYPE_SHOULDER = { 3 }, INVTYPE_CHEST = { 5 }, INVTYPE_ROBE = { 5 },
    INVTYPE_WAIST = { 6 }, INVTYPE_LEGS = { 7 }, INVTYPE_FEET = { 8 }, INVTYPE_WRIST = { 9 }, INVTYPE_HAND = { 10 },
    INVTYPE_FINGER = { 11, 12 }, INVTYPE_TRINKET = { 13, 14 }, INVTYPE_CLOAK = { 15 },
    INVTYPE_WEAPON = { 16, 17 }, INVTYPE_2HWEAPON = { 16 }, INVTYPE_WEAPONMAINHAND = { 16 }, INVTYPE_WEAPONOFFHAND = { 17 },
    INVTYPE_SHIELD = { 17 }, INVTYPE_HOLDABLE = { 17 }, INVTYPE_RANGED = { 18 }, INVTYPE_RANGEDRIGHT = { 18 },
    INVTYPE_RELIC = { 18 }, INVTYPE_THROWN = { 18 },
}
local function GetInfo(l) return ((C_Item and C_Item.GetItemInfo) or GetItemInfo)(l) end

-- ------------------------------------------------------------------ what you own ---
-- QuestRoute's own copy of your bank: saved each time you have the bank open (no other addon needed)
local function saveBank()
    if not QuestRouteCharDB then return end
    local nslots = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots
    local link = (C_Container and C_Container.GetContainerItemLink) or GetContainerItemLink
    if not (nslots and link) then return end
    local items = {}
    local bags = { BANK_CONTAINER or -1 }
    local first = (NUM_BAG_SLOTS or 4) + 1
    for b = first, first + (NUM_BANKBAGSLOTS or 6) - 1 do bags[#bags + 1] = b end
    for _, bag in ipairs(bags) do
        for slot = 1, (nslots(bag) or 0) do
            local l = link(bag, slot)
            if l then items[#items + 1] = l end
        end
    end
    QuestRouteCharDB.bank = { t = time(), items = items }
end
local bankOpen = false
local bev = CreateFrame("Frame")
bev:RegisterEvent("BANKFRAME_OPENED")
bev:RegisterEvent("BANKFRAME_CLOSED")
bev:RegisterEvent("PLAYERBANKSLOTS_CHANGED")
bev:RegisterEvent("BAG_UPDATE_DELAYED")
bev:SetScript("OnEvent", function(_, e)
    if e == "BANKFRAME_OPENED" then bankOpen = true saveBank()
    elseif e == "BANKFRAME_CLOSED" then bankOpen = false
    elseif bankOpen then saveBank() end
end)

--- your bank: QuestRoute's own copy, else Bagnon's saved copy: { link, where = "bank" }, and whether there is a copy
local function bankItems()
    local out = {}
    local own = QuestRouteCharDB and QuestRouteCharDB.bank
    if type(own) == "table" and type(own.items) == "table" then
        for _, l in ipairs(own.items) do out[#out + 1] = { link = l, where = "bank" } end
        return out, true
    end
    local B = rawget(_G, "BrotherBags")
    if type(B) ~= "table" then return out, nil end
    local me = UnitName("player")
    local _, class = UnitClass("player")
    local mine
    for realm, chars in pairs(B) do
        if type(chars) == "table" and realm ~= "account" then
            for id, cache in pairs(chars) do
                if type(id) == "string" and type(cache) == "table" and (id == me or id:sub(1, #me + 1) == me .. " ")
                   and (not cache.class or cache.class == class) then
                    mine = cache
                end
            end
        end
    end
    if not mine then return out, nil end
    local found = false
    for bag, data in pairs(mine) do
        -- bags 0-4 (and the keyring) are your own bags, which the game tells us directly; the rest is bank
        if type(bag) == "number" and (bag < 0 and bag ~= -2 or bag > 4) and type(data) == "table" and type(data.items) == "table" then
            found = true
            for _, v in pairs(data.items) do
                if type(v) == "string" then
                    local payload = v:match("^([%d:]+)")
                    if payload then out[#out + 1] = { link = "item:" .. payload, where = "bank" } end
                end
            end
        end
    end
    return out, found
end

--- everything you could wear: worn, in your bags, in your bank
function R.OwnedGear()
    local out = {}
    for _, slot in ipairs(GEAR_SLOTS) do
        local l = GetInventoryItemLink("player", slot)
        if l then out[#out + 1] = { link = l, where = "worn", slot = slot } end
    end
    local nslots = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots
    local info = C_Container and C_Container.GetContainerItemInfo
    for bag = 0, 4 do
        for slot = 1, (nslots and nslots(bag) or 0) do
            local i = info and info(bag, slot)
            local l = i and i.hyperlink
            if l then out[#out + 1] = { link = l, where = "bags", bag = bag, bagSlot = slot } end
        end
    end
    local bank, hasBank = bankItems()
    for _, b in ipairs(bank) do out[#out + 1] = b end
    return out, hasBank
end

-- ------------------------------------------------------------------ the best set ---
--- the best set of what you own for a spec: { [slot] = owned entry with .score }
function R.BestOwnedSet(spec)
    local w = R.SpecWeights and R.SpecWeights(spec)
    if not w then return nil end
    local owned = R.OwnedGear()
    local cands = {}
    for _, o in ipairs(owned) do
        local _, _, _, _, minLevel, _, _, _, equipLoc, _, _, classID, subClassID = GetInfo(o.link)
        local slots = equipLoc and SLOT_FOR[equipLoc]
        if slots and (minLevel or 0) <= UnitLevel("player")
           and R.WithWeights(w, R.CanUse, classID, subClassID, equipLoc) then
            local score = R.WithWeights(w, R.ItemScore, o.link)
            if score then
                o.score, o.equipLoc = score, equipLoc
                cands[#cands + 1] = o
            end
        end
    end
    table.sort(cands, function(a, b) return a.score > b.score end)
    local set, used = {}, {}
    local function take(slot, o) set[slot] = o used[o] = true end
    for _, slot in ipairs({ 1, 2, 3, 5, 6, 7, 8, 9, 10, 15, 18, 11, 12, 13, 14 }) do
        for _, o in ipairs(cands) do
            if not used[o] then
                local ok = false
                for _, s in ipairs(SLOT_FOR[o.equipLoc]) do if s == slot then ok = true end end
                if ok then take(slot, o) break end
            end
        end
    end
    -- hands: a two-hander, or the best main hand plus off hand, whichever adds up to more
    local best2h, bestMH, bestOH
    for _, o in ipairs(cands) do
        if not used[o] then
            if o.equipLoc == "INVTYPE_2HWEAPON" then best2h = best2h or o
            elseif (o.equipLoc == "INVTYPE_WEAPON" or o.equipLoc == "INVTYPE_WEAPONMAINHAND") and not bestMH then bestMH = o
            end
        end
    end
    for _, o in ipairs(cands) do
        if not used[o] and o ~= bestMH and (o.equipLoc == "INVTYPE_SHIELD" or o.equipLoc == "INVTYPE_HOLDABLE"
           or o.equipLoc == "INVTYPE_WEAPONOFFHAND") then bestOH = bestOH or o end
    end
    local pair = (bestMH and bestMH.score or 0) + (bestOH and bestOH.score or 0)
    if best2h and best2h.score >= pair then take(16, best2h)
    else
        if bestMH then take(16, bestMH) end
        if bestOH then take(17, bestOH) end
    end
    return set, w
end

--- what to change for a spec: { slot, item = owned entry, worn = link or nil }, plus whether a bank copy exists
function R.SwapList(spec)
    local set, w = R.BestOwnedSet(spec)
    if not set then return {}, nil end
    local out = {}
    local wornIs2h
    local wl16 = GetInventoryItemLink("player", 16)
    if wl16 then local _, _, _, _, _, _, _, _, loc = GetInfo(wl16) wornIs2h = loc == "INVTYPE_2HWEAPON" end
    for _, slot in ipairs(GEAR_SLOTS) do
        local o = set[slot]
        if o and o.where ~= "worn" then
            out[#out + 1] = { slot = slot, item = o, worn = GetInventoryItemLink("player", slot) }
        elseif o and o.where == "worn" and o.slot ~= slot then
            out[#out + 1] = { slot = slot, item = o, worn = GetInventoryItemLink("player", slot), moved = true }
        end
    end
    local _, hasBank = bankItems()
    return out, hasBank, w
end

--- your other spec (Ret <-> Holy), or nil
function R.OtherSpec()
    local _, class = UnitClass("player")
    local specs = SPECS[class]
    local mine = R.MySpec and R.MySpec()
    if not (specs and mine) then return nil end
    for _, s in ipairs(specs) do if s ~= mine then return s end end
end

-- after a respec, say once in chat how many swaps there are
local lastSpec
local ev = CreateFrame("Frame")
ev:RegisterEvent("PLAYER_ENTERING_WORLD")
ev:RegisterEvent("CHARACTER_POINTS_CHANGED")
pcall(ev.RegisterEvent, ev, "PLAYER_TALENT_UPDATE")
ev:SetScript("OnEvent", function(_, event)
    C_Timer.After(2, function()
        local spec = R.MySpec and R.MySpec()
        if event == "PLAYER_ENTERING_WORLD" or not lastSpec then lastSpec = spec return end
        if spec and spec ~= lastSpec then
            lastSpec = spec
            local ok, list = pcall(R.SwapList, spec)
            if ok and list and #list > 0 then
                print(format("|cffffd100QuestRoute:|r now %s. %d gear swap%s from your bags and bank: Gear tab > Swap, or /qroute swap",
                    spec, #list, #list > 1 and "s" or ""))
            end
        end
    end)
end)
