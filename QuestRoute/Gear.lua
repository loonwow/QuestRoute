-- QuestRoute gear: upgrades worth buying on the auction house, before you get there.
--
--   which items   the ones your TradeSkillMaster data has seen on your auction house (GearItems.lua)
--   is it better  RestedXP's speedrunner stat weights for your class, spec and level (Score.lua), against
--                 what you are wearing now
--   what it costs TradeSkillMaster's current lowest buyout (DBMinBuyout), against your gold minus a reserve
--
-- It only reads: prices, your gear and your gold. Buying is yours to do at the auction house (RestedXP's own
-- auction house scan can search for an item there). Nothing runs in combat.
local ADDON, R = ...
local format, floor, max, min = string.format, math.floor, math.max, math.min
-- this client has C_Item.GetItemInfo; older ones the global GetItemInfo
local function ItemInfo(i) return ((C_Item and C_Item.GetItemInfo) or GetItemInfo)(i) end
local floor, max, min = math.floor, math.max, math.min

R.GEAR_LEVELS_BELOW, R.GEAR_LEVELS_ABOVE = 10, 3
R.GEAR_MIN_UPGRADE = 1.03          -- at least 3% better than what you wear
R.GEAR_PER_FRAME = 8

local scan = { state = "idle", results = {}, done = 0, total = 0 }
R.GearScan = scan

local function reserve() return ((QuestRouteDB and QuestRouteDB.gearReserve) or 10) * 10000 end

-- what is missing for the gear list, if anything
-- auction prices: TradeSkillMaster first (with its desktop app the data is near-live), else Auctionator (prices from
-- your own scans at the auction house)
local function auctionator()
    local A = rawget(_G, "Auctionator")
    return A and A.API and A.API.v1 and A.API.v1.GetAuctionPriceByItemID and A.API.v1 or nil
end
function R.HasPrices()
    return (TSM_API and TSM_API.GetCustomPriceValue) and "TradeSkillMaster" or (auctionator() and "Auctionator") or nil
end
function R.GearReady()
    if not R.HasPrices() then return false, "no auction prices: install TradeSkillMaster or Auctionator" end
    if not R.Weights() then return false, "no stat weights for your class and level (they come with RestedXP)" end
    return true
end

--- the price source: the lowest listing now (default), or TSM's market value, which one odd listing can't skew
function R.GearPriceSource()
    return (QuestRouteDB and QuestRouteDB.gearPrice == "market") and "DBMarket" or "DBMinBuyout"
end
local function price(id, source)
    if TSM_API and TSM_API.GetCustomPriceValue then
        local ok, v = pcall(TSM_API.GetCustomPriceValue, source or R.GearPriceSource(), "i:" .. id)
        if ok and type(v) == "number" and v > 0 then return v end
        return nil
    end
    local A = auctionator()
    if A then
        local ok, v = pcall(A.GetAuctionPriceByItemID, "QuestRoute", id)
        if ok and type(v) == "number" and v > 0 then return v end
    end
end

