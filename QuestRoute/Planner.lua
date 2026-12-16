-- Dungeon planner: which dungeon is worth a run right now, for XP (its quests) and gear (its loot), with the
-- quests to grab before you go. Data from the Dungeon Journal addon (quests, bosses, loot) and the game's quest
-- log; scoring from the gear list. Read-only and out of combat.
local ADDON, R = ...
local format, floor, min, max = string.format, math.floor, math.min, math.max

-- a dungeon is "now" when its range starts at most 1 level above you and ends no more than 2 below you;
-- one starting 2-3 levels above you is listed after them as "soon", greyed out, with the level to go at
R.PLANNER_BELOW, R.PLANNER_NOW, R.PLANNER_SOON = 2, 1, 3
R.PLANNER_QUEST_ABOVE = 3                    -- quests more than 3 levels above you (red) aren't counted yet

local function journal()
    local ns = rawget(_G, "ForeverDungeonJournal_NS")
    return type(ns) == "table" and type(ns.DB) == "table" and ns.DB or nil
end

local function done(id)
    return C_QuestLog and C_QuestLog.IsQuestFlaggedCompleted and C_QuestLog.IsQuestFlaggedCompleted(id)
end
local function inLog(id)
    return C_QuestLog and C_QuestLog.GetLogIndexForQuestID and C_QuestLog.GetLogIndexForQuestID(id) ~= nil
end

