-- QuestRoute solo check: can you do an elite or group quest alone?
--
-- The evidence is ManaLog's export (ManaLogData.lua): from the combat log file the game writes, each mob's real
-- health and level, how your solo fights against it went, and your DPS. On this client addons may not read combat
-- events themselves (the game blocks it), so nothing is recorded here in game.
-- For a mob you have not fought alone, the fight is estimated: its health and damage from its level (scaled by
-- what your logs say elites at that level are like), your DPS, your health, and the healing your mana buys.
--
-- Verdicts: "solo" (comfortable), "risky" (doable with care: cooldowns, potions, pull one at a time) and "group".
-- Nothing here touches the game, and nothing runs in combat (some values are hidden from addons then).
local ADDON, R = ...
local floor, max, min, huge = math.floor, math.max, math.min, math.huge

R.SOLO_OK, R.SOLO_RISKY = 0.55, 0.95   -- share of (health + self-healing) a fight may cost
local TAG_GROUP, TAG_DUNGEON, TAG_RAID, TAG_RAID2 = 1, 81, 62, 88

-- -------------------------------------------------------------- the model ---
local function median(t)
    if not t or #t == 0 then return nil end
    local c = {}
    for i, v in ipairs(t) do c[i] = v end
    table.sort(c)
    return c[floor((#c + 1) / 2)]
end

-- an ordinary (non-elite) mob of this level: health and damage per second (rough, Classic-era numbers)
local function baseHP(L) return 42 + 13 * L + 0.72 * L * L end
local function baseDPS(L) return 2 + 0.5 * L + 0.022 * L * L end

-- how much tougher elites are than baseHP, learned from ManaLog's mobs that Questie lists as elite
local eliteHPCache
local function eliteHPFactor()
    if eliteHPCache then return eliteHPCache end
    local f = {}
    local ml = QuestRoute_ManaLog and QuestRoute_ManaLog.mobs
    local Q = QuestieLoader and QuestieLoader:ImportModule("QuestieDB")
    if ml and Q and Q.GetNPC then
        for id, m in pairs(ml) do
            local npc = Q:GetNPC(id)
            if npc and npc.rank and npc.rank >= 1 and m.hp and m.level and m.level > 0 then
                f[#f + 1] = m.hp / baseHP(m.level)
            end
        end
    end
    eliteHPCache = median(f) or 3.0
    return eliteHPCache
end

-- how hard mobs hit you compared with baseDPS: plate armor takes the edge off
local function mobDamageFactor()
    local _, class = UnitClass("player")
    return (class == "PALADIN" or class == "WARRIOR") and 0.8 or 1
end
R.ELITE_DAMAGE = 1.6   -- elites hit about this much harder than normal mobs of their level
R.ELITE_PACK = 1.5     -- elites stand in groups: a pull often brings a second one, so an estimated fight costs this much more

-- your damage per second now: ManaLog's solo kills near your level, else a guess from level
function R.MyDPS()
    local lvl = UnitLevel("player")
    local me = QuestRoute_ManaLog and QuestRoute_ManaLog.me
    if me then
        for L = lvl, lvl - 3, -1 do
            local r = me[L]
            -- only solo kills: fights in groups (often as a healer) say little about questing damage
            if r and r.soloDps then return r.soloDps, "ManaLog solo kills" end
        end
    end
    return baseHP(lvl) / 18, "an estimate"                 -- a same-level normal mob in about 18 s
end

-- what one mob costs you, as a share of your health plus the healing your mana buys (nil if unknown)
local function costOf(npcId, rankHint)
    local Q = QuestieLoader and QuestieLoader:ImportModule("QuestieDB")
    local npc = Q and Q.GetNPC and Q:GetNPC(npcId)
    local rank = (npc and npc.rank) or rankHint or 0
    -- 1. you have fought it alone before (ManaLog)
    local ml = QuestRoute_ManaLog and QuestRoute_ManaLog.mobs and QuestRoute_ManaLog.mobs[npcId]
    if ml and (ml.soloDeaths or 0) > (ml.soloKills or 0) then return 2, format("ManaLog: you died to it %dx", ml.soloDeaths) end
    if ml and ml.soloKills and ml.soloKills > 0 and ml.lostPct then
        return ml.lostPct / 100 * 0.9, format("ManaLog: %dx alone, ~%d%% health", ml.soloKills, floor(ml.lostPct + 0.5))
    end
    -- 2. estimate the fight
    local L = (ml and ml.level) or (npc and (npc.maxLevel or npc.minLevel)) or UnitLevel("player")
    local elite = rank == 1 or rank == 2 or rank == 3
    local hp = (ml and ml.hp) or baseHP(L) * (elite and eliteHPFactor() or 1)
    local myDps = R.MyDPS()
    local ttk = hp / max(1, myDps)
    local mobDps = baseDPS(L) * mobDamageFactor() * (elite and R.ELITE_DAMAGE or 1)
    local myHP = UnitHealthMax("player") or 1
    local healing = 0
    local _, class = UnitClass("player")
    if class == "PALADIN" or class == "PRIEST" or class == "DRUID" or class == "SHAMAN" then
        local hpm = (QuestRoute_ManaLog and QuestRoute_ManaLog.healPerMana) or 1.5
        healing = (UnitPowerMax("player", 0) or 0) * 0.6 * hpm  -- most of your mana, spent on heals
    end
    local cost = (mobDps * ttk) / (myHP + healing) * (elite and R.ELITE_PACK or 1)
    return cost, format("%s level %d, ~%d health: about %ds to kill", elite and "elite" or "mob", floor(L), floor(hp), floor(ttk + 0.5))
end

--- Can you do this quest alone? Returns verdict ("solo" / "risky" / "group" / "dungeon") and why, or nil
--- for a quest that has no elite parts.
function R.SoloCheck(questId)
    local Q = QuestieLoader and QuestieLoader:ImportModule("QuestieDB")
    if not Q then return nil end
    local tag = Q.GetQuestTagInfo and Q.GetQuestTagInfo(questId)
    if tag == TAG_DUNGEON or tag == TAG_RAID or tag == TAG_RAID2 then
        if IsInInstance() then return nil end
        return "dungeon", "dungeon quest"
    end
    local quest = Q.GetQuest(questId)
    local worst, why, elites = 0, nil, 0
    for _, m in pairs(quest and quest.objectives and quest.objectives[1] or {}) do
        local npc = Q:GetNPC(m[1])
        local rank = npc and npc.rank or 0
        if rank >= 1 or tag == TAG_GROUP then
            elites = elites + 1
            local c, w = costOf(m[1], rank)
            -- several to kill: they come one at a time, but you start each with less health
            local n = math.min(m[2] or 1, 5)
            c = c * (1 + 0.15 * (n - 1))
            if c > worst then worst, why = c, (npc and npc.name or "?") .. ": " .. w end
        end
    end
    if elites == 0 then
        if tag == TAG_GROUP then return "risky", "group quest (no elite targets listed)" end
        return nil
    end
    if worst <= R.SOLO_OK then return "solo", why end
    if worst <= R.SOLO_RISKY then return "risky", why end
    return "group", why
end

-- the planner: how much a quest's value is scaled by the verdict (0 = leave it out)
R.SOLO_WEIGHT = { solo = 1, risky = 0.4, group = 0, dungeon = 0 }
local verdictCache, verdictAt = {}, 0
function R.SoloWeight(questId)
    if IsInGroup() then return 1, nil end                        -- grouped: no need to solo anything
    local now = GetTime and GetTime() or 0
    if now - verdictAt > 30 and not (InCombatLockdown and InCombatLockdown()) then wipe(verdictCache) verdictAt = now end
    local c = verdictCache[questId]
    if c == nil and InCombatLockdown and InCombatLockdown() then return 1, nil end   -- work it out after the fight
    if c == nil then
        local ok, v, why = pcall(R.SoloCheck, questId)
        c = ok and v and { v, why } or false
        verdictCache[questId] = c
    end
    if not c then return 1, nil end
    local w = R.SOLO_WEIGHT[c[1]] or 1
    if QuestRouteDB and QuestRouteDB.elites == "all" and c[1] ~= "dungeon" then w = max(w, 0.6) end
    return w, c[1], c[2]
end

-- ------------------------------------------------------- combat logging ---
-- With "log while questing" on, the game's combat log is switched on in the open world so ManaLog sees your
-- questing fights (the same game function Details! uses in dungeons).
local logEv = CreateFrame("Frame")
logEv:RegisterEvent("PLAYER_ENTERING_WORLD")
logEv:RegisterEvent("ZONE_CHANGED_NEW_AREA")
logEv:RegisterEvent("PLAYER_REGEN_DISABLED")       -- a fight starts: make sure the log is still on (once per fight, nothing more)
local function ensureLogging()
    if not (QuestRouteDB and QuestRouteDB.logging) then return end
    if LoggingCombat and not LoggingCombat() then LoggingCombat(true) end
end
logEv:SetScript("OnEvent", function(_, event)
    if event == "PLAYER_REGEN_DISABLED" then ensureLogging() return end
    C_Timer.After(2, ensureLogging)                 -- a moment after login/reload/zone change, in dungeons too
end)