R.GearPrice = price
-- ------------------------------------------------------------- other sources ---
-- Upgrades you'll get anyway: rewards of quests already in your log. A slot a quest will fill
-- isn't worth gold. Read through the game's quest log API by quest ID (no clicking, no selecting).
local rewardCache, rewardAt = nil, -1e9
function R.QuestRewardUpgrades()
    if rewardCache and GetTime() - rewardAt < 30 then return rewardCache end
    local out = {}
    local QL = C_QuestLog
    if not (QL and QL.GetNumQuestLogEntries and QL.GetInfo and GetQuestLogItemLink) then rewardCache = out return out end
    for i = 1, QL.GetNumQuestLogEntries() do
        local ok, info = pcall(QL.GetInfo, i)
        local qid = ok and info and not info.isHeader and info.questID
        if qid and info.level and info.level > 0 and info.level < UnitLevel("player") - 10 then qid = nil end   -- far below you: no upgrade there
        if qid then
            for _, kind in ipairs({ "reward", "choice" }) do
                local count = kind == "reward" and GetNumQuestLogRewards or GetNumQuestLogChoices
                local okN, n = pcall(count, qid)
                for j = 1, (okN and tonumber(n) or 0) do
                    local okL, link = pcall(GetQuestLogItemLink, kind, j, qid)
                    if okL and type(link) == "string" then
                        local ratio, slot, _, gain = R.CompareToWorn(link)
                        if ratio and ratio >= R.GEAR_MIN_UPGRADE then
                            local k = tostring(slot)
                            if not out[k] or gain > out[k].gain then
                                out[k] = { link = link, gain = gain, quest = info.title, questID = qid, choice = kind == "choice" }
                            end
                        end
                    end
                end
            end
        end
    end
    -- quests you haven't taken yet but the route will have you pick up in this zone, whose rewards you've already
    -- seen (their quest window was open once): their gear counts too, so you don't buy what a quest here gives
    local seen = QuestRouteDB and QuestRouteDB.rewardsSeen
    local here = R.PlayerZone and R.PlayerZone()
    if seen and here and R.lastSteps then
        for _, st in ipairs(R.lastSteps) do
            local p = st.kind == "pickup" and st.points and st.points[1]
            local e = p and seen[st.questId]
            if e and e.items and R.ZoneOf and R.ZoneOf(p[4]) == here then
                for _, id in ipairs(e.items) do
                    local link = "item:" .. id
                    local ratio, slot, _, gain = R.CompareToWorn(link)
                    if ratio and ratio >= R.GEAR_MIN_UPGRADE then
                        local k = tostring(slot)
                        if not out[k] or gain > out[k].gain then
                            out[k] = { link = link, gain = gain, quest = st.name or ("quest " .. st.questId), questID = st.questId,
                                       choice = true, notTaken = true }
                        end
                    end
                end
            end
        end
    end
    rewardCache, rewardAt = out, GetTime()
    return out
end

