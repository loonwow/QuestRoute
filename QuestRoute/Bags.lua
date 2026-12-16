-- QuestRoute bag cleanup: what in your bags you can safely get rid of, and how.
--
--   delete   quest items whose quests are all done (and that start no quest you haven't done)
--   vendor   gray junk; soulbound gear worse than what you wear; food, drink and potions you have outgrown
--   AH       tradeable gear you won't use that sells for much more on the auction house (TradeSkillMaster price)
--
-- Kept, never listed: anything a quest you have or can still pick up needs, items that start a quest, trade goods
-- (crafting materials), bags, keys and your hearthstone. It only reads your bags: deleting and selling is yours to do.
local ADDON, R = ...
-- this client has C_Item.GetItemInfo; older ones the global GetItemInfo
local function ItemInfo(i) return ((C_Item and C_Item.GetItemInfo) or GetItemInfo)(i) end
local floor, max, min = math.floor, math.max, math.min

local CLASS_CONSUMABLE, CLASS_CONTAINER, CLASS_WEAPON, CLASS_ARMOR, CLASS_TRADEGOODS, CLASS_QUEST, CLASS_KEY = 0, 1, 2, 4, 7, 12, 13
local KEEP = { [6948] = true }                    -- Hearthstone
R.OUTGROWN_FOOD, R.OUTGROWN_POTION = 15, 20         -- levels below you before food / potions count as outgrown
R.AH_MULTIPLE = 3                                   -- the AH must pay this many times the vendor price

local function Q(name) return QuestieLoader and QuestieLoader:ImportModule(name) end

local function questDone(id)
    if C_QuestLog and C_QuestLog.IsQuestFlaggedCompleted then
        local ok, v = pcall(C_QuestLog.IsQuestFlaggedCompleted, id)
        if ok then return v end
    end
    local c = Questie and Questie.db and Questie.db.char and Questie.db.char.complete
    return c and c[id] and true or false
end

-- quests that still need this item: in your log, available to you, or not done yet (and doable)
local function stillNeeded(itemId)
    local DB = Q("QuestieDB")
    if not (DB and DB.QueryItemSingle) then return true end            -- can't tell: keep it
    local log = Q("QuestLogCache") and Q("QuestLogCache").questLog_DO_NOT_MODIFY or {}
    local avail = Q("AvailableQuests") and Q("AvailableQuests").__availableQuests or {}
    local ok1, starts = pcall(DB.QueryItemSingle, itemId, "startQuest")
    if ok1 and starts and starts > 0 and not questDone(starts) then return true, "starts a quest" end
    local ok2, related = pcall(DB.QueryItemSingle, itemId, "relatedQuests")
    related = ok2 and related or nil
    -- also: any quest in your log that asks for it
    for questId in pairs(log) do
        local q = DB.GetQuest(questId)
        if q then
            for _, it in pairs(q.objectives and q.objectives[3] or {}) do if it[1] == itemId then return true, q.name end end
            for _, it in pairs(q.requiredSourceItems or {}) do if it == itemId then return true, q.name end end
            if q.sourceItemId == itemId then return true, q.name end
        end
    end
    if not related then return nil end                                  -- no quest knows this item
    for _, questId in pairs(related) do
        if log[questId] or avail[questId] then
            local q = DB.GetQuest(questId)
            return true, q and q.name or "a quest"
        end
    end
    for _, questId in pairs(related) do
        if not questDone(questId) then
            local okd, doable = pcall(DB.IsDoable, questId)
            if okd and doable then return true, "a quest you haven't done" end
        end
    end
    return false
end

local function tsmValue(id)
    if not (TSM_API and TSM_API.GetCustomPriceValue) then return nil end
    local ok, v = pcall(TSM_API.GetCustomPriceValue, "DBMinBuyout", "i:" .. id)
    if ok and type(v) == "number" and v > 0 then return v end
end

-- true when you would not wear it: worse than what you have, or not for your class; nil when it can't be told
local function worseThanWorn(link)
    local ratio, why = R.CompareToWorn(link)
    local worse
    if ratio then worse = ratio < 1 elseif why == "unusable" then worse = true end
    if worse and R.WithOtherSpec then
        -- gear for your other spec (Holy set while you're Ret, and the other way round) is never junk
        local other = R.WithOtherSpec(R.CompareToWorn, link)
        if other and other >= 0.97 then return false end
    end
    return worse
end

--- everything worth clearing: { bag, slot, id, link, icon, count, action, why, value }, and free / total slots
function R.BagCleanup()
    local nslots = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots
    local info = C_Container and C_Container.GetContainerItemInfo
    local out, free, total = {}, 0, 0
    if not (nslots and info) then return out, 0, 0 end
    local lvl = UnitLevel("player")
    for bag = 0, 4 do
        local n = nslots(bag) or 0
        total = total + n
        for slot = 1, n do
            local i = info(bag, slot)
            if not i then
                free = free + 1
            elseif not KEEP[i.itemID] then
                local id, link, count = i.itemID, i.hyperlink, i.stackCount or 1
                local name, _, quality, _, reqLevel, _, _, _, equipLoc, icon, sell, classID, subClassID, bind = ItemInfo(id)
                if name then
                    local vendor = (sell or 0) * count
                    local e = { bag = bag, slot = slot, id = id, link = link or name, icon = icon or i.iconFileID, count = count }
                    local needed, forWhat = stillNeeded(id)
                    if needed then
                        -- keep: a quest wants it
                    elseif quality == 0 then
                        e.action, e.why, e.value = "vendor", "junk", vendor
                    elseif (classID == CLASS_WEAPON or classID == CLASS_ARMOR) and equipLoc ~= "" then
                        local worse = worseThanWorn(link or ("item:" .. id))
                        if worse then
                            local ah = (not i.isBound) and tsmValue(id)
                            if ah and ah > max(vendor, 1) * R.AH_MULTIPLE then
                                e.action, e.why, e.value = "ah", "you won't wear it", ah * count
                            else
                                e.action, e.why, e.value = "vendor", "worse than what you wear", vendor
                            end
                        end
                    elseif needed == false and classID ~= CLASS_TRADEGOODS and classID ~= CLASS_CONSUMABLE
                           and classID ~= CLASS_CONTAINER and classID ~= CLASS_KEY then
                        -- a quest item (every quest that uses it is done; unknown quest items are kept)
                        e.action, e.why, e.value = (vendor > 0) and "vendor" or "delete", "its quests are done", vendor
                    elseif classID == CLASS_CONSUMABLE and reqLevel and reqLevel > 0 then
                        local lag = (subClassID == 5) and R.OUTGROWN_FOOD or (subClassID == 1 or subClassID == 2 or subClassID == 3) and R.OUTGROWN_POTION
                        if lag and reqLevel <= lvl - lag then e.action, e.why, e.value = "vendor", "outgrown", vendor end
                    end
                    if e.action then out[#out + 1] = e end
                end
            end
        end
    end
    local rank = { delete = 0, vendor = 1, ah = 2 }
    table.sort(out, function(a, b)
        if a.action ~= b.action then return rank[a.action] < rank[b.action] end
        return (a.value or 0) < (b.value or 0)
    end)
    return out, free, total
end

-- (shown in the panel's Bags tab, UI.lua; it redraws when your bags change)
local ev = CreateFrame("Frame")
ev:RegisterEvent("BAG_UPDATE_DELAYED")
ev:SetScript("OnEvent", function() if R.BagsChanged and not InCombatLockdown() then R.BagsChanged() end end)

--- a tip for the route panel: when bags are getting full and there is something to clear
local tipCache = { at = -1e9 }
function R.BagsTip()
    if InCombatLockdown() then return tipCache.text end
    if GetTime() - tipCache.at < 20 then return tipCache.text end
    local list, free = R.BagCleanup()
    tipCache.at = GetTime()
    tipCache.text = (#list > 0 and free <= 6)
        and format("|cffffaa33Bags:|r %d free, %d items to clear  |cff707070/qroute bags|r", free, #list) or nil
    return tipCache.text
end