-- can you pick this quest up? "ok"; "no" (another class or race, reputation, hidden by Questie: not shown);
-- or "chain" with the quest to finish first (its earlier step isn't done yet: shown, but not counted in the XP).
-- Unknown to Questie: ok.
local function takeStatus(id)
    local QL = rawget(_G, "QuestieLoader")
    local DB = QL and QL.ImportModule and QL:ImportModule("QuestieDB")
    if not (DB and DB.QueryQuestSingle) then return "ok" end
    local P = QL:ImportModule("QuestiePlayer")
    local okC, classes = pcall(DB.QueryQuestSingle, id, "requiredClasses")
    if okC and classes and P and P.HasRequiredClass and not P.HasRequiredClass(classes) then return "no" end
    local okR, races = pcall(DB.QueryQuestSingle, id, "requiredRaces")
    if okR and races and P and P.HasRequiredRace and not P.HasRequiredRace(races) then return "no" end
    if not DB.IsDoable then return "ok" end
    local ok, v = pcall(DB.IsDoable, id)
    if not ok or v ~= false then return "ok" end
    -- not doable: is an unfinished earlier quest the reason?
    for _, field in ipairs({ "preQuestSingle", "preQuestGroup" }) do
        local okP, pre = pcall(DB.QueryQuestSingle, id, field)
        if okP and type(pre) == "table" then
            for _, preId in pairs(pre) do
                if type(preId) == "number" and not done(preId) then
                    local name = DB.QueryQuestSingle(preId, "name")
                    local start
                    local okS, sb = pcall(DB.QueryQuestSingle, preId, "startedBy")
                    local npc = okS and type(sb) == "table" and type(sb[1]) == "table" and sb[1][1]
                    if npc and DB.QueryNPCSingle then
                        local nn = DB.QueryNPCSingle(npc, "name")
                        local zid = DB.QueryNPCSingle(npc, "zoneID")
                        local zn = zid and R.ZoneName and R.ZoneName(zid)
                        if nn then start = nn .. ((zn and zn ~= "") and (" (" .. zn .. ")") or "") end
                    end
                    return "chain", { id = preId, name = name, start = start }
                end
            end
        end
    end
    return "no"
end

local cache, cacheAt, cacheKey = nil, -1e9, nil

--- every dungeon in reach: { name, lo, hi, quests = {...}, loot = {...}, xp, upgrades, best, worth }
function R.DungeonPlan()
    local DB = journal()
    if not DB then return nil, "Install the Dungeon Journal addon for the dungeon planner." end
    local L = UnitLevel("player")
    local key = L .. ":" .. tostring(R.gearEpoch or 0) .. ":" .. tostring(R.MySpec and R.MySpec())
    if cache and cacheKey == key and GetTime() - cacheAt < 20 then return cache end
    local faction = UnitFactionGroup("player")
    local need = max(1, (UnitXPMax("player") or 1))
    local total = R.TotalScore and R.TotalScore() or 0
    local out = {}
    for name, d in pairs(DB) do
        local lo, hi
        if type(d) == "table" and type(d.level) == "string" then lo, hi = d.level:match("(%d+)%-(%d+)") end
        lo, hi = tonumber(lo), tonumber(hi)
        if lo and hi and hi >= L - R.PLANNER_BELOW and lo <= L + R.PLANNER_SOON then
            local e = { name = name, lo = lo, hi = hi, quests = {}, loot = {}, xp = 0, upgrades = 0, best = 0,
                        soon = lo > L + R.PLANNER_NOW }
            for _, q in ipairs(d.quests or {}) do
                local f = q.faction or "Both"
                if q.id and (f == "Both" or f == faction) and not done(q.id) and (q.requires or 0) <= L + 1
                   and (q.level or L) <= L + R.PLANNER_QUEST_ABOVE then
                    local have = inLog(q.id)
                    local st, pre = "ok", nil
                    if not have then st, pre = takeStatus(q.id) end
                    if st ~= "no" then
                        local xp = tonumber(q.liveXPFallback) or 0
                        -- grey quests give little: count them at a quarter
                        if (q.level or L) < L - 7 then xp = xp / 4 end
                        e.quests[#e.quests + 1] = { id = q.id, name = q.name, pickup = q.pickup, xp = xp, have = have,
                                                    requires = q.requires or 0, rewards = q.rewardItems, chain = pre }
                        -- a quest behind an unfinished chain step is listed but not counted yet
                        if pre then e.locked = (e.locked or 0) + 1 else e.xp = e.xp + xp end
                    end
                end
            end
            for _, b in ipairs(d.bosses or {}) do
                for _, l in ipairs(b.loot or {}) do
                    if type(l) == "table" and l[1] then
                        local link = "item:" .. l[1]
                        local ratio, slot, minLevel, gain, empty = R.CompareToWorn(link)
                        if ratio == nil and slot == "loading" and C_Item and C_Item.RequestLoadItemDataByID then
                            pcall(C_Item.RequestLoadItemDataByID, l[1])
                        elseif ratio and ratio >= (R.GEAR_MIN_UPGRADE or 1.03) and (minLevel or 0) <= L + 2 then
                            local pct = total > 0 and (gain or 0) / total * 100 or 0
                            e.loot[#e.loot + 1] = { id = l[1], name = l[2], boss = b.name, pct = pct, minLevel = minLevel }
                            e.upgrades = e.upgrades + 1
                            e.best = max(e.best, pct)
                        end
                    end
                end
            end
            table.sort(e.loot, function(a, b) return a.pct > b.pct end)
            table.sort(e.quests, function(a, b)
                if (a.chain ~= nil) ~= (b.chain ~= nil) then return a.chain == nil end
                return a.xp > b.xp
            end)
            e.xpPct = e.xp / need * 100
            -- worth: share of a level from quests, plus the best few upgrades (a drop isn't certain: half value)
            local gear = 0
            for i = 1, min(3, #e.loot) do gear = gear + e.loot[i].pct end
            e.worth = e.xpPct + gear * 0.5
            if e.xp > 0 or e.upgrades > 0 or (e.locked or 0) > 0 then out[#out + 1] = e end
        end
    end
    table.sort(out, function(a, b)
        if a.soon ~= b.soon then return not a.soon end
        if a.soon then return a.lo < b.lo end
        return a.worth > b.worth
    end)
    cache, cacheAt, cacheKey = out, GetTime(), key
    return out
end
