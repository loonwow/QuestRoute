-- QuestRoute extras: hearthstone, buffs and consumables, level-up turn-ins, quests worth dropping, dungeons worth a
-- run, killing on the way, class training, and optional auto accept / turn-in.
--
-- Everything reads ordinary addon information, and nothing here runs in combat (the game hides some values then).
-- Auto accept / turn-in only acts inside a quest window you opened yourself by talking to an NPC, with the same
-- game functions Questie, Leatrix and RestedXP use; hold Shift to do it by hand. It never chooses between rewards.
local ADDON, R = ...
local floor, max, min, huge, sqrt = math.floor, math.max, math.min, math.huge, math.sqrt

local function char()
    QuestRouteCharDB = QuestRouteCharDB or {}
    return QuestRouteCharDB
end
local function Q(name) return QuestieLoader and QuestieLoader:ImportModule(name) end
local function inCombat() return InCombatLockdown and InCombatLockdown() end

local HBD
local function hbd()
    HBD = HBD or (LibStub and LibStub("HereBeDragons-2.0", true)) or Q("HBD")
    return HBD
end

-- the nearest spawn of any NPC in a Questie townsfolk list, from (x, y, inst): point, name, yards
local function nearestTownsfolk(key, x, y, inst)
    local tf = Questie and Questie.db and Questie.db.char and Questie.db.char.townsfolk
    local list = tf and tf[key]
    if not list or not x then return nil end
    local DB, ZDB, H = Q("QuestieDB"), Q("ZoneDB"), hbd()
    local best, bp, bname = huge, nil, nil
    for k, v in pairs(list) do
        local id = (type(v) == "number") and v or k
        local npc = type(id) == "number" and DB:GetNPC(id)
        if npc and npc.spawns and npc.friendly ~= false then
            for areaId, spawns in pairs(npc.spawns) do
                local ui = ZDB:GetUiMapIdByAreaId(areaId)
                for _, s in ipairs(ui and spawns or {}) do
                    if s[1] and s[1] >= 0 then
                        local wx, wy, wi = H:GetWorldCoordinatesFromZone(s[1] / 100, s[2] / 100, ui)
                        if wx and wi == inst then
                            local d = sqrt((wx - x) ^ 2 + (wy - y) ^ 2)
                            if d < best then best, bp, bname = d, { wx, wy, wi, areaId, s[1], s[2] }, npc.name end
                        end
                    end
                end
            end
        end
    end
    return bp, bname, best
end

-- ------------------------------------------------------------ hearthstone ---
local HEARTHSTONE = 6948
R.HEARTH_TIME = 15            -- cast and loading screen, seconds

function R.HearthReady()
    local start, duration
    if C_Container and C_Container.GetItemCooldown then start, duration = C_Container.GetItemCooldown(HEARTHSTONE)
    elseif GetItemCooldown then start, duration = GetItemCooldown(HEARTHSTONE) end
    if not start then return false end
    local have = (C_Item and C_Item.GetItemCount and C_Item.GetItemCount(HEARTHSTONE)) or (GetItemCount and GetItemCount(HEARTHSTONE)) or 0
    return have > 0 and (start == 0 or start + duration - GetTime() <= 0)
end

-- where your hearthstone takes you: remembered when you make an inn your home
function R.HearthPoint()
    local h = char().hearth
    -- (records from before v2 were taken when the innkeeper's box opened, even if you didn't bind: not trusted)
    if h and h.v == 2 and h.name == (GetBindLocation and GetBindLocation()) then return h.point, h.name end
    return nil, GetBindLocation and GetBindLocation()
end

-- where the hearthstone goes is learned two ways, both only after it's certain:
--   you bind at an inn (HEARTHSTONE_BOUND): where you stand is where it brings you
--   you use your hearthstone: where you land is where it brings you
local function hearthHere()
    local H = hbd()
    local x, y, inst
    if H then x, y, inst = H:GetPlayerWorldPosition() end
    if x and not (issecretvalue and (issecretvalue(x) or issecretvalue(y))) then
        char().hearth = { v = 2, name = GetBindLocation and GetBindLocation(), point = { x, y, inst } }
    end
end
do
    local f = CreateFrame("Frame")
    local hearthing = false
    for _, e in ipairs({ "HEARTHSTONE_BOUND", "UNIT_SPELLCAST_SUCCEEDED", "PLAYER_ENTERING_WORLD" }) do pcall(f.RegisterEvent, f, e) end
    f:SetScript("OnEvent", function(_, e, unit, _, spellId)
        if e == "HEARTHSTONE_BOUND" then
            C_Timer.After(1, hearthHere)
        elseif e == "UNIT_SPELLCAST_SUCCEEDED" then
            if unit == "player" and spellId == 8690 then
                hearthing = true
                -- no loading screen (same continent): you've landed a few seconds after the cast
                C_Timer.After(6, function() if hearthing then hearthing = false hearthHere() end end)
            end
        elseif e == "PLAYER_ENTERING_WORLD" and hearthing then
            hearthing = false
            C_Timer.After(2, hearthHere)
        end
    end)
end

-- an inn worth binding to: the one nearest the zone you'll quest in, when your hearth is far from it
function R.HearthAdvice(zone)
    if not (zone and zone.point) then return nil end
    local p = zone.point
    local hp, hname = R.HearthPoint()
    local _, innName, innDist = nearestTownsfolk("Innkeeper", p[1], p[2], p[3])
    if not innName or innDist > 1500 then return nil end
    local far = (not hp) or hp[3] ~= p[3] or sqrt((hp[1] - p[1]) ^ 2 + (hp[2] - p[2]) ^ 2) > 1500
    if far and zone.n and zone.n >= 6 then
        return format("Set your hearth with %s (now: %s)", innName, hname or "?")
    end
end