--- where else an item comes from (Questie's database): "Drops from Boss (Zone)", for the tooltip
local sourceCache = {}
function R.ItemSources(id)
    if sourceCache[id] ~= nil then return sourceCache[id] or nil end
    local DB = QuestieLoader and QuestieLoader:ImportModule("QuestieDB")
    local text = false
    if DB and DB.QueryItemSingle and DB.QueryNPCSingle then
        local ok, npcs = pcall(DB.QueryItemSingle, id, "npcDrops")
        local names = {}
        for _, npc in ipairs(ok and type(npcs) == "table" and npcs or {}) do
            local okN, name = pcall(DB.QueryNPCSingle, npc, "name")
            local okZ, zone = pcall(DB.QueryNPCSingle, npc, "zoneID")
            if okN and name then
                local z = okZ and zone and R.ZoneName and R.ZoneName(zone)
                names[#names + 1] = name .. ((z and z ~= "") and (" (" .. z .. ")") or "")
                if #names >= 2 then break end
            end
        end
        if #names > 0 then
            text = "Drops from " .. table.concat(names, ", ") .. (#npcs > 2 and format(" and %d more", #npcs - 2) or "")
        end
    end
    sourceCache[id] = text
    return text or nil
end

-- best upgrade ratio this item gives over what you wear (nil if none)
local function upgrade(link)
    local ratio, slot, _, gain, empty = R.CompareToWorn(link)
    if ratio and ratio >= R.GEAR_MIN_UPGRADE then return ratio, slot, gain, empty end
    return nil, nil, nil, nil, (not ratio) and slot or nil    -- slot holds the reason when there's no ratio
end

local queue, retries, again, cands = {}, {}, {}, {}
local Instant = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant
local NO_SLOT = { INVTYPE_BAG = true, INVTYPE_AMMO = true, INVTYPE_QUIVER = true, INVTYPE_THROWN = false, INVTYPE_NON_EQUIP_IGNORE = true }
-- the level an item needs, from Questie's item data (no game lookup): nil when it doesn't know
local function requiredLevel(id)
    local DB = QuestieLoader and QuestieLoader:ImportModule("QuestieDB")
    if not (DB and DB.QueryItemSingle) then return nil end
    local ok, v = pcall(DB.QueryItemSingle, id, "requiredLevel")
    if ok and type(v) == "number" then return v end
end
-- Cheap tests first, so the game is only asked to load the few items that could matter: listed on the auction house,
-- something you can wear, and (when Questie knows it) a level in your range.
local function worthLoading(id, lvl)
    if not price(id) then return false end
    if Instant then
        local _, _, _, equipLoc, _, classID, subID = Instant(id)
        if not equipLoc or equipLoc == "" or NO_SLOT[equipLoc] then return false end
        -- something your class can't use at all (plate on a cloth wearer, a weapon type it can't hold)
        if R.CanUse and classID and subID then
            local okc, can = pcall(R.CanUse, classID, subID, equipLoc)
            if okc and can == false then return false end
        end
    end
    local need = requiredLevel(id)
    if need and (need > lvl + R.GEAR_LEVELS_ABOVE or need < lvl - R.GEAR_LEVELS_BELOW) then return false end
    return true
end
R.GearWorthLoading = worthLoading

local LOADS_PER_FRAME = 2      -- how many items the game is asked to load in one frame
local FILTER_PER_STEP = 250
local function step()
    local lvl = UnitLevel("player")
    if scan.phase == "filter" then
        -- pass 1: the cheap tests over the whole list; what's left is the real work, and the count shown is that
        local n = 0
        while n < FILTER_PER_STEP and #queue > 0 do
            n = n + 1
            local id = table.remove(queue)
            if worthLoading(id, lvl) then cands[#cands + 1] = id end
        end
        scan.done = scan.total0 - #queue
        if #queue == 0 then
            for i = #cands, 1, -1 do queue[#queue + 1] = cands[i] end
            scan.phase, scan.done, scan.total = "load", 0, #cands
        end
        return
    end
    local n, loads = 0, 0
    while n < R.GEAR_PER_FRAME and #queue > 0 do
        n = n + 1
        local id = table.remove(queue)
        scan.done = scan.done + 1
        if worthLoading(id, lvl) then
            local name, link, quality, _, minLevel, _, _, _, equipLoc, icon, _, _, _, bind = ItemInfo(id)
            if not name then
                -- not in the game's item cache yet: ask for it (a few per frame) and look again at the end
                retries[id] = (retries[id] or 0) + 1
                if retries[id] <= 3 then
                    if loads < LOADS_PER_FRAME and C_Item and C_Item.RequestLoadItemDataByID then
                        loads = loads + 1
                        C_Item.RequestLoadItemDataByID(id)
                    end
                    again[#again + 1] = id
                    scan.done = scan.done - 1
                end
            elseif equipLoc and equipLoc ~= "" and equipLoc ~= "INVTYPE_BAG" and equipLoc ~= "INVTYPE_AMMO"
                   and (quality or 0) >= 2 and bind ~= 1
                   and (minLevel or 0) <= lvl + R.GEAR_LEVELS_ABOVE and (minLevel or 0) >= lvl - R.GEAR_LEVELS_BELOW then
                local cost = price(id)
                if cost then
                    local ratio, slot, gain, empty, why = upgrade(link)
                    if why == "loading" then
                        -- this item or what you wear isn't loaded yet: look again later instead of guessing
                        retries[id] = (retries[id] or 0) + 1
                        if retries[id] <= 5 then again[#again + 1] = id scan.done = scan.done - 1 end
                    elseif ratio then
                        scan.results[#scan.results + 1] = { id = id, link = link, icon = icon, ratio = ratio, slot = slot,
                            gain = max(0.01, gain or 0), empty = empty,
                            equipLoc = equipLoc, cost = cost, minLevel = minLevel or 0 }
                    end
                end
            end
        end
    end
    if #queue == 0 and #again > 0 then
        -- the ones that weren't loaded yet: a short wait, then another pass
        scan.waitUntil = scan.waitUntil or (GetTime() + 1)
        if GetTime() >= scan.waitUntil then
            for i = 1, #again do queue[#queue + 1] = again[i] end
            wipe(again)
            scan.waitUntil = nil
        end
        return
    end
    if #queue == 0 then
        table.sort(scan.results, function(a, b) return a.ratio > b.ratio end)
        scan.state, scan.at = "done", GetTime()
        if R.GearChanged then R.GearChanged() end
        return true
    end
end

local runner = CreateFrame("Frame")
runner:Hide()
local runAcc = 0
runner:SetScript("OnUpdate", function(self, dt)
    runAcc = runAcc + (dt or 0)
    if runAcc < 0.05 then return end                   -- a gentle pace: about 20 steps a second
    runAcc = 0
    if InCombatLockdown() then return end              -- pause during fights
    local ok, finished = pcall(step)
    if not ok then                                     -- stop at the first error instead of repeating it
        self:Hide()
        scan.state, scan.why = "blocked", "error: " .. tostring(finished)
        return
    end
    if finished then self:Hide() end
end)

function R.GearStart()
    local ok, why = R.GearReady()
    if not ok then scan.state, scan.why = "blocked", why return false, why end
    wipe(queue) wipe(retries) wipe(again) wipe(cands)
    scan.waitUntil = nil
    R.GearOwnedReset()
    for i = 1, #(R.GEAR_IDS or {}) do queue[i] = R.GEAR_IDS[i] end
    scan.results, scan.done, scan.total, scan.state, scan.why = {}, 0, #queue, "scanning", nil
    scan.phase, scan.total0 = "filter", #queue
    scan.level = UnitLevel("player")
    scan.spec = R.MySpec and R.MySpec()
    runner:Show()
    return true
end

--- the shopping list, planned as one budget: the set of upgrades (at most one per slot) that adds the
--- most stats for the gold you can spend. Then, per slot, a better piece to save up for, and pieces for later levels.
--- returns picks, spendable, planned total
local planCache, planKey
local OPTIONS_PER_SLOT = 12
local MAX_BUCKETS = 2000

local function bestSet(bySlot, budget)
    -- multiple-choice knapsack: each slot buys nothing or one of its options; gold counted in buckets
    local unit = max(100, math.ceil(budget / MAX_BUCKETS))           -- 1 silver, coarser for big budgets
    local B = floor(budget / unit)
    local slots, best, choice = {}, {}, {}
    for key, opts in pairs(bySlot) do slots[#slots + 1] = { key = key, opts = opts } end
    for b = 0, B do best[b] = 0 end
    for i, sl in ipairs(slots) do
        local nextBest, pick = {}, {}
        for b = 0, B do nextBest[b], pick[b] = best[b], 0 end
        for j, r in ipairs(sl.opts) do
            local c = math.ceil(r.cost / unit)
            for b = c, B do
                local v = best[b - c] + r.gain
                if v > nextBest[b] then nextBest[b], pick[b] = v, j end
            end
        end
        best, choice[i] = nextBest, pick
    end
    -- walk back to see what was bought
    local out, b = {}, B
    for i = #slots, 1, -1 do
        local j = choice[i][b]
        if j > 0 then
            local r = slots[i].opts[j]
            out[slots[i].key] = r
            b = b - math.ceil(r.cost / unit)
        end
    end
    return out
end

R.GearKnapsack = function(...) return bestSet(...) end
R.GEAR_ALTERNATIVES = 3
R.QUEST_COVERS = 0.8          -- a quest reward at least 80% as good as an item covers its slot
R.gearPins = R.gearPins or {}      -- slot key -> item id you chose from the alternatives (this session)

--- items you hid from the list (kept for this character)
function R.GearHidden()
    QuestRouteCharDB = QuestRouteCharDB or {}
    QuestRouteCharDB.gearHidden = QuestRouteCharDB.gearHidden or {}
    return QuestRouteCharDB.gearHidden
end
local function choicesChanged()
    R.gearChoiceEpoch = (R.gearChoiceEpoch or 0) + 1
    if R.GearChanged then R.GearChanged() end
end
function R.GearHide(id) R.GearHidden()[id] = true choicesChanged() end
function R.GearUnhideAll() wipe(R.GearHidden()) wipe(R.gearPins) choicesChanged() end
function R.GearPin(slotKey, id) R.gearPins[slotKey] = id choicesChanged() end
function R.GearUnpin(slotKey) R.gearPins[slotKey] = nil choicesChanged() end

-- upgrades you already own (in your bags, or your bank as last seen): { [slot key] = { r, ... } } at no cost.
-- Worked out again when your bags, bank or gear change.
local ownedCache, ownedEpoch = nil, 0
local function ownedUpgrades()
    if ownedCache then return ownedCache end
    local out, lvl = {}, UnitLevel("player")
    if not R.OwnedGear then return out end
    local seen = {}
    for _, o in ipairs((R.OwnedGear())) do
        if o.where ~= "worn" and not seen[o.link] then
            seen[o.link] = true
            local ratio, slot, minLevel, gain, empty = R.CompareToWorn(o.link)
            if ratio == nil and slot == "loading" then
                -- not loaded yet: look again next time
                C_Timer.After(2, function() ownedCache = nil ownedEpoch = ownedEpoch + 1 if R.GearChanged then R.GearChanged() end end)
            elseif ratio and ratio >= R.GEAR_MIN_UPGRADE and (minLevel or 0) <= lvl then
                local name, link, quality, _, _, _, _, _, equipLoc, icon = ItemInfo(o.link)
                local id = tonumber(o.link:match("item:(%d+)"))
                if name and id then
                    local k = tostring(slot or equipLoc)
                    out[k] = out[k] or {}
                    table.insert(out[k], { id = id, link = link or o.link, icon = icon, ratio = ratio, slot = slot,
                        gain = max(0.01, gain or 0), empty = empty, equipLoc = equipLoc, cost = 0,
                        minLevel = minLevel or 0, owned = o.where })
                end
            end
        end
    end
    ownedCache = out
    return out
end
do
    local f = CreateFrame("Frame")
    for _, e in ipairs({ "BAG_UPDATE_DELAYED", "PLAYER_EQUIPMENT_CHANGED", "BANKFRAME_CLOSED", "PLAYER_LEVEL_UP" }) do f:RegisterEvent(e) end
    f:SetScript("OnEvent", function() ownedCache = nil ownedEpoch = ownedEpoch + 1 end)
end
function R.GearOwnedUpgrades() return ownedUpgrades() end
--- the best upgrade in your bank for each slot: { { link, gain, slot }, ... }, strongest first
function R.BankUpgrades()
    local out = {}
    for k, list in pairs(ownedUpgrades()) do
        local best
        for _, r in ipairs(list) do if r.owned == "bank" and (not best or r.gain > best.gain) then best = r end end
        -- only if nothing in your bags already does the job about as well
        local bagBest = 0
        for _, r in ipairs(list) do if r.owned == "bags" and r.gain > bagBest then bagBest = r.gain end end
        if best and best.gain > bagBest * 1.05 then out[#out + 1] = best end
    end
    table.sort(out, function(a, b) return a.gain > b.gain end)
    return out
end

--- a tip for the route panel when you're resting (town or inn) and your bank holds an upgrade
function R.BankTip()
    if InCombatLockdown() or not IsResting() then return nil end
    local list = R.BankUpgrades()
    if #list == 0 then return nil end
    local total = R.TotalScore and R.TotalScore() or 0
    local pct = total > 0 and format(" +%.1f%%", list[1].gain / total * 100) or ""
    return format("|cff66ccffBank:|r take out %s%s%s", list[1].link, pct, #list > 1 and format(" (+%d more)", #list - 1) or "")
end

-- when the bank opens, say what to take out (once per visit)
do
    local f = CreateFrame("Frame")
    f:RegisterEvent("BANKFRAME_OPENED")
    f:SetScript("OnEvent", function()
        C_Timer.After(0.5, function()
            local ok, list = pcall(R.BankUpgrades)
            if not ok or #list == 0 then return end
            local links = {}
            for i = 1, math.min(4, #list) do links[i] = list[i].link end
            print(format("|cffffd100QuestRoute:|r upgrades in your bank: %s", table.concat(links, ", ")))
        end)
    end)
end

function R.GearOwnedReset() ownedCache = nil ownedEpoch = ownedEpoch + 1 end

function R.GearPicks()
    local money = R.GearSpendable()
    local lvl = UnitLevel("player")
    local nBought = 0
    for _ in pairs(R.boughtSlots or {}) do nBought = nBought + 1 end
    local hidden, pins = R.GearHidden(), R.gearPins
    local minPct = (QuestRouteDB and QuestRouteDB.gearMinPct) or 1
    local key = format("%d:%d:%s:%d:%d:%d:%d", floor(money / 10000), lvl, tostring(scan.at), #scan.results, R.gearEpoch or 0,
        nBought, R.gearChoiceEpoch or 0) .. ":" .. tostring(rewardAt) .. R.GearPriceSource() .. ":" .. ownedEpoch .. ":" .. minPct .. ":" .. R.GearGoldPerPct()
    if planKey == key then return planCache[1], planCache[2], planCache[3] end
    local nowBySlot, bestBySlot, laterBySlot, allNow = {}, {}, {}, {}
    local quests = R.QuestRewardUpgrades()
    -- upgrades too small to bother with (a share of your gear's total score) aren't listed
    local total = R.TotalScore and R.TotalScore() or 0
    local minGain = total * minPct / 100
    local perPct = R.GearGoldPerPct()
    for _, r in ipairs(scan.results) do
        local k = tostring(r.slot or r.equipLoc)
        local pct = total > 0 and r.gain / total * 100 or 0
        if minGain > 0 and not r.empty and r.gain < minGain then
            -- a gain of a fraction of a percent: not worth the gold or the click
        elseif not r.empty and total > 0 and (r.cost or 0) / 10000 > pct * perPct then
            -- too dear for what it adds: while leveling, gear is replaced again soon (R.GearGoldPerPct)
        elseif R.boughtSlots and R.boughtSlots[k] then
            -- bought this session and waiting in the mailbox: that slot is taken care of
        elseif hidden[r.id] then
            -- you hid this item: plan without it
        elseif quests[k] and quests[k].gain >= r.gain * R.QUEST_COVERS then
            -- a quest in your log rewards something about as good for this slot: no need to buy
        elseif r.minLevel <= lvl then
            nowBySlot[k] = nowBySlot[k] or {}
            allNow[k] = allNow[k] or {}
            table.insert(allNow[k], r)
            local t = nowBySlot[k]
            -- an item you picked from the alternatives is the only option for its slot
            if r.cost <= money and (not pins[k] or pins[k] == r.id) then t[#t + 1] = r end
            if not bestBySlot[k] or r.gain > bestBySlot[k].gain then bestBySlot[k] = r end
        elseif not laterBySlot[k] or r.gain > laterBySlot[k].gain then
            laterBySlot[k] = r
        end
    end
    -- what you already own goes in free: the plan wears it instead of buying worse, and spends the gold elsewhere
    for k, list in pairs(ownedUpgrades()) do
        if not (R.boughtSlots and R.boughtSlots[k]) then
            for _, r in ipairs(list) do
                if not hidden[r.id] and (not pins[k] or pins[k] == r.id) then
                    nowBySlot[k] = nowBySlot[k] or {}
                    allNow[k] = allNow[k] or {}
                    table.insert(nowBySlot[k], r)
                    table.insert(allNow[k], r)
                    if not bestBySlot[k] or r.gain > bestBySlot[k].gain then bestBySlot[k] = r end
                end
            end
        end
    end
    -- keep each slot's options short: the strongest few, plus the cheapest few
    for k, t in pairs(nowBySlot) do
        if #t > OPTIONS_PER_SLOT then
            table.sort(t, function(a, b) return a.gain > b.gain end)
            local keep, seen = {}, {}
            for i = 1, OPTIONS_PER_SLOT / 2 do keep[#keep + 1] = t[i] seen[t[i]] = true end
            table.sort(t, function(a, b) return a.cost < b.cost end)
            for _, r in ipairs(t) do
                if #keep >= OPTIONS_PER_SLOT then break end
                if not seen[r] then keep[#keep + 1] = r end
            end
            nowBySlot[k] = keep
        end
    end
    -- the plan: the set of swaps worth the most to your character as a whole (hit cap included)
    local plan = R.PlanSet and R.PlanSet(nowBySlot, money) or bestSet(nowBySlot, money)
    local picks, total = {}, 0
    local function value(k, r)
        if R.ValueInPlan then return R.ValueInPlan(plan, k, r) end
        return r.gain
    end
    for k, r in pairs(plan) do
        local v, hitAfter = value(k, r)
        picks[#picks + 1] = { item = r, kind = r.owned and "owned" or "buy", value = v, hitAfter = hitAfter, key = k }
        total = total + r.cost
    end
    for k, r in pairs(bestBySlot) do
        local p = plan[k]
        if r ~= p then
            local v, hitAfter = value(k, r)
            local pv = p and value(k, p) or 0
            if v > pv * 1.15 and v > 0 then picks[#picks + 1] = { item = r, kind = "save", value = v, hitAfter = hitAfter, key = k } end
        end
    end
    for k, r in pairs(laterBySlot) do
        local v, hitAfter = value(k, r)
        local top = bestBySlot[k] or plan[k]
        if v > (top and value(k, top) or 0) * 1.15 and v > 0 then
            picks[#picks + 1] = { item = r, kind = "later", value = v, hitAfter = hitAfter, key = k }
        end
    end
    R.gearPlan = plan
    -- the quest rewards themselves, so the slot doesn't just vanish from the list
    for k, q in pairs(quests) do
        picks[#picks + 1] = { item = { id = tonumber(q.link:match("item:(%d+)")) or 0, link = q.link, slot = tonumber(k),
                                       gain = q.gain, cost = 0, minLevel = 0, ratio = 1.1,
                                       icon = (C_Item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(tonumber(q.link:match("item:(%d+)")) or 0)) },
                              kind = "quest", value = q.gain, key = k, quest = q.quest, choice = q.choice, notTaken = q.notTaken }
    end
    -- alternatives for each slot in the list: the next best few, so one odd pick doesn't decide the slot
    for _, p in ipairs(picks) do
        if p.kind == "buy" or p.kind == "save" or p.kind == "owned" then
            local cands = {}
            for _, r in ipairs(allNow[p.key] or {}) do
                if r ~= p.item then
                    local v = value(p.key, r)
                    if v > 0 then cands[#cands + 1] = { item = r, value = v } end
                end
            end
            table.sort(cands, function(a, b) return a.value > b.value end)
            p.alts = {}
            for i = 1, min(R.GEAR_ALTERNATIVES, #cands) do p.alts[i] = cands[i] end
        end
    end
    local rank = { owned = 0, buy = 1, quest = 2, save = 3, later = 4 }
    table.sort(picks, function(a, b)
        if a.kind ~= b.kind then return rank[a.kind] < rank[b.kind] end
        return (a.value or a.item.gain) > (b.value or b.item.gain)
    end)
    planCache, planKey = { picks, money, total }, key
    return picks, money, total
end

-- (shown in the panel's Gear tab, UI.lua)
--- the most gold an upgrade may cost per 1% it adds (your gear's total score). While leveling, gear is replaced
--- within a few levels, so a big upgrade at a big price (an epic off the auction house) usually isn't worth it.
--- Default: a tenth of your level in gold per 1% (5.2g at 52: a 10% upgrade for up to 52g); /qroute value <gold>.
function R.GearGoldPerPct()
    local v = QuestRouteDB and QuestRouteDB.gearGoldPerPct
    if v and v > 0 then return v end
    return max(1, (UnitLevel("player") or 1) * 0.1)
end
function R.GearReserve() return reserve() end
--- what the plan may spend: your gold minus the reserve, and never more than your budget (if you set one)
function R.GearBudget() return QuestRouteDB and QuestRouteDB.gearBudget end      -- in gold, nil = no limit
function R.GearSpendable()
    local m = max(0, (GetMoney() or 0) - reserve())
    local b = R.GearBudget()
    if b then m = math.min(m, b * 10000) end
    return m
end

--- a tip for the route panel: affordable upgrades waiting, if any
function R.GearTip()
    if scan.state ~= "done" then return nil end
    local n = 0
    for _, p in ipairs((R.GearPicks())) do if p.kind == "buy" then n = n + 1 end end
    if n > 0 then return format("|cff33ff33Gear:|r %d affordable upgrade%s on the AH  |cff707070/qroute gear|r", n, n > 1 and "s" or "") end
end

-- scan again when it could have changed: a new level, new gear (prices change with TSM's own updates)
local ev = CreateFrame("Frame")
ev:RegisterEvent("PLAYER_LEVEL_UP")
ev:RegisterEvent("PLAYER_EQUIPMENT_CHANGED")
-- a respec changes which stats matter: start over with the new spec's weights, even mid-scan
ev:RegisterEvent("CHARACTER_POINTS_CHANGED")
pcall(ev.RegisterEvent, ev, "PLAYER_TALENT_UPDATE")
local pending
ev:SetScript("OnEvent", function(_, event, login, reload)
    if event == "CHARACTER_POINTS_CHANGED" or event == "PLAYER_TALENT_UPDATE" then
        local spec = R.MySpec and R.MySpec()
        if spec == scan.spec or scan.state == "idle" then return end
        C_Timer.After(1, function() R.GearStart() if R.GearChanged then R.GearChanged() end end)
        return
    end
    -- not at login any more: the scan starts when you open the Gear tab (or press Rescan). Here only a scan you
    -- already have is refreshed after a level or a gear change.
    if scan.state == "idle" then return end
    if pending then return end
    pending = true
    C_Timer.After(5, function()
        pending = false
        if scan.state ~= "scanning" then R.GearStart() end
    end)
end)

-- ------------------------------------------------------- rewards you've seen ---
-- Whenever a quest window is open at a quest giver, its item rewards are remembered (QuestRouteDB.rewardsSeen). Later,
-- a quest you haven't taken (or skipped) with a big upgrade among them is mentioned in its pick-up help.
R.REWARD_BIG = 1.12            -- worth mentioning: at least 12% better than what you wear
do
    local f = CreateFrame("Frame")
    for _, e in ipairs({ "QUEST_DETAIL", "QUEST_COMPLETE" }) do pcall(f.RegisterEvent, f, e) end
    f:SetScript("OnEvent", function(_, e)
        local qid = GetQuestID and GetQuestID()
        if not qid or qid <= 0 then return end
        local links = {}
        for _, kind in ipairs({ "choice", "reward" }) do
            local count = kind == "choice" and GetNumQuestChoices or GetNumQuestRewards
            local okN, n = pcall(count)
            for j = 1, (okN and tonumber(n) or 0) do
                local okL, link = pcall(GetQuestItemLink, kind, j)
                if okL and type(link) == "string" and not (issecretvalue and issecretvalue(link)) then
                    local id = tonumber(link:match("item:(%d+)"))
                    if id then links[#links + 1] = id end
                end
            end
        end
        if #links == 0 then return end
        QuestRouteDB = QuestRouteDB or {}
        QuestRouteDB.rewardsSeen = QuestRouteDB.rewardsSeen or {}
        QuestRouteDB.rewardsSeen[qid] = { items = links, t = time and time() or 0 }
    end)
end

--- the best upgrade among the rewards seen for a quest: link, ratio (1.2 = 20% better than what you wear), or nil
function R.SeenRewardUpgrade(questId)
    local rec = QuestRouteDB and QuestRouteDB.rewardsSeen and QuestRouteDB.rewardsSeen[questId]
    if not rec then return nil end
    local bestLink, bestRatio
    for _, id in ipairs(rec.items) do
        local link = "item:" .. id
        local ok, ratio = pcall(R.CompareToWorn, link)
        if ok and ratio and ratio >= R.REWARD_BIG and (not bestRatio or ratio > bestRatio) then
            local _, l = (C_Item and C_Item.GetItemInfo or GetItemInfo)(id)
            bestLink, bestRatio = l or link, ratio
        end
    end
    return bestLink, bestRatio
end
