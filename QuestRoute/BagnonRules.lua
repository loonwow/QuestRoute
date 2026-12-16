-- QuestRoute filters for Bagnon's side tabs: "Upgrades" (gear in your bags or bank that beats what you wear)
-- and "Clear" (what the Bags tab says you can vendor, sell or delete).
-- To show them: right-click one of Bagnon's side tabs, then tick them under the installed filters.
-- They only choose which items Bagnon shows. Nothing is moved, sold or equipped.
local ADDON, R = ...

local upgradeCache = {}        -- link -> true / false (left out while an item is still loading)
local clearSet, clearDirty = {}, true

local function wipeCaches()
    wipe(upgradeCache)
    clearDirty = true
end

local function isUpgrade(link)
    if not link then return false end
    local v = upgradeCache[link]
    if v ~= nil then return v end
    local ratio, slot, minLevel = R.CompareToWorn(link)
    if ratio == nil and slot == "loading" then return false end      -- try again on the next redraw
    v = (ratio and ratio >= (R.GEAR_MIN_UPGRADE or 1.03) and (minLevel or 0) <= UnitLevel("player")) and true or false
    upgradeCache[link] = v
    return v
end

local function clearable(bag, slot)
    if clearDirty and not InCombatLockdown() then
        wipe(clearSet)
        local ok, list = pcall(R.BagCleanup)
        if ok and list then
            for _, e in ipairs(list) do clearSet[e.bag * 1000 + e.slot] = e.action end
        end
        clearDirty = false
    end
    return clearSet[bag * 1000 + slot] ~= nil
end

local function register()
    local B = rawget(_G, "Bagnon") or rawget(_G, "Bagnonium")
    local Rules = type(B) == "table" and B.Rules
    if not (Rules and Rules.Register and Rules.Get) then return end
    if not Rules:Get("questroute-upgrades") then
        pcall(Rules.Register, Rules, {
            id = "questroute-upgrades", title = "QuestRoute: Upgrades",
            icon = "Interface\\Icons\\Spell_ChargePositive",
            filter = function(frame, bag, slot, family, info)
                return info and info.hyperlink and isUpgrade(info.hyperlink) or false
            end,
        })
    end
    if not Rules:Get("questroute-clear") then
        pcall(Rules.Register, Rules, {
            id = "questroute-clear", title = "QuestRoute: Clear",
            icon = "Interface\\Icons\\INV_Misc_Coin_02",
            filter = function(frame, bag, slot, family, info)
                -- your own bags only (the Bags tab doesn't look at the bank)
                if not (info and info.itemID and type(bag) == "number" and bag >= 0 and bag <= 4 and slot) then return false end
                if frame and frame.IsCached and frame:IsCached() then return false end
                return clearable(bag, slot)
            end,
        })
    end
end

local ev = CreateFrame("Frame")
for _, e in ipairs({ "PLAYER_LOGIN", "BAG_UPDATE_DELAYED", "PLAYER_EQUIPMENT_CHANGED", "PLAYER_LEVEL_UP",
                     "ACTIVE_TALENT_GROUP_CHANGED", "CHARACTER_POINTS_CHANGED", "QUEST_TURNED_IN" }) do
    pcall(ev.RegisterEvent, ev, e)
end
ev:SetScript("OnEvent", function(_, e)
    if e == "PLAYER_LOGIN" then pcall(register) end
    wipeCaches()
end)