-- ------------------------------------------------------------------ buffs ---
-- read out of combat only, every few seconds
local buffs = { at = 0 }
local function auraList()
    local out = {}
    for i = 1, 40 do
        local name, spellId, expires
        if C_UnitAuras and C_UnitAuras.GetAuraDataByIndex then
            local a = C_UnitAuras.GetAuraDataByIndex("player", i, "HELPFUL")
            if not a then break end
            name, spellId, expires = a.name, a.spellId, a.expirationTime
        else
            local n, _, _, _, _, exp, _, _, _, id = UnitBuff("player", i)
            if not n then break end
            name, spellId, expires = n, id, exp
        end
        if issecretvalue and (issecretvalue(name) or issecretvalue(spellId)) then break end
        out[#out + 1] = { name = name, id = spellId, left = (expires and expires > 0) and (expires - GetTime()) or nil }
    end
    return out
end

local XP_BUFFS = { [377749] = true, [46668] = true, [95987] = true, [24705] = true, [429959] = true }
local function tooltipHas(kind, a, b, words)
    if not (C_TooltipInfo and C_TooltipInfo[kind]) then return false end
    local ok, data = pcall(C_TooltipInfo[kind], a, b)
    if not ok or not data or not data.lines then return false end
    for _, line in ipairs(data.lines) do
        local t = line.leftText
        if type(t) == "string" and not (issecretvalue and issecretvalue(t)) then
            t = t:lower()
            for _, w in ipairs(words) do if t:find(w, 1, true) then return true end end
        end
    end
    return false
end

-- food and experience consumables in your bags (tooltips mention "well fed" / "experience")
local bagScan = { at = -1e9 }
local function scanBags()
    if GetTime() - bagScan.at < 30 then return bagScan end
    bagScan = { at = GetTime() }
    local nb = (C_Container and C_Container.GetContainerNumSlots) and C_Container.GetContainerNumSlots or GetContainerNumSlots
    local info = C_Container and C_Container.GetContainerItemInfo
    if not nb then return bagScan end
    for bag = 0, 4 do
        for slot = 1, nb(bag) or 0 do
            local i = info and info(bag, slot)
            local id = i and i.itemID
            if id then
                local name = i.itemName or (C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(id))
                if not bagScan.food and tooltipHas("GetBagItem", bag, slot, { "well fed" }) then bagScan.food = name end
                if not bagScan.xp and tooltipHas("GetBagItem", bag, slot, { "experience gained", "experience from" }) then bagScan.xp = name end
            end
        end
    end
    return bagScan
end

-- whether a buff's tooltip mentions experience: read once per spell, not every few seconds
local xpTip = {}
local function xpTooltip(spellId, index)
    if spellId and xpTip[spellId] ~= nil then return xpTip[spellId] end
    local yes = tooltipHas("GetUnitBuff", "player", index, { "experience gained", "experience from" })
    if spellId then xpTip[spellId] = yes end
    return yes
end

function R.Buffs()
    if inCombat() then return buffs end
    if GetTime() - buffs.at < 5 then return buffs end
    local b = { at = GetTime() }
    for i, a in ipairs(auraList()) do
        local n = a.name and a.name:lower() or ""
        if n:find("well fed") then b.food = a.left or 1e9 end
        if n:find("cozy fire") or n:find("campfire") then b.fire = a.left or 1e9 end
        if XP_BUFFS[a.id] or n:find("well%-rested") or n:find("experience") or xpTooltip(a.id, i) then
            b.xp = b.xp or { name = a.name, left = a.left }
        end
    end
    local bag = scanBags()
    b.foodItem, b.xpItem = bag.food, bag.xp
    buffs = b
    return b
end

-- ------------------------------------------------------- level-up turn-ins ---
function R.ReadyTurnins()
    local log = Q("QuestLogCache") and Q("QuestLogCache").questLog_DO_NOT_MODIFY or {}
    local DB, QQ, XP = Q("QuestieDB"), Q("QuestieQuest"), Q("QuestXP")
    local n, xp = 0, 0
    for questId in pairs(log) do
        local q = DB.GetQuest(questId)
        local ok, ready = pcall(QQ.IsReadyToTurnIn, q)
        if q and ok and ready then
            n = n + 1
            local ok2, v = pcall(XP.GetQuestLogRewardXP, XP, questId, false)
            xp = xp + ((ok2 and tonumber(v)) or 0)
        end
    end
    local need = (UnitXPMax("player") or 0) - (UnitXP("player") or 0)
    return n, xp, need
end

-- ---------------------------------------------------- quests worth dropping ---
-- gray quests (little XP) still in your log, and quests you can't solo. Greens are fine: for melee, lower mobs
-- die faster and you miss them less.
function R.DropList()
    local log = Q("QuestLogCache") and Q("QuestLogCache").questLog_DO_NOT_MODIFY or {}
    local DB = Q("QuestieDB")
    local lvl = UnitLevel("player")
    local gray = (GetQuestGreenRange and lvl - GetQuestGreenRange() - 1) or (lvl - 9)
    local out = {}
    for questId in pairs(log) do
        local q = DB.GetQuest(questId)
        local ql = q and (q.level or q.questLevel)
        if q and ql and ql > 0 and ql <= gray then
            out[#out + 1] = { questId, q.name, "gray" }
        elseif q and R.SoloWeight then
            local w, v = R.SoloWeight(questId)
            if v == "group" then out[#out + 1] = { questId, q.name, "needs a group" } end
        end
    end
    return out
end

-- ----------------------------------------------------------- log cleanup ---
-- Which quests in your log you can drop, and why: { id, name, level, zone, verdict, why } with verdict
--   "safe"  grey, or green in a zone the route isn't sending you back to, and nothing that makes it worth keeping;
--   "maybe" your call: done but far away, starts a chain, a dungeon quest, or needs a group;
--   "keep"  in your route now, in the zone you're in or heading to next, timed, or at your level.
-- Sorted safe, maybe, keep. Read-only: dropping a quest is one click per quest, by you.
function R.LogCleanup()
    local log = Q("QuestLogCache") and Q("QuestLogCache").questLog_DO_NOT_MODIFY or {}
    local DB, QQ = Q("QuestieDB"), Q("QuestieQuest")
    if not DB then return {} end
    local L = UnitLevel("player")
    local gray = (L <= 39) and (L - math.floor(L / 10) - 5) or (L - math.floor(L / 5) - 1)
    local inRoute = {}
    for _, e in ipairs(R.route or {}) do if e.step and e.step.questId then inRoute[e.step.questId] = true end end
    local keepZones = {}
    local function kz(id) if id then keepZones[id] = true end end
    kz(R.zoneHere and R.zoneHere.id) kz(R.zonePick) kz(R.zoneAway and R.zoneAway.id) kz(R.zoneBetter and R.zoneBetter.id)
    local out = {}
    for questId in pairs(log) do
        local ok, q = pcall(DB.GetQuest, questId)
        if ok and q then
            local ql = tonumber(q.level or q.questLevel) or L
            local zs = tonumber(q.zoneOrSort)
            local zone = zs and zs > 0 and (R.ZoneOf and R.ZoneOf(zs) or zs) or nil
            local zname = zone and R.ZoneName(zone) or "?"
            local okR, ready = pcall(QQ.IsReadyToTurnIn, q)
            ready = okR and ready
            local _, verdict = 1, nil
            if R.SoloWeight then _, verdict = R.SoloWeight(questId) end
            local chainXP, chainN = 0, 0
            if R.Chain then chainXP, chainN = R.Chain(questId) end
            local v, why
            if inRoute[questId] then v, why = "keep", "in your route now"
            elseif R.TimedLeft and R.TimedLeft(questId) then v, why = "keep", "timed quest"
            elseif verdict == "dungeon" then v, why = "maybe", "dungeon quest: keep it if you'll run the dungeon"
            elseif ql <= gray then
                if ready then v, why = "maybe", "grey, but done: worth handing in only if you pass by"
                else v, why = "safe", "grey: next to no XP" end
            elseif ql < L - 2 then                                     -- green
                if keepZones[zone] then v, why = "keep", "green, in a zone you're questing in"
                elseif ready then v, why = "maybe", "done: hand it in if you go back to " .. zname
                elseif chainN > 0 and chainXP > 3000 then v, why = "maybe", string.format("starts a chain worth ~%dk XP", math.floor(chainXP / 1000))
                else v, why = "safe", "green, and the route isn't going back to " .. zname end
            elseif verdict == "group" then v, why = "maybe", "needs a group"
            else v, why = "keep", "at your level" end
            out[#out + 1] = { id = questId, name = q.name or ("quest " .. questId), level = ql, zone = zname, verdict = v, why = why }
        end
    end
    local order = { safe = 1, maybe = 2, keep = 3 }
    table.sort(out, function(a, b)
        if order[a.verdict] ~= order[b.verdict] then return order[a.verdict] < order[b.verdict] end
        return a.level < b.level
    end)
    return out
end

--- drop one quest from your log (one click on its button = one quest)
function R.AbandonQuestById(questId)
    local C = C_QuestLog
    if C and C.SetSelectedQuest and C.SetAbandonQuest and C.AbandonQuest then
        C.SetSelectedQuest(questId) C.SetAbandonQuest() C.AbandonQuest()
        return true
    end
    local idx = (C and C.GetLogIndexForQuestID and C.GetLogIndexForQuestID(questId)) or (GetQuestLogIndexByID and GetQuestLogIndexByID(questId))
    if idx and SelectQuestLogEntry and SetAbandonQuest and AbandonQuest then
        SelectQuestLogEntry(idx) SetAbandonQuest() AbandonQuest()
        return true
    end
    return false
end

-- -------------------------------------------------------------- Hyjal prep ---
-- A heads-up a couple of levels before Mount Hyjal (WoW Forever's 57-60 zone) opens up: how to get in, and the one
-- thing worth doing beforehand (the Everlook flight path, the way in). Quiet otherwise; gone once you're 57.
function R.HyjalTip()
    local L = UnitLevel("player")
    if L < 55 or L >= 57 then return nil end
    local knowsEverlook = false
    local known = R.KnownFlights and R.KnownFlights() or {}
    for id, n in pairs(QuestRouteDB and QuestRouteDB.taxiNodes and QuestRouteDB.taxiNodes[UnitFactionGroup("player")] or {}) do
        if n.name and n.name:find("Everlook") and known[id] then knowsEverlook = true end
    end
    if not knowsEverlook and R.FlightName then                    -- (RestedXP's flight data, when it's there)
        for id in pairs(known) do
            local nm = R.FlightName({ id = id })
            if nm and nm:find("Everlook") then knowsEverlook = true break end
        end
    end
    return "|cff66ccffMount Hyjal at 57:|r way in from Everlook (Winterspring), south through Darkwhisper Gorge (elite demons)"
        .. (knowsEverlook and "" or ". Grab the Everlook flight path when you're near.")
end

R.MELEE = { WARRIOR = true, ROGUE = true, PALADIN = true }
--- objective time for a quest whose mobs are green to you: quicker for melee (fewer misses and glancing blows)
function R.GreenFactor(questLevel)
    local _, class = UnitClass("player")
    local lvl = UnitLevel("player")
    if R.MELEE[class] and questLevel and questLevel > 0 and questLevel <= lvl - 3 then return 0.85 end
    return 1
end

-- ----------------------------------------------------------------- dungeons ---
-- dungeon quests you can pick up or already have, by dungeon: worth one run for all of them
function R.Dungeons()
    local DB, ZDB = Q("QuestieDB"), Q("ZoneDB")
    local avail = Q("AvailableQuests") and Q("AvailableQuests").__availableQuests or {}
    local log = Q("QuestLogCache") and Q("QuestLogCache").questLog_DO_NOT_MODIFY or {}
    local XP = Q("QuestXP")
    local by = {}
    local function add(questId, have)
        local tag = DB.GetQuestTagInfo and DB.GetQuestTagInfo(questId)
        if tag ~= 81 then return end
        local q = DB.GetQuest(questId)
        local z = q and q.zoneOrSort
        if not (z and z > 0) then return end
        -- red quests (more than 3 levels above you) wait until you're closer
        local lvl = UnitLevel("player")
        if (tonumber(q.level) or 0) > lvl + (R.PLANNER_QUEST_ABOVE or 3) then return end
        local d = by[z]
        if not d then d = { id = z, name = R.ZoneName(z), n = 0, have = 0, xp = 0, pick = {} } by[z] = d end
        d.n = d.n + 1
        if have then d.have = d.have + 1 else d.pick[#d.pick + 1] = q.name end
        local ok, v = pcall(XP.GetQuestLogRewardXP, XP, questId, false)
        d.xp = d.xp + ((ok and tonumber(v)) or 0)
    end
    for id in pairs(log) do add(id, true) end
    for id in pairs(avail) do if not log[id] then add(id, false) end end
    -- and dungeons whose range (Dungeon Journal) starts more than a level above you aren't suggested yet
    local ns = rawget(_G, "ForeverDungeonJournal_NS")
    local J = type(ns) == "table" and type(ns.DB) == "table" and ns.DB or nil
    local lvl = UnitLevel("player")
    local list = {}
    for _, d in pairs(by) do
        local lo = J and d.name and J[d.name] and type(J[d.name].level) == "string" and tonumber(J[d.name].level:match("^(%d+)"))
        if d.n >= 2 and not (lo and lo > lvl + (R.PLANNER_NOW or 1)) then list[#list + 1] = d end
    end
    table.sort(list, function(a, b) return a.xp > b.xp end)
    return list
end

-- --------------------------------------------------------- kill on the way ---
-- XP from a mob of level L for you (Classic formula, rested doubles it)
local function zeroDiff(l)
    if l <= 7 then return 5 elseif l <= 9 then return 6 elseif l <= 11 then return 7 elseif l <= 15 then return 8
    elseif l <= 19 then return 9 elseif l <= 29 then return 11 elseif l <= 39 then return 12 elseif l <= 44 then return 13
    elseif l <= 49 then return 14 elseif l <= 54 then return 15 elseif l <= 59 then return 16 end
    return 17
end
local function grayLevel(l)
    if l <= 5 then return 0 elseif l <= 39 then return l - floor(l / 10) - 5 elseif l <= 59 then return l - floor(l / 5) - 1 end
    return l - 9
end
function R.MobXP(L)
    local p = UnitLevel("player")
    if L <= grayLevel(p) then return 0 end
    local base = p * 5 + 45
    local xp = (L >= p) and base * (1 + 0.05 * (L - p)) or base * (1 - (p - L) / zeroDiff(p))
    if (GetXPExhaustion and GetXPExhaustion() or 0) > 0 then xp = xp * 2 end
    return xp
end

R.KILL_DOWNTIME = 8        -- seconds of eating, looting and getting to the next one, per kill on the way
--- the lowest mob level worth killing on the way: its XP per second beats ~70% of the route's
function R.KillAdvice()
    local cur = R.current
    if not (cur and cur.score and R.MyDPS) then return nil end
    local routeRate = cur.score
    local dps = R.MyDPS()
    local p = UnitLevel("player")
    local _, class = UnitClass("player")
    for L = grayLevel(p) + 1, p + 2 do
        local hp = 42 + 13 * L + 0.72 * L * L
        local ttk = hp / max(1, dps * ((R.MELEE[class] and L < p) and 1.05 or 1))
        local rate = R.MobXP(L) / (ttk + R.KILL_DOWNTIME)
        if rate >= 0.7 * routeRate then return L, rate end
    end
    return nil
end

-- ---------------------------------------------------------------- training ---
-- new class ranks come at even levels; remembered as done when you open a trainer's window
function R.TrainAdvice(x, y, inst)
    local lvl = UnitLevel("player")
    local c = char()
    local due = lvl >= 2 and (c.trainedAt or 0) < lvl - (lvl % 2)
    if not due then return nil end
    local p, name, d = nearestTownsfolk("Class Trainer", x, y, inst)
    return p, name, d
end

-- -------------------------------------------------------- auto accept/turn-in ---
-- on by default; skipped while Shift is held, and while Questie's own auto accept / turn-in is on (no doubling)
local function autoOn(kind)
    local d = QuestRouteDB
    if not (d and d.auto) or (IsShiftKeyDown and IsShiftKeyDown()) then return false end
    local qp = Questie and Questie.db and Questie.db.profile
    if qp and ((kind == "accept" and qp.autoAccept and qp.autoAccept.enabled) or (kind == "turnin" and qp.autocomplete)) then
        return false
    end
    return true
end

-- a quest worth taking: on your route's list (available, soloable or a dungeon run you want), and not an escort
local function wanted(questId)
    if not questId or questId <= 0 then return false end
    local DB = Q("QuestieDB")
    local tag = DB and DB.GetQuestTagInfo and DB.GetQuestTagInfo(questId)
    if DB and DB.questTagIds and DB.questTagIds.ESCORT and tag == DB.questTagIds.ESCORT then return false end
    local avail = Q("AvailableQuests") and Q("AvailableQuests").__availableQuests or {}
    if not avail[questId] and not R.kb[questId] then return false end
    if R.SoloWeight then
        local w, v = R.SoloWeight(questId)
        if w == 0 and v ~= "dungeon" then return false end
    end
    return true
end

local function npcAllowed()
    local g = UnitGUID("npc")
    return not (issecretvalue and issecretvalue(g))
end

local ev = CreateFrame("Frame")
for _, e in ipairs({ "QUEST_DETAIL", "QUEST_PROGRESS", "QUEST_COMPLETE", "GOSSIP_SHOW", "QUEST_GREETING",
                     "CONFIRM_BINDER", "TRAINER_SHOW", "PLAYER_LEVEL_UP" }) do
    ev:RegisterEvent(e)
end
ev:SetScript("OnEvent", function(_, event)
    if event == "CONFIRM_BINDER" then
        -- the innkeeper's "make this your home" box: nothing is known until you actually bind (HEARTHSTONE_BOUND)
        return
    elseif event == "TRAINER_SHOW" then
        if not (IsTradeskillTrainer and IsTradeskillTrainer()) then char().trainedAt = UnitLevel("player") end
        return
    elseif event == "PLAYER_LEVEL_UP" then
        return
    end
    if inCombat() or not npcAllowed() then return end
    if event == "QUEST_DETAIL" then
        if autoOn("accept") and wanted(GetQuestID()) then AcceptQuest() end
    elseif event == "QUEST_PROGRESS" then
        if autoOn("turnin") and IsQuestCompletable() then CompleteQuest() end
    elseif event == "QUEST_COMPLETE" then
        -- only when there is nothing to choose: a reward choice is always yours
        if autoOn("turnin") and (GetNumQuestChoices() or 0) <= 1 then GetQuestReward(1) end
    elseif event == "GOSSIP_SHOW" and C_GossipInfo then
        if autoOn("turnin") and C_GossipInfo.GetActiveQuests then
            for _, q in ipairs(C_GossipInfo.GetActiveQuests() or {}) do
                if q.isComplete then C_GossipInfo.SelectActiveQuest(q.questID) return end
            end
        end
        if autoOn("accept") and C_GossipInfo.GetAvailableQuests then
            for _, q in ipairs(C_GossipInfo.GetAvailableQuests() or {}) do
                if wanted(q.questID) then C_GossipInfo.SelectAvailableQuest(q.questID) return end
            end
        end
    elseif event == "QUEST_GREETING" then
        if autoOn("turnin") then
            for i = 1, GetNumActiveQuests() do
                local _, complete = GetActiveTitle(i)
                if complete then SelectActiveQuest(i) return end
            end
        end
        if autoOn("accept") and GetAvailableQuestInfo then
            for i = 1, GetNumAvailableQuests() do
                local id = select(5, GetAvailableQuestInfo(i))
                if type(id) == "number" and wanted(id) then SelectAvailableQuest(i) return end
            end
        end
    end
end)

-- ------------------------------------------------------------ leveling pace ---
-- XP per hour of actual play, kept across sessions: time between XP gains counts up to 5 minutes, so being AFK or
-- tabbed out doesn't drag the number down. The oldest play fades out once there's more than 3 hours of it.
R.XP_TO_LEVEL = { 400, 900, 1400, 2100, 2800, 3600, 4500, 5400, 6500, 7600, 8800, 10100, 11400, 12900, 14400, 16000,
    17700, 19400, 21300, 23200, 25200, 27300, 29400, 31700, 34000, 36400, 38900, 41400, 44300, 47400, 50800, 54500,
    58600, 62800, 67100, 71600, 76100, 80800, 85700, 90700, 95800, 101000, 106300, 111800, 117500, 123200, 129100,
    135100, 141200, 147500, 153900, 160400, 167100, 173900, 180800, 187900, 195000, 202300, 209800 }
local PACE_GAP, PACE_KEEP = 300, 3 * 3600
local paceLast = { xp = nil, max = nil, level = nil, at = nil }

local function pace()
    QuestRouteCharDB = QuestRouteCharDB or {}
    QuestRouteCharDB.pace = QuestRouteCharDB.pace or { xp = 0, sec = 0 }
    return QuestRouteCharDB.pace
end

local function onXP()
    local cur, mx, lvl, now = UnitXP("player") or 0, UnitXPMax("player") or 0, UnitLevel("player"), GetTime()
    if paceLast.xp then
        local gained = lvl > paceLast.level and (paceLast.max - paceLast.xp) + cur or max(0, cur - paceLast.xp)
        if gained > 0 then
            local p = pace()
            p.xp = p.xp + gained
            p.sec = p.sec + math.min(now - paceLast.at, PACE_GAP)
            if p.sec > PACE_KEEP then local k = PACE_KEEP / p.sec p.xp, p.sec = p.xp * k, PACE_KEEP end
            paceLast.at = now
        end
    else
        paceLast.at = now
    end
    paceLast.xp, paceLast.max, paceLast.level = cur, mx, lvl
end

do
    local f = CreateFrame("Frame")
    f:RegisterEvent("PLAYER_LOGIN") f:RegisterEvent("PLAYER_XP_UPDATE") f:RegisterEvent("PLAYER_LEVEL_UP")
    f:SetScript("OnEvent", function(_, e)
        if e == "PLAYER_LEVEL_UP" then return end         -- PLAYER_XP_UPDATE follows with the new numbers
        onXP()
    end)
end

--- XP per hour of play (nil until there's 10 minutes of it), and hours of play to reach a level
function R.XPPace()
    local p = pace()
    if p.sec < 600 then return nil end
    return p.xp / p.sec * 3600
end
function R.HoursTo(target)
    local rate = R.XPPace()
    local lvl = UnitLevel("player")
    if not rate or rate <= 0 or target <= lvl then return nil end
    local need = (UnitXPMax("player") or 0) - (UnitXP("player") or 0)
    for L = lvl + 1, target - 1 do need = need + (R.XP_TO_LEVEL[L] or R.XP_TO_LEVEL[#R.XP_TO_LEVEL]) end
    return need / rate
end

-- ------------------------------------------------------- where your time goes ---
-- Every second of play goes into one bucket: fighting, running, flying, resting (standing still while hurt or out of
-- mana), standing about (talking, looting, vendors, bags) or dead. Standing still for over 5 minutes counts as away and
-- is left out. Kept across sessions, the oldest fading out after 3 hours, so the Stats tab can say what is slowing you.
local TIME_KEEP, AWAY = 3 * 3600, 300
R.TIME_CATS = { "fight", "run", "fly", "rest", "idle", "dead" }
local tLast, tStill, tPending = nil, 0, {}

local function timeStore()
    QuestRouteCharDB = QuestRouteCharDB or {}
    QuestRouteCharDB.timeUse = QuestRouteCharDB.timeUse or {}
    return QuestRouteCharDB.timeUse
end
local function plain(v) if v ~= nil and issecretvalue and issecretvalue(v) then return nil end return v end

local function timeBucket()
    if UnitIsDeadOrGhost and UnitIsDeadOrGhost("player") then return "dead" end
    if UnitOnTaxi and UnitOnTaxi("player") then return "fly" end
    if UnitAffectingCombat and UnitAffectingCombat("player") then return "fight" end
    local speed = plain(GetUnitSpeed and GetUnitSpeed("player")) or 0
    if speed > 0 then return "run" end
    local hp, hpMax = plain(UnitHealth("player")), plain(UnitHealthMax("player"))
    if hp and hpMax and hpMax > 0 and hp / hpMax < 0.95 then return "rest" end
    if UnitPowerType and UnitPowerType("player") == 0 then
        local mp, mpMax = plain(UnitPower("player", 0)), plain(UnitPowerMax("player", 0))
        if mp and mpMax and mpMax > 0 and mp / mpMax < 0.85 then return "rest" end
    end
    return "idle"
end

local function addTime(cat, secs)
    local s = timeStore()
    s[cat] = (s[cat] or 0) + secs
    local total = 0
    for _, c in ipairs(R.TIME_CATS) do total = total + (s[c] or 0) end
    if total > TIME_KEEP then
        local k = TIME_KEEP / total
        for _, c in ipairs(R.TIME_CATS) do if s[c] then s[c] = s[c] * k end end
    end
end

local function timeTick(dt)
    if dt > 5 then return end                                   -- a loading screen or a stall, not play
    local cat = timeBucket()
    if cat == "rest" or cat == "idle" then
        tStill = tStill + dt
        if tStill > AWAY then wipe(tPending) return end         -- away: left out
        tPending[cat] = (tPending[cat] or 0) + dt
        return
    end
    -- moving, fighting, flying or dead: what you stood about doing before it was real play
    if tStill <= AWAY then for c, v in pairs(tPending) do addTime(c, v) end end
    wipe(tPending)
    tStill = 0
    addTime(cat, dt)
end

do
    local f, acc = CreateFrame("Frame"), 0
    f:SetScript("OnUpdate", function(_, dt)
        acc = acc + dt
        if acc < 1 then return end
        local d = acc acc = 0
        pcall(timeTick, d)
    end)
end

--- seconds per bucket and the total, from the saved record
function R.TimeUse()
    local s = timeStore()
    local total, out = 0, {}
    for _, c in ipairs(R.TIME_CATS) do out[c] = s[c] or 0 total = total + out[c] end
    return out, total
end

--- the share of play time in each bucket, plus plain advice on the biggest drain; nil until 10 minutes are in
function R.TimeLines()
    local use, total = R.TimeUse()
    if total < 600 then return nil end
    local pct = {}
    for c, v in pairs(use) do pct[c] = v / total * 100 end
    local label = { fight = "Fighting", run = "Running", fly = "Flying", rest = "Resting", idle = "Standing about", dead = "Dead" }
    local parts = {}
    for _, c in ipairs(R.TIME_CATS) do
        if pct[c] >= 1 then parts[#parts + 1] = format("%s %d%%", label[c], floor(pct[c] + 0.5)) end
    end
    local advice
    if pct.rest >= 15 then
        advice = format("Resting is %d%% of your play: eat and drink between pulls, or carry bandages", floor(pct.rest + 0.5))
    elseif pct.run + pct.fly >= 50 then
        advice = format("Travel is %d%% of your play: do everything in a zone before moving on, and take flight paths", floor(pct.run + pct.fly + 0.5))
    elseif pct.idle >= 20 then
        advice = format("%d%% standing about (NPCs, loot, bags): sell and sort in one stop", floor(pct.idle + 0.5))
    elseif pct.dead >= 8 then
        advice = format("Dead %d%% of the time: pull fewer mobs at once, or drop quests that are above you", floor(pct.dead + 0.5))
    end
    return table.concat(parts, "   "), advice, total
end

-- the steps that took longest recently (10 minutes or more), kept by the route when it moves on
function R.RecordStepTime(key, since)
    if not (key and since) then return end
    local secs = GetTime() - since
    if secs < 600 then return end
    local name = key:match("^%a+:[%-%d]+:(.*)$") or key
    QuestRouteCharDB = QuestRouteCharDB or {}
    local list = QuestRouteCharDB.slowSteps or {}
    QuestRouteCharDB.slowSteps = list
    list[#list + 1] = { name = name, kind = key:match("^(%a+):"), mins = floor(secs / 60 + 0.5), level = UnitLevel("player") }
    while #list > 6 do table.remove(list, 1) end
end
function R.SlowSteps()
    local list = QuestRouteCharDB and QuestRouteCharDB.slowSteps or {}
    local copy = {}
    for _, e in ipairs(list) do copy[#copy + 1] = e end
    table.sort(copy, function(a, b) return a.mins > b.mins end)
    return copy
end

-- ------------------------------------------------------------- corpse arrow ---
-- Dead and released: the arrow points at your body (and goes back to the route once you're alive).
local function corpsePoint()
    local H = hbd()
    local m = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
    if not (H and m) then return nil end
    local pos
    if C_DeathInfo and C_DeathInfo.GetCorpseMapPosition then pos = C_DeathInfo.GetCorpseMapPosition(m)
    elseif GetCorpseMapPosition then local cx, cy = GetCorpseMapPosition(m) if cx and cx > 0 then return { H:GetWorldCoordinatesFromZone(cx, cy, m) } end end
    if not (pos and pos.GetXY) then return nil end
    local cx, cy = pos:GetXY()
    if not cx or (cx == 0 and cy == 0) then return nil end
    local wx, wy, wi = H:GetWorldCoordinatesFromZone(cx, cy, m)
    return wx and { wx, wy, wi } or nil
end
local function corpseUpdate()
    local ov = R.arrowOverride
    if UnitIsGhost and UnitIsGhost("player") then
        if not (ov and ov.corpse) then
            local p = corpsePoint()
            if p then R.arrowOverride = { point = p, label = "Your corpse", corpse = true } end
        end
    elseif ov and ov.corpse then
        R.arrowOverride = nil
    end
end
R.CorpseUpdate = corpseUpdate
do
    local f = CreateFrame("Frame")
    for _, e in ipairs({ "PLAYER_DEAD", "PLAYER_ALIVE", "PLAYER_UNGHOST", "PLAYER_ENTERING_WORLD", "ZONE_CHANGED_NEW_AREA" }) do
        pcall(f.RegisterEvent, f, e)
    end
    f:SetScript("OnEvent", function()
        if C_Timer and C_Timer.After then C_Timer.After(1, function() pcall(corpseUpdate) end) else pcall(corpseUpdate) end
    end)
end

-- --------------------------------------------------------------- flights ---
-- Flight times, learned: each flight you take is timed and remembered per pair of flight masters, so the next one
-- shows a countdown. Until a flight has been timed here, the route's own estimate is used.
local taxi
local function taxiStore()
    QuestRouteCharDB = QuestRouteCharDB or {}
    QuestRouteCharDB.flightTimes = QuestRouteCharDB.flightTimes or {}
    return QuestRouteCharDB.flightTimes
end
if hooksecurefunc and TakeTaxiNode and TaxiNodeName then
    hooksecurefunc("TakeTaxiNode", function(i)
        pcall(function()
            local dest, from = TaxiNodeName(i), nil
            for n = 1, (NumTaxiNodes and NumTaxiNodes() or 0) do
                if TaxiNodeGetType and TaxiNodeGetType(n) == "CURRENT" then from = TaxiNodeName(n) end
            end
            taxi = { from = from, to = dest, start = GetTime(), est = R.route and R.route[1] and R.route[1].travel
                     and R.route[1].travel.how ~= "hearth" and R.route[1].travel.time or nil }
        end)
    end)
end
do
    local f, acc = CreateFrame("Frame"), 0
    f:SetScript("OnUpdate", function(_, dt)
        acc = acc + dt
        if acc < 1 then return end
        acc = 0
        if taxi and UnitOnTaxi and not UnitOnTaxi("player") then
            local el = GetTime() - taxi.start
            if el > 15 and taxi.from and taxi.to then            -- (a flight that never started isn't a flight)
                local t = taxiStore()
                local key = taxi.from .. ">" .. taxi.to
                t[key] = t[key] and floor((t[key] + el) / 2) or floor(el)
            end
            taxi = nil
        end
    end)
end

--- while flying: { to, left (seconds or nil), elapsed }
function R.TaxiInfo()
    if not (taxi and UnitOnTaxi and UnitOnTaxi("player")) then return nil end
    local el = GetTime() - taxi.start
    local known = taxi.from and taxiStore()[taxi.from .. ">" .. taxi.to]
    local total = known or taxi.est
    return { to = taxi.to, left = total and max(0, total - el) or nil, elapsed = el, learned = known and true or false }
end

-- ----------------------------------------------------------- the quest log ---
-- The log holds 40 quests. Say so before it's full, and which ones are first to go.
R.LOG_MAX = 40
function R.LogCount()
    if C_QuestLog and C_QuestLog.GetNumQuestLogEntries then
        local _, n = C_QuestLog.GetNumQuestLogEntries()
        if n then return n end
    end
    local log = Q("QuestLogCache") and Q("QuestLogCache").questLog_DO_NOT_MODIFY or {}
    local n = 0
    for _ in pairs(log) do n = n + 1 end
    return n
end
function R.LogTip()
    local n = R.LogCount()
    if n < R.LOG_MAX - 4 then return nil end
    local drop = R.DropList()
    local first = drop[1] and drop[1][2]
    return format("|cffffaa33Quest log %d/%d:|r %s%s", n, R.LOG_MAX, n >= R.LOG_MAX and "full: finish or drop one before picking up more" or "almost full",
        first and format(" (first to drop: %s)", first:sub(1, 22)) or "")
end

-- ---------------------------------------------------------------- hand-ins ---
-- How many finished quests are waiting where, so you can see what a trip to town pays: the hand-ins within 150 yards of
-- the one you're heading to, and the rest that are waiting elsewhere.
R.HANDIN_RADIUS = 150
--- where the finished quests are handed in: { { zone, n, xp }, ... } biggest first
function R.HandInSpread()
    local steps = R.lastSteps
    if not steps then return {} end
    local byZone, list = {}, {}
    for _, s in ipairs(steps) do
        if s.kind == "turnin" and s.points and s.points[1] and s.points[1][4] then
            local z = R.ZoneOf and R.ZoneOf(s.points[1][4]) or s.points[1][4]
            local e2 = byZone[z]
            if not e2 then e2 = { id = z, zone = R.ZoneName and R.ZoneName(z) or tostring(z), n = 0, xp = 0 } byZone[z] = e2 list[#list + 1] = e2 end
            e2.n, e2.xp = e2.n + 1, e2.xp + (s.xp or 0)
        end
    end
    table.sort(list, function(x, y) return x.xp > y.xp end)
    return list
end
function R.HandInTip()
    local steps, cur = R.lastSteps, R.current
    if not (steps and cur and cur.point) then return nil end
    local hereN, hereXP, elseN, elseXP = 0, 0, 0, 0
    local near, nearD
    for _, s in ipairs(steps) do
        if s.kind == "turnin" and s.points and s.points[1] then
            local p = s.points[1]
            local d = (p[3] == cur.point[3]) and sqrt((p[1] - cur.point[1]) ^ 2 + (p[2] - cur.point[2]) ^ 2) or huge
            if d <= R.HANDIN_RADIUS then hereN, hereXP = hereN + 1, hereXP + (s.xp or 0)
            else elseN, elseXP = elseN + 1, elseXP + (s.xp or 0) end
        end
    end
    if cur.step.kind == "turnin" and hereN >= 2 then
        return format("|cff33ff33Hand-ins here:|r %d quests, +%dk XP in one stop", hereN, floor(hereXP / 100 + 0.5) / 10)
    elseif cur.step.kind ~= "turnin" and elseN >= 3 then
        -- only worth saying when they are in the zone you're in: hand-ins spread over other towns and continents aren't
        local here = R.PlayerZone and R.PlayerZone()
        local n, xp = 0, 0
        for _, z in ipairs(R.HandInSpread()) do if z.id == here then n, xp = z.n, z.xp end end
        if n >= 3 then
            return format("|cff808080%d finished quests waiting in this zone (~%dk XP)|r", n, floor(xp / 1000 + 0.5))
        end
    end
    return nil
end

-- --------------------------------------------------------------- grinding ---
-- When plain mob kills would earn more than the route's own pace, say so (it happens when the zone has little left).
function R.GrindTip()
    local cur = R.current
    if not (cur and cur.score and R.KillAdvice) then return nil end
    local L, rate = R.KillAdvice()
    if not (L and rate and rate > cur.score * 1.1) then return nil end
    local ratio = rate / cur.score
    return format("|cffffaa33Grinding|r level %d+ mobs would earn %s this route: kill what's near you", L,
        ratio >= 3 and "over 3x what you'd get from" or format("~%d%% more than", floor((ratio - 1) * 100 + 0.5)))
end

-- -------------------------------------------------------------- repairs ---
-- Gear wearing out: say so before something breaks. (No cost here: the game only tells that at a repair vendor.)
function R.RepairTip()
    if not GetInventoryItemDurability then return nil end
    local lowest, broken, sum, n = 1, 0, 0, 0
    for slot = 1, 18 do
        local cur, mx = GetInventoryItemDurability(slot)
        if cur and mx and mx > 0 then
            local f = cur / mx
            sum, n = sum + f, n + 1
            if f < lowest then lowest = f end
            if cur == 0 then broken = broken + 1 end
        end
    end
    if n == 0 then return nil end
    if broken > 0 then
        return format("|cffff4040%d piece%s of gear broken|r: repair at the next vendor", broken, broken > 1 and "s" or "")
    elseif lowest < 0.25 or sum / n < 0.5 then
        return format("|cffffaa33Gear at %d%% (worst piece %d%%)|r: repair soon", floor(sum / n * 100 + 0.5), floor(lowest * 100 + 0.5))
    end
    return nil
end

--- the other finished quests that can be handed in at the same stop as the current hand-in
function R.HandInsHere()
    local steps, cur = R.lastSteps, R.current
    if not (steps and cur and cur.step and cur.step.kind == "turnin" and cur.point) then return nil end
    local out, r2 = {}, R.HANDIN_RADIUS ^ 2
    for _, s in ipairs(steps) do
        if s.kind == "turnin" and s.questId ~= cur.step.questId and s.points then
            for _, p in ipairs(s.points) do
                if p[3] == cur.point[3] and (p[1] - cur.point[1]) ^ 2 + (p[2] - cur.point[2]) ^ 2 <= r2 then out[#out + 1] = s break end
            end
        end
    end
    return out
end

-- ------------------------------------------------------------ mob spawns ---
--- how crowded the spot you're heading to is, and the other camps of the same mobs: "9 spawns here, 2 other camps (nearest 310 yd)"
function R.SpotInfo(step, point)
    if not (step and step.kind == "objective" and point and step.points and #step.points >= 4 and R.SpotCounts) then return nil end
    local own, shared = R.SpotCounts(point, step.questId)
    local camps = {}
    for _, p in ipairs(step.points) do
        if p[3] == point[3] then
            local c
            for _, k in ipairs(camps) do
                if (k.x - p[1]) ^ 2 + (k.y - p[2]) ^ 2 <= 120 ^ 2 then c = k break end
            end
            if c then c.n = c.n + 1 else camps[#camps + 1] = { x = p[1], y = p[2], n = 1 } end
        end
    end
    local other, nearestD = 0, huge
    for _, k in ipairs(camps) do
        local d2 = (k.x - point[1]) ^ 2 + (k.y - point[2]) ^ 2
        if d2 > 120 ^ 2 and k.n >= 2 then
            other = other + 1
            nearestD = min(nearestD, sqrt(d2))
        end
    end
    local txt = format("%d spawn%s here", own, own == 1 and "" or "s")
    if other > 0 then txt = txt .. format(", %d other camp%s (nearest %d yd)", other, other > 1 and "s" or "", floor(nearestD)) end
    if shared == 1 then txt = txt .. "; another quest's mobs are here too"
    elseif shared > 1 then txt = txt .. format("; %d other quests' mobs are here too", shared) end
    return txt
end


-- ------------------------------------------------------- nearby mob scan ---
-- Looks at the enemy nameplates around you (about 40 yards, only what the game already shows) and counts the mobs
-- your quests want. Read-only: it never targets, clicks or changes anything. The game doesn't tell addons where
-- another mob stands, so a sighting is remembered at YOUR position, which is within a few yards of the group.
--   R.inView[questId]  = { n = mobs in view, t = when }
--   R.sight[questId]   = { { x, y, inst, n, t }, ... }   places where 3+ of its mobs were in view
--   R.dry              = { { x, y, inst, q, t }, ... }   spots you stood at for 20 s with none in view
R.sight, R.inView, R.dry, R.mobPos, R.danger = {}, {}, {}, {}, {}
R.SIGHT_MIN, R.SIGHT_KEEP, R.DRY_KEEP, R.DRY_AFTER = 3, 900, 600, 20
local dryStart = {}
function R.ScanMobs()
    if not (C_NamePlate and C_NamePlate.GetNamePlates and R.lastSteps and R.current and R.current.step) then return end
    if UnitOnTaxi and UnitOnTaxi("player") then return end
    if UnitIsDeadOrGhost and UnitIsDeadOrGhost("player") then return end
    local H = LibStub and LibStub("HereBeDragons-2.0", true)
    local x, y, inst
    if H then x, y, inst = H:GetPlayerWorldPosition() end
    if not x then return end
    local wanted, any = {}, false
    for _, st in ipairs(R.lastSteps) do
        if st.kind == "objective" and st.who and st.who ~= "" and (st.otype == "monster" or not st.otype) then
            wanted[st.who] = wanted[st.who] or {}
            table.insert(wanted[st.who], st)
            any = true
        elseif st.kind == "objective" and st.otype == "item" and st.mobs then
            -- drops from mobs: the same loop and marker apply to the mobs that can drop it
            for nm in pairs(st.mobs) do
                wanted[nm] = wanted[nm] or {}
                table.insert(wanted[nm], st)
                any = true
            end
        end
    end
    -- rare or roaming targets nobody routes to: noticed when one shows up on a nameplate
    local watch = {}
    for _, e in ipairs(R.lookouts or {}) do for nm in pairs(e.mobs or {}) do watch[nm] = e end end
    if not any and not next(watch) then return end
    local counts, nearestMob, posSeen, cands = {}, {}, false, {}
    for _, plate in ipairs(C_NamePlate.GetNamePlates() or {}) do
        local u = plate.namePlateUnitToken or (plate.UnitFrame and plate.UnitFrame.unit)
        if u and UnitExists(u) and UnitCanAttack("player", u) and not UnitIsDead(u)
           and not (UnitIsTapDenied and UnitIsTapDenied(u)) then
            local name = UnitName(u)
            if name and not (issecretvalue and issecretvalue(name)) then
                counts[name] = (counts[name] or 0) + 1
                if watch[name] then
                    R.spotted = R.spotted or {}
                    local t0 = GetTime()
                    if not R.spotted[name] or t0 - R.spotted[name] > 90 then
                        if R.Notice then R.Notice(format("Spotted: %s nearby (for %s)", name, watch[name].what or watch[name].quest or "a quest")) end
                    end
                    R.spotted[name] = t0
                end
                local cd2 = huge
                -- where it stands, when the game gives that (it may not for units outside your group)
                if UnitPosition then
                    local ok, my, mx, _, mi = pcall(UnitPosition, u)
                    if ok and type(my) == "number" and type(mx) == "number" and not (issecretvalue and (issecretvalue(my) or issecretvalue(mx))) then
                        posSeen = true
                        local d2 = (mx - x) ^ 2 + (my - y) ^ 2
                        cd2 = d2
                        local b = nearestMob[name]
                        if not b or d2 < b.d2 then nearestMob[name] = { x = mx, y = my, inst = mi or inst, d2 = d2 } end
                    end
                end
                cands[#cands + 1] = { plate = plate, name = name, d2 = cd2 }
            end
        end
    end
    local now = GetTime()
    -- dangerous things around (elites, or 3+ levels above you) that aren't what a quest wants: remembered for the tour
    local myLvl = UnitLevel("player") or 1
    for _, plate in ipairs(C_NamePlate.GetNamePlates() or {}) do
        local u = plate.namePlateUnitToken or (plate.UnitFrame and plate.UnitFrame.unit)
        if u and UnitExists(u) and UnitCanAttack("player", u) and not UnitIsDead(u) then
            local name, lvl, cls = UnitName(u), UnitLevel(u), UnitClassification and UnitClassification(u)
            local bad = (issecretvalue and (issecretvalue(name) or issecretvalue(lvl) or issecretvalue(cls)))
            if not bad and name and not wanted[name] and not watch[name] and lvl then
                local elite = cls == "elite" or cls == "rareelite" or cls == "worldboss"
                if lvl == -1 or lvl >= myLvl + 3 or (elite and lvl >= myLvl - 2) then
                    local mx, my = x, y
                    if UnitPosition then
                        local ok, py2, px2 = pcall(UnitPosition, u)
                        if ok and type(py2) == "number" and type(px2) == "number" and not (issecretvalue and (issecretvalue(py2) or issecretvalue(px2))) then mx, my = px2, py2 end
                    end
                    local hit
                    for _, e in ipairs(R.danger) do
                        if e.inst == inst and (e.x - mx) ^ 2 + (e.y - my) ^ 2 <= 40 ^ 2 then hit = e break end
                    end
                    if hit then hit.t = now
                    else
                        R.danger[#R.danger + 1] = { x = mx, y = my, inst = inst, t = now, name = name, lvl = lvl, elite = elite }
                        while #R.danger > 30 do table.remove(R.danger, 1) end
                        if R.Journal then R.Journal("danger", { name, format("level %s%s", tostring(lvl == -1 and "??" or lvl), elite and " elite" or "") }) end
                    end
                end
            end
        end
    end
    if R.MarkOne then pcall(R.MarkOne, R.current.step, cands) end
    if not R.scanNoted and next(counts) then
        R.scanNoted = true
        if R.Journal then R.Journal("scan", { "nameplate scan works", posSeen and "mob positions: available" or "mob positions: not available (arrow uses where you saw them)" }) end
    end
    local platesOn = GetCVar and GetCVar("nameplateShowEnemies") == "1"
    local cur = R.current
    for name, list in pairs(wanted) do
        local n = counts[name] or 0
        for _, st in ipairs(list) do
            R.inView[st.questId] = { n = n, t = now }
            local nm = nearestMob[name]
            if nm then R.mobPos[st.questId] = { x = nm.x, y = nm.y, inst = nm.inst, t = now, d = sqrt(nm.d2) }
            elseif n == 0 then R.mobPos[st.questId] = nil end
            if n >= R.SIGHT_MIN then
                local L = R.sight[st.questId] or {}
                R.sight[st.questId] = L
                local hit
                for _, e in ipairs(L) do
                    if e.inst == inst and (e.x - x) ^ 2 + (e.y - y) ^ 2 <= 40 ^ 2 then hit = e break end
                end
                if hit then hit.x, hit.y, hit.n, hit.t = x, y, max(n, hit.n or 0), now
                else
                    L[#L + 1] = { x = x, y = y, inst = inst, n = n, t = now }
                    while #L > 6 do table.remove(L, 1) end
                end
            end
        end
        -- standing at the spot you were sent to, nameplates on, and none of them here for a while
        local s = cur.step
        if platesOn and n == 0 and s.kind == "objective" and s.who == name and cur.point and cur.point[3] == inst
           and (cur.point[1] - x) ^ 2 + (cur.point[2] - y) ^ 2 <= 35 ^ 2 and not (UnitAffectingCombat and UnitAffectingCombat("player")) then
            dryStart[s.questId] = dryStart[s.questId] or now
            if now - dryStart[s.questId] >= R.DRY_AFTER then
                dryStart[s.questId] = nil
                R.dry[#R.dry + 1] = { x = cur.point[1], y = cur.point[2], inst = inst, q = s.questId, t = now }
                while #R.dry > 12 do table.remove(R.dry, 1) end
                if R.Journal then R.Journal("dry", { tostring(s.questId) .. ":" .. tostring(s.name), "no " .. name .. " in view at this spot for 20 s" }) end
                if R.MarkDirty then R.MarkDirty() end
            end
        elseif n > 0 or not (cur.point and (cur.point[1] - x) ^ 2 + (cur.point[2] - y) ^ 2 <= 35 ^ 2) then
            for _, st2 in ipairs(list) do dryStart[st2.questId] = nil end
        end
    end
end
-- routing helpers: a place where this quest's mobs were seen is worth going back to; a dry spot is not
function R.SightBonus(p, qid)
    local L, best = R.sight[qid], 0
    if not L then return 0 end
    local now = GetTime()
    for _, e in ipairs(L) do
        if p[3] == e.inst and now - e.t <= R.SIGHT_KEEP and (e.x - p[1]) ^ 2 + (e.y - p[2]) ^ 2 <= 80 ^ 2 then
            best = max(best, 150 + 20 * min(e.n or 3, 8))
        end
    end
    return best
end
function R.DryPenalty(p, qid)
    local now = GetTime()
    for _, e in ipairs(R.dry) do
        if e.q == qid and p[3] == e.inst and now - e.t <= R.DRY_KEEP and (e.x - p[1]) ^ 2 + (e.y - p[2]) ^ 2 <= 100 ^ 2 then return 400 end
    end
    return 0
end
-- how many of a step's mobs are in view right now (nil when the scan has nothing recent)
function R.InViewCount(step)
    local v = step and R.inView[step.questId]
    if v and GetTime() - v.t <= 6 then return v.n end
end
-- No direct path: the arrow only knows straight lines, not cliffs, rivers or walls. While you run toward it and the
-- straight-line distance isn't shrinking (you've run a good way and closed under a quarter of it), say so, so you
-- look for the way around instead of pushing at a ridge. Display only; it reads your own position every 1.5 s.
local dw = {}
function R.DetourTick()
    local tgt = R.arrowAim or R.arrowTarget
    local H = LibStub and LibStub("HereBeDragons-2.0", true)
    local function reset() for i = #dw, 1, -1 do dw[i] = nil end dw.key = nil R.detour = nil end
    if not (tgt and H and tgt[1] and tgt[2]) then return reset() end
    if (UnitOnTaxi and UnitOnTaxi("player")) or (UnitIsDeadOrGhost and UnitIsDeadOrGhost("player"))
       or (UnitAffectingCombat and UnitAffectingCombat("player")) then return reset() end
    local x, y, inst = H:GetPlayerWorldPosition()
    if not x or (issecretvalue and (issecretvalue(x) or issecretvalue(y))) or inst ~= tgt[3] then return reset() end
    local now = GetTime()
    local key = floor(tgt[1] / 30) .. ":" .. floor(tgt[2] / 30)
    if dw.key ~= key then reset() dw.key = key end
    local last = dw[#dw]
    if last and (x - last.x) ^ 2 + (y - last.y) ^ 2 > 150 ^ 2 then local k = dw.key reset() dw.key = k end   -- a jump: a portal, a flight landing
    dw[#dw + 1] = { x = x, y = y }
    while #dw > 8 do table.remove(dw, 1) end
    if #dw < 6 then return end
    local run = 0
    for i = 2, #dw do run = run + math.sqrt((dw[i].x - dw[i - 1].x) ^ 2 + (dw[i].y - dw[i - 1].y) ^ 2) end
    local d0 = math.sqrt((dw[1].x - tgt[1]) ^ 2 + (dw[1].y - tgt[2]) ^ 2)
    local d1 = math.sqrt((x - tgt[1]) ^ 2 + (y - tgt[2]) ^ 2)
    local closed = d0 - d1
    if d1 > 300 and run >= 90 and closed < run * 0.25 then   -- farming near the spot (circling mobs) is not a detour
        if not R.detour and R.Journal then R.Journal("detour", { format("ran %d yd, closed %d, %d yd left", floor(run), floor(max(0, closed)), floor(d1)) }) end
        local was = R.detour
        R.detour = { at = now, run = floor(run), closed = floor(max(0, closed)), d = floor(d1) }
        if not was and R.MarkDirty then R.MarkDirty() end
    elseif R.detour and (closed > run * 0.5 or d1 <= 60 or now - R.detour.at > 25) then
        R.detour = nil
        if R.MarkDirty then R.MarkDirty() end
    end
end
function R.DetourLine()
    local dt = R.detour
    if R.arrowAim and not (dt and GetTime() - dt.at <= 25) then
        return "|cffff9933No straight path:|r the arrow follows a route the RestedXP guides walk (a known way around)"
    end
    if not (dt and GetTime() - dt.at <= 25) then return nil end
    if R.arrowAim then
        return "|cffff9933No straight path:|r the arrow now follows a route the RestedXP guides walk (a known way around)"
    end
    return format("|cffff9933Not getting closer:|r ran %d yd, closed %d. No straight path - find the way around (road, ramp, bridge)", dt.run, dt.closed)
end
-- ---------------------------------------------------------- what dropped it ---
-- Questie's drop lists aren't complete (a quest item can drop from mobs it doesn't list). When you loot a quest item
-- you're after, remember which mob it came off (per character, with a count). Nothing is routed to a mob because
-- of this: the quest help just says where you've actually looted it, next to what Questie lists.
local function dropsDB()
    QuestRouteCharDB = QuestRouteCharDB or {}
    QuestRouteCharDB.drops = QuestRouteCharDB.drops or {}
    return QuestRouteCharDB.drops
end
local function wantedItems()
    local want = {}
    local DB, LC = Q("QuestieDB"), Q("QuestLogCache")
    local log = LC and LC.questLog_DO_NOT_MODIFY
    if not (log and DB) then return want end
    for qid in pairs(log) do
        local ok, quest = pcall(DB.GetQuest, qid)
        if ok and quest then
            for _, list in ipairs({ quest.Objectives or {}, quest.SpecialObjectives or {} }) do
                for _, obj in pairs(list) do
                    if obj.Type == "item" and obj.Id and not obj.Completed then want[tonumber(obj.Id)] = true end
                end
            end
        end
    end
    return want
end
local function lootSourceName()
    -- the corpse being looted: its creature id from the source GUID, named by Questie; else the target's name
    if GetLootSourceInfo then
        local ok, guid = pcall(GetLootSourceInfo, 1)
        if ok and type(guid) == "string" and not (issecretvalue and issecretvalue(guid)) then
            local id = tonumber(guid:match("^Creature%-%d+%-%d+%-%d+%-%d+%-(%d+)"))
            local DB = Q("QuestieDB")
            if id and DB and DB.GetNPC then
                local ok2, npc = pcall(DB.GetNPC, DB, id)
                if ok2 and npc and npc.name then return npc.name end
            end
        end
    end
    local n = UnitExists and UnitExists("target") and UnitName and UnitName("target")
    if n and not (issecretvalue and issecretvalue(n)) and UnitIsDead and UnitIsDead("target") then return n end
end
local lootFrame = CreateFrame("Frame")
pcall(lootFrame.RegisterEvent, lootFrame, "LOOT_OPENED")
local seenCorpse, seenOrder = {}, {}
local function triesDB()
    QuestRouteCharDB = QuestRouteCharDB or {}
    QuestRouteCharDB.tries = QuestRouteCharDB.tries or {}
    return QuestRouteCharDB.tries
end
local lootDbg
local lastDrop = {}
local function noteDrop(id, src)
    local now = GetTime()
    local k = id .. ":" .. src
    if lastDrop[k] and now - lastDrop[k] < 2 then return end   -- the window and the chat line for the same drop
    lastDrop[k] = now
    local db = dropsDB()
    db[id] = db[id] or {}
    db[id][src] = (db[id][src] or 0) + 1
    if R.Journal then R.Journal("drop", { "item " .. id, src, tostring(db[id][src]) .. "x" }) end
end
local function corpseGuid()
    if GetLootSourceInfo then
        local okg, g = pcall(GetLootSourceInfo, 1)
        if okg and type(g) == "string" and not (issecretvalue and issecretvalue(g)) then return g end
    end
    if UnitExists and UnitExists("target") and UnitIsDead and UnitIsDead("target") and UnitGUID then
        local g = UnitGUID("target")
        if type(g) == "string" and not (issecretvalue and issecretvalue(g)) then return g end
    end
end
pcall(lootFrame.RegisterEvent, lootFrame, "CHAT_MSG_LOOT")
lootFrame:SetScript("OnEvent", function(_, event, msg)
    pcall(function()
        if not R.ready then return end
        if event == "CHAT_MSG_LOOT" then
            -- auto-loot empties the window before an addon sees it, so the chat line is how a drop shows up
            if type(msg) ~= "string" or (issecretvalue and issecretvalue(msg)) then return end
            local mine = _G.LOOT_ITEM_SELF and _G.LOOT_ITEM_SELF:gsub("%%s.*$", "")
            local mine2 = _G.LOOT_ITEM_PUSHED_SELF and _G.LOOT_ITEM_PUSHED_SELF:gsub("%%s.*$", "")
            if not ((mine and mine ~= "" and msg:sub(1, #mine) == mine) or (mine2 and mine2 ~= "" and msg:sub(1, #mine2) == mine2)) then return end
            local id = tonumber(msg:match("item:(%d+)"))
            if not id then return end
            local want = wantedItems()
            if want[id] then
                local src = lootSourceName()
                if src then noteDrop(id, src) end
            end
            return
        end
        local numF = GetNumLootItems or (C_Loot and C_Loot.GetNumLootItems)
        local linkF = GetLootSlotLink or (C_Loot and C_Loot.GetLootSlotLink)
        local n = numF and numF() or 0
        local want = wantedItems()
        if not lootDbg and R.Journal then
            lootDbg = true
            local k = 0 for _ in pairs(want) do k = k + 1 end
            R.Journal("lootdbg", { "first loot window", n .. " slots", k .. " wanted items", linkF and "api ok" or "no slot api" })
        end
        if not next(want) then return end
        local src = lootSourceName()
        local guid = corpseGuid()
        -- one corpse = one try for every item you still need (a skinning window on the same corpse isn't another)
        if src and guid and not seenCorpse[guid] then
            seenCorpse[guid] = true
            seenOrder[#seenOrder + 1] = guid
            if #seenOrder > 60 then seenCorpse[table.remove(seenOrder, 1)] = nil end
            local tr = triesDB()
            for id in pairs(want) do
                tr[id] = tr[id] or {}
                tr[id][src] = (tr[id][src] or 0) + 1
            end
        end
        if linkF and src then
            for i = 1, n do
                local link = linkF(i)
                local id = type(link) == "string" and not (issecretvalue and issecretvalue(link)) and tonumber(link:match("item:(%d+)"))
                if id and want[id] then noteDrop(id, src) end
            end
        end
    end)
end)
-- corpses you've looted while you needed this item, and how many dropped it: { { name, drops, tries, pct }, ... }
function R.DropRates(itemId)
    local id = tonumber(itemId)
    local tr = id and QuestRouteCharDB and QuestRouteCharDB.tries and QuestRouteCharDB.tries[id]
    if not tr then return nil end
    local dr = QuestRouteCharDB.drops and QuestRouteCharDB.drops[id] or {}
    local out = {}
    for nm, t in pairs(tr) do
        local d = dr[nm] or 0
        out[#out + 1] = { nm, d, t, floor(100 * d / max(1, t) + 0.5) }
    end
    table.sort(out, function(a, b)
        if a[4] ~= b[4] then return a[4] > b[4] end
        if a[3] ~= b[3] then return a[3] > b[3] end
        return a[1] < b[1]
    end)
    return #out > 0 and out or nil
end
-- mobs this item has been looted from, most often first: { { name, count }, ... } or nil
function R.KnownDroppers(itemId)
    local t = itemId and QuestRouteCharDB and QuestRouteCharDB.drops and QuestRouteCharDB.drops[tonumber(itemId)]
    if not t then return nil end
    local out = {}
    for nm, c in pairs(t) do out[#out + 1] = { nm, c } end
    if #out == 0 then return nil end
    table.sort(out, function(a, b) if a[2] ~= b[2] then return a[2] > b[2] end return a[1] < b[1] end)
    return out
end

local scanFrame, scanAcc = CreateFrame("Frame"), 0
scanFrame:SetScript("OnUpdate", function(_, dt)
    scanAcc = scanAcc + dt
    if scanAcc < 1.5 then return end
    scanAcc = 0
    pcall(R.ScanMobs)
    pcall(R.DetourTick)
end)

-- where the arrow should point for the current kill step: the nearest scanned mob, when its position is known
function R.MobArrowPoint(cur)
    local st = cur and cur.step
    if not (st and st.kind == "objective") then return nil end
    local m = R.mobPos[st.questId]
    if m and GetTime() - m.t <= 4 then return { m.x, m.y, m.inst } end
end


-- ------------------------------------------------------------ spot tour ---
-- Once you're among a quest's spawn spots, the arrow walks you through them one at a time instead of sitting on one
-- point: kills go camp to camp (move on when a camp is empty), things to pick up go spot to spot (move on when you
-- reach one). Camps near a dangerous mob seen on your nameplates, and legs that would pass close to one, cost extra.
R.TOUR_RANGE, R.TOUR_VISIT_TTL, R.DANGER_KEEP, R.CAMP_R = 500, 300, 1200, 60
R.visited = {}
local tour = {}
local function segDistance(px, py, ax, ay, bx, by)
    local dx, dy = bx - ax, by - ay
    local l2 = dx * dx + dy * dy
    local t = l2 > 0 and max(0, min(1, ((px - ax) * dx + (py - ay) * dy) / l2)) or 0
    local cx, cy = ax + t * dx, ay + t * dy
    return sqrt((px - cx) ^ 2 + (py - cy) ^ 2)
end
local function dangerCost(cx, cy, inst, px, py, now)
    local c = 0
    for _, e in ipairs(R.danger) do
        if e.inst == inst and now - e.t <= R.DANGER_KEEP then
            if (e.x - cx) ^ 2 + (e.y - cy) ^ 2 <= 70 ^ 2 then c = c + 500
            elseif segDistance(e.x, e.y, px, py, cx, cy) <= 35 then c = c + 250 end
        end
    end
    return c
end
local function wasVisited(qid, x, y, inst, now)
    local L = R.visited[qid]
    if not L then return false end
    for i = #L, 1, -1 do
        local e = L[i]
        if now - e.t > R.TOUR_VISIT_TTL then table.remove(L, i)
        elseif e.inst == inst and (e.x - x) ^ 2 + (e.y - y) ^ 2 <= 45 ^ 2 then return true end
    end
    return false
end
local function markVisited(qid, x, y, inst, now)
    R.visited[qid] = R.visited[qid] or {}
    table.insert(R.visited[qid], { x = x, y = y, inst = inst, t = now })
end
local tourAt, tourOut = -1e9, nil
local function tourUpdate(cur)
    local st = cur and cur.step
    if not (st and st.kind == "objective" and st.points and #st.points >= 4 and cur.point) then tour = {} return nil end
    local isMob = st.otype == "monster" or not st.otype
    local platesOn = GetCVar and GetCVar("nameplateShowEnemies") == "1"
    if isMob and not platesOn then tour = {} return nil end       -- no way to tell an empty camp: keep to the planned spot
    local H = LibStub and LibStub("HereBeDragons-2.0", true)
    local px, py, inst
    if H then px, py, inst = H:GetPlayerWorldPosition() end
    if not px or inst ~= cur.point[3] then tour = {} return nil end
    local now = GetTime()
    local qid = st.questId
    if tour.qid ~= qid then tour = { qid = qid } end
    -- am I among its spots at all?
    local near = false
    for _, p in ipairs(st.points) do
        if p[3] == inst and (p[1] - px) ^ 2 + (p[2] - py) ^ 2 <= R.TOUR_RANGE ^ 2 then near = true break end
    end
    if not near then tour = { qid = qid } return nil end
    -- reached the target?
    if tour.x then
        local d = sqrt((tour.x - px) ^ 2 + (tour.y - py) ^ 2)
        if isMob then
            if d <= 30 then
                tour.arrived = tour.arrived or now
                local n = R.InViewCount and R.InViewCount(st)
                if n and n > 0 then tour.lastSeen = now end
                if now - (tour.lastSeen or tour.arrived) >= 6 then
                    markVisited(qid, tour.x, tour.y, inst, now)
                    tour = { qid = qid, done = (tour.done or 0) + 1 }
                end
            end
        elseif d <= 12 then
            markVisited(qid, tour.x, tour.y, inst, now)
            tour = { qid = qid, done = (tour.done or 0) + 1 }
        end
        if tour.x and (now - tour.since > 150 or dangerCost(tour.x, tour.y, inst, px, py, now) >= 500) then
            tour = { qid = qid, done = tour.done }
        end
    end
    if not tour.x then
        -- pick the next camp / spot
        local cl = {}
        for _, p in ipairs(st.points) do
            if p[3] == inst and (p[1] - px) ^ 2 + (p[2] - py) ^ 2 <= (R.TOUR_RANGE + 300) ^ 2 and not wasVisited(qid, p[1], p[2], inst, now) then
                local hit
                if isMob then
                    for _, c in ipairs(cl) do
                        if (c.x - p[1]) ^ 2 + (c.y - p[2]) ^ 2 <= R.CAMP_R ^ 2 then hit = c break end
                    end
                end
                if hit then
                    hit.x, hit.y, hit.n = (hit.x * hit.n + p[1]) / (hit.n + 1), (hit.y * hit.n + p[2]) / (hit.n + 1), hit.n + 1
                else cl[#cl + 1] = { x = p[1], y = p[2], n = 1, p = p } end
            end
        end
        local best, bc
        for _, c in ipairs(cl) do
            local d = sqrt((c.x - px) ^ 2 + (c.y - py) ^ 2)
            local cost = d - 25 * min(c.n, 8) + dangerCost(c.x, c.y, inst, px, py, now)
            if R.SightBonus then cost = cost - R.SightBonus(c.p, qid) + R.DryPenalty(c.p, qid) end
            if not bc or cost < bc then best, bc = c, cost end
        end
        if best then
            tour.x, tour.y, tour.since, tour.n, tour.arrived, tour.lastSeen = best.x, best.y, now, best.n, nil, nil
            tour.left = #cl
        else
            -- every spot was visited lately: start over
            R.visited[qid] = nil
            tour = { qid = qid }
            return nil
        end
    end
    tour.kind = isMob and "monster" or "object"
    return { tour.x, tour.y, inst }, tour.kind
end
function R.TourArrowPoint(cur)
    local now = GetTime()
    if now - tourAt >= 0.5 then
        tourAt = now
        local ok, p, k = pcall(tourUpdate, cur)
        tourOut = ok and p and { p, k } or nil
    end
    if tourOut then return tourOut[1], tourOut[2] end
end
-- one line for the tracker: where you are in the loop
function R.TourInfo()
    if not (tourOut and tour.x) then return nil end
    local H = LibStub and LibStub("HereBeDragons-2.0", true)
    local px, py
    if H then px, py = H:GetPlayerWorldPosition() end
    local d = px and sqrt((tour.x - px) ^ 2 + (tour.y - py) ^ 2)
    local txt = format("Next %s: %s%s", tour.kind == "object" and "spot" or "camp",
        d and format("%d yd", floor(d + 0.5)) or "?", (tour.n or 1) > 1 and format(", %d spawns", tour.n) or "")
    local dg = 0
    local now = GetTime()
    for _, e in ipairs(R.danger) do
        if now - e.t <= R.DANGER_KEEP and px and (e.x - px) ^ 2 + (e.y - py) ^ 2 <= 250 ^ 2 then dg = dg + 1 end
    end
    if dg > 0 then txt = txt .. format("  |cffff9933(steering around %d dangerous mob%s)|r", dg, dg > 1 and "s" or "") end
    return txt
end


-- ------------------------------------------------------------ one marker ---
-- A small bouncing skull over the nameplate of ONE mob: the nearest untagged one of the kill quest you're on, and
-- only while one is in view. It is drawn by this addon above the plate; it never targets, marks or pings anything
-- in the game (those are for groups and are not something an addon should do for you). /qroute mark turns it off.
local mk
local function marker()
    if mk then return mk end
    mk = CreateFrame("Frame", nil, UIParent)
    mk:SetSize(24, 24) mk:SetFrameStrata("HIGH")
    mk.t = mk:CreateTexture(nil, "OVERLAY")
    mk.t:SetAllPoints() mk.t:SetTexture("Interface\\TargetingFrame\\UI-RaidTargetingIcon_8")
    mk.acc = 0
    mk:SetScript("OnUpdate", function(self, dt)
        local pl = self.plate
        if not (pl and pl:IsShown()) then self:Hide() return end
        self.acc = self.acc + dt
        self:ClearAllPoints()
        self:SetPoint("BOTTOM", pl, "TOP", 0, 8 + 4 * math.sin(self.acc * 6))
    end)
    mk:Hide()
    return mk
end
function R.MarkOne(step, cands)
    local db = QuestRouteDB
    local byDrop = step and step.kind == "objective" and step.otype == "item" and step.mobs
    if (db and db.noMark) or not (step and step.kind == "objective" and (step.otype == "monster" or not step.otype or byDrop)) then
        if mk then mk:Hide() mk.plate = nil end
        return
    end
    local best
    for _, c in ipairs(cands or {}) do
        if (byDrop and step.mobs[c.name] or c.name == step.who) and (not best or c.d2 < best.d2) then best = c end
    end
    if best then
        local m = marker()
        if m.plate ~= best.plate then m.plate = best.plate m.acc = 0 end
        m:Show()
    elseif mk then mk:Hide() mk.plate = nil end
end


-- ------------------------------------------------------------ new zone ---
-- A heads-up when the route is about to take you into another zone, and a line when you get there.
-- Returns the text for the top of the tracker (or nil) and shows each notice on screen once.
local noticed = {}
local function notice(text)
    print("|cffffd100QuestRoute:|r " .. text)
    if UIErrorsFrame and UIErrorsFrame.AddMessage then pcall(UIErrorsFrame.AddMessage, UIErrorsFrame, text, 1, 0.82, 0, 1, 5) end
end
R.Notice = notice
-- lines for the tracker: what to keep an eye out for (rare or roaming targets that aren't routed to)
function R.LookoutLines()
    if not (R.lookouts and #R.lookouts > 0) then return nil end
    local out, now = {}, GetTime()
    for _, e in ipairs(R.lookouts) do
        if #out >= 2 then break end
        local names, here = {}, false
        for nm in pairs(e.mobs or {}) do
            names[#names + 1] = nm
            if R.spotted and R.spotted[nm] and now - R.spotted[nm] < 20 then here = true end
        end
        table.sort(names)
        local nm = table.concat(names, ", ")
        if #nm > 34 then nm = nm:sub(1, 31) .. "..." end
        if here then
            out[#out + 1] = format("|cff33ff33Spotted nearby:|r |cffffffff%s|r  |cffa0a0a0(%s)|r", nm, e.what or e.quest or "")
        else
            out[#out + 1] = format("|cffffd100Keep an eye out:|r |cffffffff%s|r  |cffa0a0a0rare or roams: %s%s|r", nm,
                e.what or e.quest or "", (e.left and e.left > 1) and (" x" .. e.left) or "")
        end
    end
    return out
end
function R.ZoneHeadsUp(cur)
    if not (cur and cur.step and R.PlayerZone and R.ZoneOf) then return nil end
    local here = R.PlayerZone()
    local zid
    if cur.step.kind == "travel" then zid = cur.step.zone and cur.step.zone.id
    elseif cur.point and cur.point[4] then zid = R.ZoneOf(cur.point[4]) end
    local now = GetTime()
    -- you got there
    if R.headingTo and here == R.headingTo.id and now - R.headingTo.t < 3600 then
        local Z = R.zoneStats and R.zoneStats[here]
        local nm = R.ZoneName(here)
        if not noticed["in" .. here] or now - noticed["in" .. here] > 1800 then
            noticed["in" .. here] = now
            notice(format("Welcome to %s: %s", nm, Z and format("%d quests for you here, ~%s XP", Z.n, floor((Z.xp or 0) / 100) / 10 .. "k") or "the route continues here"))
        end
        R.headingTo = nil
    end
    if not (here and zid and zid ~= here) then R.headSeen = nil return nil end
    -- only once the route has pointed there steadily for a few seconds (a one-moment flip after a reload isn't news)
    if not (R.headSeen and R.headSeen.id == zid) then R.headSeen = { id = zid, since = now } end
    if now - R.headSeen.since < 8 then return nil end
    local Z = R.zoneStats and R.zoneStats[zid]
    -- only a zone you'd settle in: a better/next zone, or one with plenty of quests for you (not a one-off errand)
    if not (Z and (Z.n >= 5 or Z == R.zoneBetter or Z == R.zoneNext)) then return nil end
    local nm = R.ZoneName(zid)
    R.headingTo = { id = zid, t = now }
    if not noticed[zid] or now - noticed[zid] > 1800 then
        noticed[zid] = now
        notice(format("New zone ahead: %s%s", nm, Z and format(" (%d quests, ~%sk XP)", Z.n, floor((Z.xp or 0) / 100) / 10) or ""))
        if R.Journal then R.Journal("zone", { "heading to " .. nm }) end
    end
    return format("|cffffd100New zone ahead:|r %s%s", nm, Z and format("  %s%d quests, ~%sk XP|r", "|cffa0a0a0", Z.n, floor((Z.xp or 0) / 100) / 10) or "")
end


-- ------------------------------------------------- items that start quests ---
-- Some loot starts a quest when you right-click it ("Picked up X which starts Y"). This finds those in your bags
-- (Questie knows which items start which quest) and says so at the top of the tracker until you've started it.
local startCache = { at = -1e9, list = {} }
function R.ItemQuests()
    local now = GetTime()
    if now - startCache.at < 5 then return startCache.list end
    startCache.at = now
    local out = {}
    startCache.list = out
    if (QuestRouteDB and QuestRouteDB.noItemQuests) or (InCombatLockdown and InCombatLockdown()) then return out end
    local QL = QuestieLoader
    local DB = QL and QL:ImportModule("QuestieDB")
    local LC = QL and QL:ImportModule("QuestLogCache")
    local nslots = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots
    local info = C_Container and C_Container.GetContainerItemInfo
    if not (DB and DB.QueryItemSingle and nslots and info) then return out end
    local inLog = LC and LC.questLog_DO_NOT_MODIFY or {}
    for bag = 0, 4 do
        for slot = 1, (nslots(bag) or 0) do
            local i = info(bag, slot)
            if i and i.itemID then
                local ok, qid = pcall(DB.QueryItemSingle, i.itemID, "startQuest")
                if ok and type(qid) == "number" and qid > 0 and not inLog[qid]
                   and not (C_QuestLog and C_QuestLog.IsQuestFlaggedCompleted and C_QuestLog.IsQuestFlaggedCompleted(qid)) then
                    local q = DB.GetQuest and DB.GetQuest(qid)
                    local lvl = q and (q.requiredLevel or q.level)
                    if q and q.name and (not lvl or lvl <= (UnitLevel("player") or 1) + 2)
                       and not q.IsRepeatable and not q.name:find("Writ", 1, true)      -- crafting writs and other repeatables: you'd only open one when you can hand it in
                       and (not R.MeetsSkill or R.MeetsSkill(q)) and (not R.CanTake or R.CanTake(q)) then
                        out[#out + 1] = { item = i.hyperlink or i.itemName or ("item " .. i.itemID), quest = q.name, level = q.level, id = qid }
                    end
                end
            end
        end
    end
    return out
end
function R.ItemQuestLines()
    local lines = {}
    for k, e in ipairs(R.ItemQuests()) do
        if k > 2 then break end
        local plain = e.item and e.item:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("|H.-|h", ""):gsub("|h", ""):gsub("[%[%]]", "")
        if plain and (plain == e.quest or plain:find(e.quest, 1, true) or e.quest:find(plain, 1, true)) then
            lines[#lines + 1] = format("|cffffd100Right-click|r %s |cffffd100to start its quest|r", e.item)
        else
            lines[#lines + 1] = format("|cffffd100Right-click|r %s |cffffd100to start|r %s", e.item, e.quest)
        end
    end
    return lines
end

-- ---------------------------------------------------------- update notice ---
-- Addons can't go online, so copies of QuestRoute tell each other their version over the hidden addon channel:
-- party, raid, guild, and one quiet chat channel of its own (QuestRouteUpdates) so it works whenever two players
-- with QuestRoute are online on the same realm. Nothing is ever shown from that channel. When a copy hears a newer
-- version it says so in chat, once per session, and only for a big update: the first two numbers of the version
-- (1.2.x after 1.1.x). Small fixes (1.1.0 to 1.1.1) say nothing. A copy that hears an older one answers with its
-- own version (at most every 2 minutes), so whoever logs in second still finds out.
do
    local PREFIX, CHANNEL = "QuestRoute", "QuestRouteUpdates"
    local GetMeta = (C_AddOns and C_AddOns.GetAddOnMetadata) or rawget(_G, "GetAddOnMetadata")
    local mine = GetMeta and GetMeta("QuestRoute", "Version") or "0"
    local function parts(v)
        local a, b, c = tostring(v):match("^(%d+)%.?(%d*)%.?(%d*)")
        return tonumber(a) or 0, tonumber(b) or 0, tonumber(c) or 0
    end
    local ma, mb, mc = parts(mine)
    local told, lastSent = false, {}
    local function send(dist, target)
        if not (C_ChatInfo and C_ChatInfo.SendAddonMessage) then return end
        local key, now = dist .. tostring(target), GetTime()
        if lastSent[key] and now - lastSent[key] < 120 then return end       -- at most once per 2 min per channel
        lastSent[key] = now
        pcall(C_ChatInfo.SendAddonMessage, PREFIX, "v:" .. mine, dist, target)
    end
    local function chanId()
        local id = GetChannelName and GetChannelName(CHANNEL)
        return (type(id) == "number" and id > 0) and id or nil
    end
    local function announce()
        if IsInGuild() then send("GUILD") end
        if IsInRaid() then send(IsInRaid(LE_PARTY_CATEGORY_INSTANCE) and "INSTANCE_CHAT" or "RAID")
        elseif IsInGroup() then send(IsInGroup(LE_PARTY_CATEGORY_INSTANCE) and "INSTANCE_CHAT" or "PARTY") end
        local id = chanId()
        if id then send("CHANNEL", id) end
    end
    -- keep the channel out of every chat window: no join notices, no text from anyone who wanders in
    local function quiet(_, _, ...)
        for i = 1, select("#", ...) do
            local v = select(i, ...)
            if type(v) == "string" and v:find(CHANNEL, 1, true) then return true end
        end
        return false
    end
    if ChatFrame_AddMessageEventFilter then
        ChatFrame_AddMessageEventFilter("CHAT_MSG_CHANNEL_NOTICE", quiet)
        ChatFrame_AddMessageEventFilter("CHAT_MSG_CHANNEL_NOTICE_USER", quiet)
        ChatFrame_AddMessageEventFilter("CHAT_MSG_CHANNEL", quiet)
        ChatFrame_AddMessageEventFilter("CHAT_MSG_CHANNEL_JOIN", quiet)
        ChatFrame_AddMessageEventFilter("CHAT_MSG_CHANNEL_LEAVE", quiet)
    end
    local function join()
        if not chanId() and JoinTemporaryChannel then pcall(JoinTemporaryChannel, CHANNEL) end
        C_Timer.After(2, function()
            for i = 1, (NUM_CHAT_WINDOWS or 10) do
                local cf = _G["ChatFrame" .. i]
                if cf and ChatFrame_RemoveChannel then pcall(ChatFrame_RemoveChannel, cf, CHANNEL) end
            end
            announce()
        end)
    end
    local f = CreateFrame("Frame")
    f:RegisterEvent("PLAYER_ENTERING_WORLD")
    f:RegisterEvent("GROUP_ROSTER_UPDATE")
    f:RegisterEvent("CHAT_MSG_ADDON")
    f:SetScript("OnEvent", function(_, event, prefix, msg, dist, sender, isInitialLogin)
        if event == "CHAT_MSG_ADDON" then
            if prefix ~= PREFIX or type(msg) ~= "string" then return end
            local v = msg:match("^v:([%d%.]+)$")
            if not v then return end
            local a, b, c = parts(v)
            if not told and (a > ma or (a == ma and b > mb)) then
                told = true
                print(format("|cff66ccffQuestRoute:|r version %s is out (you have %s). Update it in WowUp, then /reload.", v, mine))
            elseif a < ma or (a == ma and (b < mb or (b == mb and c < mc))) then
                -- they're behind: answer where we heard it, so they hear about the newer version
                if dist == "CHANNEL" then local id = chanId() if id then send("CHANNEL", id) end
                elseif dist == "GUILD" or dist == "PARTY" or dist == "RAID" or dist == "INSTANCE_CHAT" then send(dist) end
            end
            return
        end
        if event == "PLAYER_ENTERING_WORLD" then
            if C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix then C_ChatInfo.RegisterAddonMessagePrefix(PREFIX) end
            C_Timer.After(15, join)             -- the game's own channels join first
        else
            C_Timer.After(3, announce)
        end
    end)
end

-- ------------------------------------------------------------ bug reports ---
-- Off unless a character name is filled in on the settings page ("Send QuestRoute errors to"). Then QuestRoute's own
-- errors go to that character as a hidden addon whisper (nothing shows in either chat window): only the version, the
-- file name and line, and the error text, cut to 200 characters with links and colors removed. Each error is sent
-- once per version. The receiving copy keeps the last 50 in the journal's "Bug reports" page.
do
    local PREFIX = "QuestRouteErr"
    local GetMeta = (C_AddOns and C_AddOns.GetAddOnMetadata) or rawget(_G, "GetAddOnMetadata")
    local ver = GetMeta and GetMeta("QuestRoute", "Version") or "?"
    local queue, seenNow, hooked = {}, {}, false
    local function target()
        local n = QuestRouteDB and QuestRouteDB.reportTo
        n = type(n) == "string" and n:match("^%s*(.-)%s*$") or ""
        return n ~= "" and n or nil
    end
    -- when that player isn't online the game says "No player named ... is currently playing": hide that line,
    -- keep the report for later and wait 5 minutes before trying again
    local lastSent, failedAt = nil, -1e9
    if ChatFrame_AddMessageEventFilter then
        ChatFrame_AddMessageEventFilter("CHAT_MSG_SYSTEM", function(_, _, msg)
            local t = target()
            if not (t and type(msg) == "string" and ERR_CHAT_PLAYER_NOT_FOUND_S) then return false end
            if msg == format(ERR_CHAT_PLAYER_NOT_FOUND_S, t) then
                failedAt = GetTime()
                if lastSent then table.insert(queue, 1, lastSent) lastSent = nil end
                return true
            end
            return false
        end)
    end
    local function clean(msg)
        local s = tostring(msg or "")
        s = s:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("|H.-|h", ""):gsub("|h", "")
        s = s:gsub("%[string \"@?([^\"]-)\"%]", "%1")
        s = s:gsub("[Uu]sers[/\\][^/\\%s]+", "Users")            -- a Windows user name, should one ever appear
        s = s:gsub("%a:([/\\])", "%1")                            -- drive letters
        s = s:gsub("[^%s:]*[/\\]([%w_%-]+%.lua)", "%1")          -- any folder path: keep the file name only
        s = s:gsub("[\r\n\t]+", " ")
        return s:sub(1, 200)
    end
    function R.ReportError(msg)
        if not target() then return end
        local c = clean(msg)
        if c == "" or seenNow[c] then return end
        seenNow[c] = true
        QuestRouteDB = QuestRouteDB or {}
        QuestRouteDB.reportsSent = QuestRouteDB.reportsSent or {}
        local key = ver .. "|" .. c
        if QuestRouteDB.reportsSent[key] then return end
        QuestRouteDB.reportsSent[key] = true
        queue[#queue + 1] = c
    end
    -- the game's error handler, wrapped only while reports are on: errors from QuestRoute's files are passed on
    -- here, and everything still goes to the handler that was there before (BugSack, BugTabs or the game's own)
    local function hook()
        if hooked or not (geterrorhandler and seterrorhandler) then return end
        local prev = geterrorhandler()
        if not prev then return end
        hooked = true
        seterrorhandler(function(msg, ...)
            if type(msg) == "string" and msg:find("QuestRoute", 1, true) then pcall(R.ReportError, msg) end
            return prev(msg, ...)
        end)
    end
    R.ReportHook = hook
    local lastErr
    local f = CreateFrame("Frame")
    f:RegisterEvent("PLAYER_LOGIN")
    f:RegisterEvent("CHAT_MSG_ADDON")
    f:SetScript("OnEvent", function(_, event, prefix, msg, dist, sender)
        if event == "PLAYER_LOGIN" then
            if C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix then C_ChatInfo.RegisterAddonMessagePrefix(PREFIX) end
            if target() then hook() end
            return
        end
        if prefix ~= PREFIX or dist ~= "WHISPER" or type(msg) ~= "string" then return end
        local v, text = msg:match("^([%d%.]+)|(.+)$")
        if not v then return end
        QuestRouteDB = QuestRouteDB or {}
        local list = QuestRouteDB.reports or {}
        QuestRouteDB.reports = list
        local from = tostring(sender or "?"):gsub("%-.*", "")
        for _, r in ipairs(list) do
            if r.from == from and r.text == text and r.v == v then r.n, r.t = (r.n or 1) + 1, time() return end
        end
        table.insert(list, 1, { t = time(), from = from, v = v, text = text:sub(1, 220), n = 1 })
        while #list > 50 do table.remove(list) end
        if R.ReportsChanged then R.ReportsChanged() end
    end)
    -- send what's queued, one every 2 seconds; also pick up errors QuestRoute caught itself (R.err)
    local acc = 0
    f:SetScript("OnUpdate", function(_, el)
        acc = acc + el
        if acc < 2 then return end
        acc = 0
        if not target() then return end
        if R.err and R.err ~= lastErr then lastErr = R.err pcall(R.ReportError, R.err) end
        if GetTime() - failedAt < 300 then return end
        local c = table.remove(queue, 1)
        lastSent = c
        if c and C_ChatInfo and C_ChatInfo.SendAddonMessage then
            pcall(C_ChatInfo.SendAddonMessage, PREFIX, ver .. "|" .. c, "WHISPER", target())
        end
    end)
    R.CleanError = clean            -- (for the test harness)
end

-- ------------------------------------------------- quest order from your own guides ---
-- If RestedXP is installed, the quest order of the guides it has loaded for you (the free ones, and any you own) is
-- read in game and used as a hint for the route, the same way the shared copy's built-in list would be. Nothing is
-- saved outside this PC. The route still plans around your own quest log and where you are.
-- Runs once per session, a guide per frame, out of combat; the result is kept (per faction) until RestedXP's guide
-- list changes. When QuestRoute already has a built-in list (KB.lua), this only checks how well the two agree.
do
    local A, fac
    local function shippedKB() local k = R.KB and R.KB[fac] return (k and next(k)) and k or nil end
    local function guideKey(gl)
        local GetMeta = (C_AddOns and C_AddOns.GetAddOnMetadata) or rawget(_G, "GetAddOnMetadata")
        return (GetMeta and GetMeta("RXPGuides", "Version") or "?") .. ":" .. #gl
    end
    local function levels(g)
        local a, b = tostring(g.name or ""):match("^(%d+)%-(%d+)")
        return tonumber(a) or 99, tonumber(b) or tonumber(a) or 99
    end
    local function apply(kb, list)
        if shippedKB() then return end                      -- the built-in list stays in charge
        R.KB = R.KB or {}
        R.KB_GUIDES = R.KB_GUIDES or {}
        R.KB[fac], R.KB_GUIDES[fac] = kb, list
        R.kb = kb
        if R.MarkDirty then R.MarkDirty() end
    end
    local co
    local function build()
        local gl = {}
        for _, g in pairs(A.guides) do
            if type(g) == "table" and not g.empty and g.name and levels(g) < 99 then gl[#gl + 1] = g end
        end
        table.sort(gl, function(a, b)
            local x, y = levels(a), levels(b)
            if x ~= y then return x < y end
            return tostring(a.name) < tostring(b.name)
        end)
        local key = guideKey(gl)
        QuestRouteDB = QuestRouteDB or {}
        QuestRouteDB.kbCache = QuestRouteDB.kbCache or {}
        local c = QuestRouteDB.kbCache[fac]
        if c and c.key == key and c.kb then apply(c.kb, c.list) return end
        local kb, list, order = {}, {}, 0
        for _, g in ipairs(gl) do
            local lo, hi = levels(g)
            local full = g
            if not g.steps and A.FetchGuide then
                local ok, f = pcall(A.FetchGuide, A, g)
                if ok and type(f) == "table" then full = f end
            end
            for _, st in ipairs(type(full.steps) == "table" and full.steps or {}) do
                for _, e in ipairs(type(st.elements) == "table" and st.elements or {}) do
                    if e.tag == "accept" and type(e.questId) == "number" and not kb[e.questId] then
                        order = order + 1
                        kb[e.questId] = { lo, order }
                    end
                end
            end
            list[#list + 1] = { lo, hi, (tostring(g.name):gsub("^%d+%-%d+%s*", "")) }
            coroutine.yield()
        end
        -- how well this agrees with the built-in list, if there is one (checked on the PC that has both)
        local ship, n, both = shippedKB(), 0, 0
        for id in pairs(kb) do n = n + 1 if ship and ship[id] then both = both + 1 end end
        QuestRouteDB.kbRuntime = { at = time(), guides = #gl, quests = n, inShipped = ship and both or nil }
        QuestRouteDB.kbCache[fac] = { key = key, kb = kb, list = list }
        apply(kb, list)
    end
    local f = CreateFrame("Frame")
    local wait = 30
    f:SetScript("OnUpdate", function(self, el)
        if wait > 0 then wait = wait - el return end
        if InCombatLockdown and InCombatLockdown() then return end
        if not co then
            A = rawget(_G, "RXP")
            fac = UnitFactionGroup("player")
            if not (type(A) == "table" and type(A.guides) == "table") then self:SetScript("OnUpdate", nil) return end
            co = coroutine.create(build)
        end
        local ok, err = coroutine.resume(co)
        if not ok then R.err = "guide order: " .. tostring(err) end
        if coroutine.status(co) == "dead" then self:SetScript("OnUpdate", nil) end
    end)
end
