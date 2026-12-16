-- QuestRoute: a live questing route, planned from Questie's data and your RestedXP guides.
--
-- Every few seconds it looks at three kinds of step:
--   turn-in   a quest in your log that is ready to hand in (its finisher's spawns)
--   objective a quest in your log still to do (the spawns of what is left: mobs, objects, drop sources)
--   pick-up   a quest Questie shows as available to you (its giver's spawns)
-- and scores each as XP per second: the quest's XP (Questie's own estimate, scaled to your level) over the walk
-- there plus the time the step takes. Quests that appear in a RestedXP guide for your faction score higher (they are
-- the ones a speedrun route thought worth doing). The route is then chained greedily: the best step from where you
-- stand, the best step from there, and so on.
-- Reads only. It never accepts, abandons or turns in anything.
local ADDON, R = ...

local floor, sqrt, atan2, min, max, huge = math.floor, math.sqrt, math.atan2 or math.atan, math.min, math.max, math.huge
local format = string.format

R.SPEED = 7            -- yards per second on foot
R.MOUNT_SPEED = 11     -- (60% mount)
R.T_TALK = 12          -- seconds to pick up or hand in
R.T_PER_OBJECTIVE = 22 -- seconds per thing still to kill/collect/use
R.T_OBJ_MAX = 420
R.GUIDE_BONUS = 1.35   -- quests in a RestedXP guide for your faction
R.MAX_SPAWNS = 40      -- spawns kept per step (evenly sampled), for speed
R.CHAIN = 9            -- steps planned ahead
-- looking ahead: the first step is chosen among the best few by what it leads to, the next few steps from there
-- (up to 20 minutes of them), not by itself alone, so a cluster of quests beats a lone far hand-in
R.LOOKAHEAD, R.LOOK_STEPS, R.LOOK_HORIZON = 6, 4, 1200
R.LOOK_FLIGHT_OVERHEAD = 240   -- seconds: walking to a flight master, waiting, landing, walking from it
-- quests done together: objectives whose spots are within R.OVERLAP yards of each other are worked at the same
-- time, so doing one also does the others; together they take R.OVERLAP_WORK of their separate time
R.OVERLAP, R.OVERLAP_WORK = 150, 0.4
-- staying put: while the zone you're in still has quests that suit you (at your level, soloable), a step in
-- another zone costs R.LEAVE_ZONE extra seconds: the trip's overheads, and coming back for what you left behind.
-- When what's left here is grey, too high or group content, the zone stops holding you.
R.STAY_MIN = 3            -- quests at your level left here to keep you here
R.LEAVE_ZONE = 300        -- seconds a step in another zone is charged while you should stay
R.QUEST_ABOVE = 3         -- a quest more than this many levels above you doesn't count as "suits you"
R.QUEST_COST = { pickup = 300, objective = 60, turnin = 30 }  -- seconds of a quest still ahead after this step
R.CHAIN_SHARE = 0.25   -- how much of a quest chain's later XP a pick-up or hand-in is worth now

local Q = {}           -- Questie modules, filled in once Questie is ready
R.ESCORT_WAIT, R.ESCORT_RUN = 0, 240   -- seconds, both guesses: no respawn wait is counted (nothing to base it on), the escort itself is about 4 minutes
-- extra time an escort quest costs: the wait for the NPC to spawn unless you can see it now, plus the escort
local function isEscort(questId)
    local DB = Q.QuestieDB
    local ok, tag = pcall(function() return DB and DB.GetQuestTagInfo and DB.GetQuestTagInfo(questId) end)
    return ok and tag and DB.questTagIds and DB.questTagIds.ESCORT and tag == DB.questTagIds.ESCORT or false
end
R.IsEscort = isEscort
--- how long you've waited for escorts to be free (measured: arriving at the giver until the quest is yours);
--- this escort's own average after 1 wait, else the average of all escorts after 2, else R.ESCORT_WAIT
function R.EscortWait(questId)
    local W = QuestRouteDB and QuestRouteDB.escortWait
    if not W then return R.ESCORT_WAIT end
    local e = W[questId]
    if e and e.n >= 1 then return e.sum / e.n end
    local n, sum = 0, 0
    for _, v in pairs(W) do n, sum = n + v.n, sum + v.sum end
    if n >= 2 then return sum / n end
    return R.ESCORT_WAIT
end
local function escortExtra(questId)
    if not isEscort(questId) then return 0 end
    local seen = R.InViewCount and R.InViewCount({ questId = questId })
    return R.ESCORT_RUN + ((seen and seen > 0) and 0 or R.EscortWait(questId))
end
R.EscortExtra = escortExtra
local HBD
R.ready = false
R.skipped = {}         -- questId -> true: skipped for this session (/qroute skip)

-- ------------------------------------------------------------- setup ---
function R.Init()
    if R.ready then return true end
    if not (QuestieLoader and Questie and Questie.API and Questie.API.isReady) then return false end
    for _, name in ipairs({ "QuestieDB", "ZoneDB", "QuestXP", "AvailableQuests", "QuestLogCache", "QuestieQuest", "QuestiePlayer" }) do
        Q[name] = QuestieLoader:ImportModule(name)
    end
    HBD = (LibStub and LibStub("HereBeDragons-2.0", true)) or QuestieLoader:ImportModule("HBD")
    if not (HBD and HBD.GetWorldCoordinatesFromZone and Q.QuestieDB.GetQuest) then return false end
    R.faction = UnitFactionGroup("player")
    R.kb = R.KB and R.KB[R.faction] or {}
    R.ready = true
    return true
end

-- ----------------------------------------------------------- geometry ---
-- world positions (yards; x grows to the west, y to the north) for a zone-and-percent spawn list, cached
local worldCache = {}
local function toWorld(spawns)
    local out = {}
    if type(spawns) ~= "table" then return out end
    for areaId, list in pairs(spawns) do
        local uiMap = Q.ZoneDB:GetUiMapIdByAreaId(areaId)
        if uiMap and type(list) == "table" then
            for _, s in ipairs(list) do
                if s[1] and s[1] >= 0 and s[2] and s[2] >= 0 then
                    local x, y, inst = HBD:GetWorldCoordinatesFromZone(s[1] / 100, s[2] / 100, uiMap)
                    if x then out[#out + 1] = { x, y, inst, areaId, s[1], s[2] } end
                end
            end
        end
    end
    if #out > R.MAX_SPAWNS then          -- keep an even sample
        local kept, step = {}, #out / R.MAX_SPAWNS
        for i = 1, R.MAX_SPAWNS do kept[i] = out[floor((i - 1) * step) + 1] end
        out = kept
    end
    return out
end

-- how packed a mob's spawns are: the most of its spawn points inside one 120-yard circle (all of Questie's points,
-- not the thinned list the planner uses). Cached per mob.
local densCache = {}
local function packedSpawns(key, spawns, inst)
    local ck = key .. "@" .. tostring(inst)
    local v = densCache[ck]
    if v ~= nil then return v or nil end
    local pts = {}
    if type(spawns) == "table" then
        for areaId, list in pairs(spawns) do
            local uiMap = Q.ZoneDB:GetUiMapIdByAreaId(areaId)
            if uiMap and type(list) == "table" then
                for _, s in ipairs(list) do
                    if s[1] and s[1] >= 0 and s[2] and s[2] >= 0 then
                        local x, y, i = HBD:GetWorldCoordinatesFromZone(s[1] / 100, s[2] / 100, uiMap)
                        if x and i == inst then pts[#pts + 1] = { x, y } end
                    end
                end
            end
        end
    end
    if #pts == 0 then densCache[ck] = false return nil end
    if #pts > 400 then local kept, st = {}, #pts / 400 for i = 1, 400 do kept[i] = pts[floor((i - 1) * st) + 1] end pts = kept end
    local best = 0
    for i = 1, #pts do
        local c = 0
        for j = 1, #pts do
            local dx, dy = pts[i][1] - pts[j][1], pts[i][2] - pts[j][2]
            if dx * dx + dy * dy <= 120 * 120 then c = c + 1 end
        end
        if c > best then best = c end
    end
    local res = { best, #pts, pts }
    densCache[ck] = res
    return res
end

local function npcOrObjectPoints(kind, ids, needFriendly)
    local pts, name = {}, nil
    for _, id in pairs(ids or {}) do
        local key = kind .. id
        local cached = worldCache[key]
        if not cached then
            local e = (kind == "n") and Q.QuestieDB:GetNPC(id) or Q.QuestieDB:GetObject(id)
            cached = { pts = {}, name = e and e.name, friendly = e and (kind == "o" or e.friendly) }
            if e and e.spawns then cached.pts = toWorld(e.spawns) end
            worldCache[key] = cached
        end
        if (not needFriendly) or cached.friendly then
            for _, p in ipairs(cached.pts) do pts[#pts + 1] = p end
            name = name or cached.name
        end
    end
    return pts, name
end

-- nearest point of a step to (x, y) on instance inst: distance in yards and the point
local function nearest(points, x, y, inst)
    local best, bp = huge, nil
    for _, p in ipairs(points) do
        if p[3] == inst then
            local dx, dy = p[1] - x, p[2] - y
            local d = dx * dx + dy * dy
            if d < best then best, bp = d, p end
        end
    end
    return bp and sqrt(best) or huge, bp
end

-- ------------------------------------------------------- where the mobs are ---
-- A kill or collect step lists every place its mobs spawn. Which spot to go to isn't just the nearest: a camp with
-- many spawns is quicker to clear than a lone one, and a spot where other quests' mobs are too does two jobs at once.
-- The spawn points of every objective in the plan are counted in 70-yard cells (and the 8 around), once per plan.
R.CELL, R.SPOT_DENSE, R.SPOT_SHARED = 70, 400, 60
local spotGrid = nil
function R.BuildSpotGrid(steps)
    local g, cell = {}, R.CELL
    for _, s in ipairs(steps) do
        if s.kind == "objective" then
            for _, p in ipairs(s.points) do
                local k = p[3] .. ":" .. floor(p[1] / cell) .. ":" .. floor(p[2] / cell)
                local c = g[k]
                if not c then c = {} g[k] = c end
                c[s.questId] = (c[s.questId] or 0) + 1
            end
        end
    end
    spotGrid = g
end
--- spawns of this quest around a point, and how many other quests have spawns there too
function R.SpotCounts(p, questId)
    if not (spotGrid and p) then return 1, 0 end
    local cx, cy = floor(p[1] / R.CELL), floor(p[2] / R.CELL)
    local own, others = 0, {}
    for dx = -1, 1 do
        for dy = -1, 1 do
            local c = spotGrid[p[3] .. ":" .. (cx + dx) .. ":" .. (cy + dy)]
            if c then
                for q, n in pairs(c) do
                    if q == questId then own = own + n else others[q] = (others[q] or 0) + n end
                end
            end
        end
    end
    local m = 0
    for _, n in pairs(others) do if n >= 2 then m = m + 1 end end
    return own, m
end
-- distance and spot for a step from (x, y): the nearest, except that a mob step far enough away goes to the spot that
-- is best once its crowding is counted (within 250 yards of the nearest one)
local function spotFor(s, x, y, inst)
    local d, p = nearest(s.points, x, y, inst)
    if s.kind ~= "objective" or not spotGrid or #s.points < 6 then return d, p end
    if d <= (R.POINT_FREE or 150) and not (R.DryPenalty and p and R.DryPenalty(p, s.questId) > 0) then return d, p end
    local best, bp, bd = huge, p, d
    local lim = (d + 250) ^ 2
    for _, q in ipairs(s.points) do
        if q[3] == inst then
            local dx, dy = q[1] - x, q[2] - y
            local dd = dx * dx + dy * dy
            if dd <= lim then
                local dist = sqrt(dd)
                local own, others = R.SpotCounts(q, s.questId)
                local cost = dist + R.SPOT_DENSE / (own + 1) - R.SPOT_SHARED * min(others, 3)
                if R.SightBonus then cost = cost - R.SightBonus(q, s.questId) + R.DryPenalty(q, s.questId) end
                if cost < best then best, bp, bd = cost, q, dist end
            end
        end
    end
    return bd, bp
end
R.SpotFor = spotFor

-- -------------------------------------------------------------- steps ---
-- XP a quest gives you now. Questie's figure follows this client's rule (full XP up to 5 levels above the quest,
-- then 80%, 60%, 50%). Each hand-in is checked against it (QuestRouteDB.xpLearn, by levels below you): when what
-- you really got keeps differing from the figure for a level gap, later figures for that gap are scaled to match.
R.xpRaw = {}                                      -- questId = { raw figure, your level, quest level }
local qlvCache = {}
local function xpCorrection(gap)
    local t = QuestRouteDB and QuestRouteDB.xpLearn and QuestRouteDB.xpLearn[gap]
    if t and (t.n or 0) >= 3 and (t.sum or 0) > 0 then
        local f = t.sum / t.n
        if math.abs(f - 1) > 0.1 then return math.max(0.3, math.min(1.5, f)) end
    end
    return 1
end
local function questXP(questId)
    local ok, xp = pcall(Q.QuestXP.GetQuestLogRewardXP, Q.QuestXP, questId, false)
    xp = ok and tonumber(xp) or 0
    local ql = qlvCache[questId]
    if ql == nil then
        local okq, q = pcall(Q.QuestieDB.GetQuest, questId)
        ql = okq and q and tonumber(q.level or q.questLevel) or false
        qlvCache[questId] = ql
    end
    if xp <= 0 then                                   -- no data: a rough figure from its level
        local lvl = ql or UnitLevel("player")
        xp = max(50, (lvl or 1) * 45)
        return xp
    end
    local pl = UnitLevel("player")
    R.xpRaw[questId] = { xp, pl, ql }
    if ql and pl > ql then xp = xp * xpCorrection(min(pl - ql, 12)) end
    return xp
end

--- what the hand-ins so far taught about quest XP, one line per level gap
function R.XPLearned()
    local out = {}
    local t = QuestRouteDB and QuestRouteDB.xpLearn or {}
    for gap = 0, 12 do
        local e = t[gap]
        if e and (e.n or 0) > 0 then out[#out + 1] = format("%d level%s below: %d hand-in%s, got %d%% of the figure", gap, gap == 1 and "" or "s", e.n, e.n == 1 and "" or "s", floor(e.sum / e.n * 100 + 0.5)) end
    end
    return out
end

local function inGuide(questId) return R.kb[questId] ~= nil end

-- the remaining objective spawns of a quest in the log, and how many things are left to do.
-- Targets that don't stay in one place (rare spawns, or patrols with only a spot or two) aren't routed to: they come
-- back as a "keep an eye out" note instead (the 6th value: { left, mobs = {names}, what })
local function roaming(sd, npts)
    if sd.IsRare then return true end
    local wp = sd.Waypoints
    return wp and next(wp) ~= nil and npts <= 3 or false
end
local function objectivePoints(quest)
    local pts, left, what, kind, total = {}, 0, nil, nil, 0
    local rtotal = 0 -- what the unfinished objectives need (finished ones don't count)
    local roam, item
    local mobs = {}
    local objs = {}   -- each unfinished objective: { name, needed, got }
    local function take(list)
        for _, obj in pairs(list or {}) do
            local needed, got = tonumber(obj.Needed), tonumber(obj.Collected)
            total = total + max(1, needed or 1)
            if (not obj.Completed) and not (needed and got and got >= needed) then
                local n = max(1, (needed or 1) - (got or 0))
                rtotal = rtotal + max(1, needed or 1)
                local nm = tostring(obj.Description or obj.Text or "")
                nm = nm:gsub("%s+slain$", ""):gsub("%s+killed$", "")
                objs[#objs + 1] = { name = nm, need = needed or 1, got = got or 0 }
                local common, rare = 0, {}
                for _, sd in pairs(obj.spawnList or {}) do
                    local key = "s" .. quest.Id .. ":" .. tostring(sd.Name) .. ":" .. tostring(sd.Id or "")
                    local c = worldCache[key]
                    if not c then c = toWorld(sd.Spawns) worldCache[key] = c end
                    if QuestRouteDB and QuestRouteDB.noLookout or not roaming(sd, #c) then
                        for _, p in ipairs(c) do pts[#pts + 1] = p end
                        what = what or sd.Name
                        if sd.Name then mobs[sd.Name] = true end
                        common = common + 1
                    elseif sd.Name then
                        rare[#rare + 1] = sd.Name
                    end
                end
                if common > 0 or #rare == 0 then
                    left = left + n
                    what = what or obj.Description or obj.Text
                else
                    roam = roam or { left = 0, mobs = {}, what = obj.Description or obj.Text }
                    roam.left = roam.left + n
                    for _, nm in ipairs(rare) do roam.mobs[nm] = true end
                end
                kind = kind or obj.Type
                if obj.Type == "item" and not item then item = obj.Description or obj.Text end
            end
        end
    end
    take(quest.Objectives)
    take(quest.SpecialObjectives)
    return pts, left, what, kind, total, roam, item, mobs, rtotal, objs
end

-- --------------------------------------------------------------- chains ---
-- What a quest leads to: the XP of the follow-ups it unlocks (childQuests / nextQuestInChain), down the chain,
-- counting only ones you can do (race, class) and haven't done. Each link further down counts a little less.
R.CHAIN_DISCOUNT, R.CHAIN_DEPTH = 0.85, 12
local chainCache, chainLevel = {}, nil

local function done(questId)
    if C_QuestLog and C_QuestLog.IsQuestFlaggedCompleted then
        local ok, v = pcall(C_QuestLog.IsQuestFlaggedCompleted, questId)
        if ok then return v end
    end
    local c = Questie and Questie.db and Questie.db.char and Questie.db.char.complete
    return c and c[questId] and true or false
end

local function canDo(quest)
    local P = Q.QuestiePlayer
    if P and P.HasRequiredRace and quest.requiredRaces and not P.HasRequiredRace(quest.requiredRaces) then return false end
    if P and P.HasRequiredClass and quest.requiredClasses and not P.HasRequiredClass(quest.requiredClasses) then return false end
    return true
end

local function followUps(quest)
    local list, seen = {}, {}
    for _, id in pairs(quest.childQuests or {}) do if not seen[id] then seen[id] = true list[#list + 1] = id end end
    local n = quest.nextQuestInChain
    if n and n ~= 0 and not seen[n] then list[#list + 1] = n end
    return list
end

-- XP and number of quests the chain after questId still holds for you
function R.Chain(questId)
    local lvl = UnitLevel("player")
    if chainLevel ~= lvl then wipe(chainCache) chainLevel = lvl end
    local c = chainCache[questId]
    if c then return c[1], c[2], c[3] end
    local xpSum, count, rawSum, visited = 0, 0, 0, { [questId] = true }
    local function walk(id, depth, weight)
        if depth > R.CHAIN_DEPTH then return end
        local q = Q.QuestieDB.GetQuest(id)
        if not q then return end
        for _, nextId in ipairs(followUps(q)) do
            if not visited[nextId] then
                visited[nextId] = true
                local nq = Q.QuestieDB.GetQuest(nextId)
                if nq and canDo(nq) and not done(nextId) and not nq.IsRepeatable then
                    local w = weight * R.CHAIN_DISCOUNT
                    xpSum = xpSum + questXP(nextId) * w
                    rawSum = rawSum + questXP(nextId)
                    count = count + 1
                    walk(nextId, depth + 1, w)
                end
            end
        end
    end
    walk(questId, 1, 1)
    chainCache[questId] = { xpSum, count, rawSum }
    return xpSum, count, rawSum
end

--- seconds left on a timed quest (one with a countdown), or nil
function R.TimedLeft(questId)
    if not (C_QuestLog and C_QuestLog.GetTimeAllowed) then return nil end
    local ok, total, elapsed = pcall(C_QuestLog.GetTimeAllowed, questId)
    if ok and type(total) == "number" and total > 0 then return max(0, total - (type(elapsed) == "number" and elapsed or 0)) end
end

-- every step worth considering right now
R.lookouts = {}            -- things to keep an eye out for (rare or roaming targets), rebuilt with every plan
function R.Candidates()
    local steps = {}
    R.lookouts = {}
    local inLog = {}
    local log = Q.QuestLogCache.questLog_DO_NOT_MODIFY or {}
    for questId in pairs(log) do
        inLog[questId] = true
        local quest = (not R.skipped[questId]) and Q.QuestieDB.GetQuest(questId)
        if quest then
            local xp = questXP(questId)
            local ok, ready = pcall(Q.QuestieQuest.IsReadyToTurnIn, quest)
            if ok and ready then
                local p1, n1 = npcOrObjectPoints("n", quest.Finisher and quest.Finisher.NPC, true)
                local p2, n2 = npcOrObjectPoints("o", quest.Finisher and quest.Finisher.GameObject, false)
                for _, p in ipairs(p2) do p1[#p1 + 1] = p end
                if #p1 > 0 then
                    steps[#steps + 1] = { kind = "turnin", questId = questId, name = quest.name, who = n1 or n2,
                                          points = p1, xp = xp, work = R.T_TALK }
                end
            else
                local pts, left, what, otype, total, roam, itemName, srcMobs, rtotal, objs = objectivePoints(quest)
                if roam then
                    R.lookouts[#R.lookouts + 1] = { questId = questId, quest = quest.name, left = roam.left, what = roam.what, mobs = roam.mobs }
                end
                if #pts > 0 then
                    steps[#steps + 1] = { kind = "objective", questId = questId, name = quest.name, who = what, item = itemName, mobs = srcMobs,
                                          points = pts, xp = xp, left = left, total = total, rtotal = rtotal, objs = objs, otype = otype,
                                          work = min(R.T_OBJ_MAX, max(30, left * R.T_PER_OBJECTIVE))
                                                 * (R.GreenFactor and R.GreenFactor(quest.level or quest.questLevel) or 1)
                                                 + escortExtra(questId) }
                end
            end
        end
    end
    local avail = Q.AvailableQuests.__availableQuests or {}
    for questId in pairs(avail) do
        if not inLog[questId] and not R.skipped[questId] then
            local quest = Q.QuestieDB.GetQuest(questId)
            if quest and not quest.IsRepeatable and R.MeetsSkill(quest) and not R.notOffered[questId] and R.CanTake(quest)
               and not R.IsPvPQuest(quest, questId) then
                local p1, n1 = npcOrObjectPoints("n", quest.Starts and quest.Starts.NPC, true)
                local p2, n2 = npcOrObjectPoints("o", quest.Starts and quest.Starts.GameObject, false)
                for _, p in ipairs(p2) do p1[#p1 + 1] = p end
                if #p1 > 0 then
                    steps[#steps + 1] = { kind = "pickup", questId = questId, name = quest.name, who = n1 or n2,
                                          points = p1, xp = questXP(questId), work = R.T_TALK + escortExtra(questId) }
                end
            end
        end
    end
    -- quests started by an item you're carrying: right-click it (right where you are)
    if R.ItemQuests and HBD then
        local ix, iy, iinst = HBD:GetPlayerWorldPosition()
        local zone = R.PlayerZone and R.PlayerZone()
        if ix then
            for _, e in ipairs(R.ItemQuests()) do
                if e.id and not inLog[e.id] and not R.skipped[e.id] and not R.notOffered[e.id] then
                    steps[#steps + 1] = { kind = "pickup", questId = e.id, name = e.quest, who = e.item, itemStart = true,
                                          points = { { ix, iy, iinst, zone } }, xp = questXP(e.id), work = 5 }
                end
            end
        end
    end
    -- elite and group quests: keep the ones you can solo, scale risky ones down, leave the rest out
    local kept = {}
    local leftOut = {}                                       -- quests too tough alone (shown in the Dungeons tab)
    for _, s in ipairs(steps) do
        local w, verdict, why = 1, nil, nil
        if R.SoloWeight then w, verdict, why = R.SoloWeight(s.questId) end
        if s.kind == "turnin" then w = 1 end                       -- already done: always hand it in
        if verdict == "dungeon" and s.kind == "pickup" then w = 0.7 end   -- grab dungeon quests for one run later
        if (verdict == "group" or verdict == "risky") and s.kind ~= "turnin" and s.questId and s.questId > 0 and not leftOut[s.questId] then
            leftOut[s.questId] = { id = s.questId, name = s.name, verdict = verdict, why = why, have = inLog[s.questId] and true or false,
                                   zone = s.points and s.points[1] and s.points[1][4] and R.ZoneOf and R.ZoneName(R.ZoneOf(s.points[1][4])) or nil,
                                   points = s.points }
        end
        if w > 0 then
            s.solo, s.soloWhy, s.soloW = verdict, why, w
            s.chainXP, s.chainN, s.chainRaw = R.Chain(s.questId)
            kept[#kept + 1] = s
        end
    end
    R.leftOut = leftOut
    -- a full quest log (40) can't take another quest: pickups wait, except ones right at a hand-in (it frees a slot)
    local used = 0
    for _ in pairs(inLog) do used = used + 1 end
    -- a full log with something you can spare (a gray quest, one that needs a group): pickups stay, with a note to drop it
    local spare = (used >= (R.LOG_MAX or 40) and R.DropList) and R.DropList() or {}
    if used >= (R.LOG_MAX or 40) then
        -- still worth going to: the pickup says the log is full (and names something to drop, if there is a spare one)
        local held = 0
        for _, s in ipairs(kept) do if s.kind == "pickup" then s.needsRoom = spare[1] and spare[1][2] or true held = held + 1 end end
        if held > 0 and not R.logFullSaid then
            R.logFullSaid = true
            R.Journal("log full", { tostring(used) .. "/" .. tostring(R.LOG_MAX or 40), held .. " pickups kept, drop a quest to take them" })
        end
    elseif used >= (R.LOG_MAX or 40) then
        local r2 = (R.HANDIN_RADIUS or 150) ^ 2
        local out, held = {}, 0
        for _, s in ipairs(kept) do
            local keep = s.kind ~= "pickup"
            if not keep then
                for _, t in ipairs(kept) do
                    if t.kind == "turnin" then
                        for _, a in ipairs(s.points) do
                            for _, b in ipairs(t.points) do
                                if a[3] == b[3] and (a[1] - b[1]) ^ 2 + (a[2] - b[2]) ^ 2 <= r2 then keep = true break end
                            end
                            if keep then break end
                        end
                    end
                    if keep then break end
                end
            end
            if keep then out[#out + 1] = s else held = held + 1 end
        end
        if held > 0 and not R.logFullSaid then
            R.logFullSaid = true
            R.Journal("log full", { tostring(used) .. "/" .. tostring(R.LOG_MAX or 40), held .. " pickups held back" })
        end
        kept = out
    else
        R.logFullSaid = nil
    end
    return kept
end

-- ---------------------------------------------------------------- plan ---
local function speed()
    if IsMounted and IsMounted() then return R.MOUNT_SPEED end
    return R.SPEED
end

-- XP per second if you commit to this step's quest now: its XP (and part of the chain it opens) over the walk
-- there and the work still ahead for it. A quest to pick up within a few steps of you is grabbed on the way.
R.NEARBY, R.NEARBY_BONUS = 40, 3
R.HERE_WORK, R.BACK_MIN, R.BACK_SHARE = 150, 300, 0.8   -- yd: work counts as here; a step farther than this adds the walk back, at this share
-- a quest above your level means tougher mobs: slower kills, more deaths. Each level above you makes its work
-- R.ABOVE_WORK slower and its value R.ABOVE_VALUE lower (a red one, 4+ above, counts half again). At or below
-- your level: no change. Hand-ins are already done, so they're never marked down.
R.ABOVE_WORK, R.ABOVE_VALUE, R.RED_LEVELS = 0.25, 0.92, 4
local function questLevel(step)
    if step.qlevel == nil then
        local okq, q = pcall(Q.QuestieDB.GetQuest, step.questId)
        step.qlevel = okq and q and tonumber(q.level or q.questLevel) or false
    end
    return step.qlevel or nil
end
local function levelFactor(step, ahead)
    if step.kind == "turnin" then return 1, 1 end
    local ql = questLevel(step)
    local over = ql and (ql - UnitLevel("player") - (ahead or 0)) or 0
    if over <= 0 then return 1, 1 end
    local v = R.ABOVE_VALUE ^ over
    if over >= R.RED_LEVELS then v = v * 0.5 end
    return v, 1 + R.ABOVE_WORK * over
end
R.LevelFactor = levelFactor

-- When a quest is worth doing, beyond its XP right now (looking down the whole road, not only this hour):
--  * the RestedXP guide does it at some level; if that is 2+ levels above yours, it is better kept for then (you get
--    more from it later, and the quests of your own level are the ones that are about to run out), else it counts
--    extra (R.GUIDE_BONUS)
--  * a quest about to start paying less because you outlevel it (within 2 levels of that) is worth a bit more now
R.EARLY_STEP, R.EARLY_FLOOR, R.FADE_BONUS = 0.1, 0.65, 0.08
local function greenRange()
    if R.greenRangeAt ~= UnitLevel("player") then
        local ok, g = pcall(GetQuestGreenRange, "player")
        R.greenRange = (ok and type(g) == "number" and g > 0) and g or 5
        R.greenRangeAt = UnitLevel("player")
    end
    return R.greenRange
end
-- returns the factor, then "now" / "later" (the guide's timing) and fadeIn (levels left before it fades) when it applies
-- Quests RestedXP's guides leave out: a quest of the level the guides cover here that isn't in them (and isn't a custom
-- Forever quest, a class or race quest, or one you hand in) is probably not worth the time. It still counts, at this share
R.GUIDE_SKIP_W = 0.65
-- WoW Forever's new leveling zones (Mount Hyjal 55-60, The Riverglades 35-45, Shen'dralas 34-53). RestedXP's guides
-- don't lead there at the right time, so their quests are treated like guide quests: "now" from the level people go in at
-- (Hyjal 57), "later" before that
local fzCache = {}
local function foreverZone(step)
    local zp = step.zonePoint
    if not (zp and zp[4] and R.ZoneOf and R.ZoneName) then return false end
    local z = R.ZoneOf(zp[4])
    local c = fzCache[z]
    if c == nil then
        local n = tostring(R.ZoneName(z) or ""):lower()
        c = (n:find("hyjal", 1, true) and 57) or (n:find("riverglades", 1, true) and 36) or (n:find("shen", 1, true) and 40) or false
        fzCache[z] = c
    end
    return c
end

local function timing(step)
    local pl = UnitLevel("player")
    local f, when, fade = 1, nil, nil
    local k = R.kb and R.kb[step.questId]
    local src
    local entry = not k and foreverZone(step)
    if entry then
        -- "now" from the level people go in at (Hyjal 57: its quests can be taken from 54, but 57-58 is where they fit)
        local ql = questLevel(step)
        if ql and ql > 0 then k, src = { max(ql - 1, entry + 1) }, "forever" end
    end
    if k then
        local early = (k[1] or 0) - pl
        if early <= 1 then f, when = R.GUIDE_BONUS, "now"
        else f, when = max(R.EARLY_FLOOR, 1 - R.EARLY_STEP * (early - 2)), "later" end
    end
    local ql = questLevel(step)
    if ql and ql > 0 then
        local left = ql + greenRange() - pl
        if left >= 0 and left <= 2 then fade = left; f = f * (1 + R.FADE_BONUS * (3 - left)) end
    end
    return f, when, fade, src
end
R.Timing = timing

-- a short note on a zone's timing in the RestedXP guide: most of its quests are done by the guide about now (your
-- level or one up), or at 2+ levels above yours (better kept for later)
function R.ZoneTag(Z)
    if not Z or (Z.n or 0) < 3 then return "" end
    if (Z.foreverN or 0) * 2 >= Z.n then
        if (Z.guideNow or 0) * 2 >= Z.n then return " (new WoW Forever zone: now)" end
        if (Z.guideLater or 0) * 2 >= Z.n then return " (new WoW Forever zone: later)" end
    end
    if (Z.guideNow or 0) * 2 >= Z.n then return " (RestedXP: now)" end
    if (Z.guideLater or 0) * 2 >= Z.n then return " (RestedXP: later)" end
    return ""
end

-- what a step is worth (XP, weighted) and the seconds of work still ahead for it once you're there
local function parts(step)
    local chain = (step.kind ~= "objective") and (step.chainXP or 0) * R.CHAIN_SHARE or 0
    local lv, lw = levelFactor(step)
    local value = (step.xp + chain) * (timing(step)) * (step.soloW or 1) * lv * (step.guideSkip and R.GUIDE_SKIP_W or 1)
    local ahead = step.work * lw
    if step.kind == "pickup" then ahead = ahead + R.QUEST_COST.pickup * lw
    elseif step.kind == "objective" then ahead = ahead + R.QUEST_COST.turnin end
    return value, ahead
end

local function score(step, travel)
    local value, ahead = parts(step)
    local rate = value / (travel + ahead)
    if step.lowGap and not (travel * speed() <= R.NEARBY) then rate = rate * R.LOW_QUEST_W end
    if step.kind == "pickup" and travel * speed() <= R.NEARBY then rate = rate * R.NEARBY_BONUS end
    return rate
end

-- sticking with a step: once the route sends you somewhere, it keeps that step first while you head there, unless
-- another becomes clearly better (R.SWITCH_MARGIN times the XP per second) or the step is done or gone
R.SWITCH_MARGIN = 1.5
R.FIT_BELOW = 5                  -- a quest more than this many levels below you (reduced XP) doesn't count as one that suits you
R.LOW_QUEST_W = 0.7              -- a pick-up that pays reduced XP counts at this share, unless it's right by you or starts a chain
R.LEAVE_MARGIN = 1.4              -- while the zone holds you, a step in another zone must beat the best step here by this much
R.SWITCH_DELAY = 10               -- seconds a new pick must keep leading before it replaces a step that is still valid
-- flip-flop damper: every change of the route's pick (step, zone) is noted; when it changes several times in a
-- short while, new picks have to stay ahead longer (and by more) before they take over. The first minute after a
-- login or /reload counts as unsettled too (what the game knows is still filling in)
R.loadedAt = GetTime()
local flips = {}
function R.NoteFlip() flips[#flips + 1] = GetTime() end
function R.Unsettled()
    local now = GetTime()
    local n = 0
    for i = #flips, 1, -1 do
        if now - flips[i] < 90 then n = n + 1 else table.remove(flips, i) end
    end
    return n >= 3 or now - R.loadedAt < 60, n
end
R.COMMIT_MAX = 20 * 60            -- after 20 minutes on one step, plan freely again
R.LOCAL_WORK, R.DEFER_MAX = 1200, 1200
R.HEARTH_WORTH = 240               -- seconds a hearth must save beyond the walk/ride: the cooldown is worth something, and you walk back after          -- yards: work this close comes before a far hand-in; seconds a hand-in may wait
R.PROGRESS_STICK, R.PROGRESS_MARGIN = 150, 3.0   -- seconds after the last kill/collect, and how much better a switch must be then
R.POINT_SWITCH = 1.6              -- another spot of the same step must be this much closer to take over
R.POINT_REACHED = 40              -- yards: you're at the spot, so any spot nearby is fine from here
R.POINT_FREE = 150                -- yards: a spot this close means you're in the area: just use the nearest
local commit = nil                -- { key, since }
-- a step at a place with a flight master you don't have yet (in an area no known one covers) is worth more
local function fpBonus(p) return (R.NewFlightFor and R.NewFlightFor(p)) and (R.NEW_FP_BONUS or 1.3) or 1 end
local function stepKey(s) return s and (tostring(s.kind) .. ":" .. tostring(s.questId) .. ":" .. tostring(s.name)) end
function R.ClearCommit()
    commit = nil
    if QuestRouteCharDB then QuestRouteCharDB.commit = nil end
end
-- The step you're committed to survives a /reload (up to 15 minutes), so reloading doesn't re-plan from scratch and
-- swap the order. Saved at the end of every plan; picked up by the first plan after the reload.
local commitRestored = false
local function saveCommit()
    if not (commit and time) then return end
    QuestRouteCharDB = QuestRouteCharDB or {}
    QuestRouteCharDB.commit = { key = commit.key, age = GetTime() - commit.since, at = time(), point = commit.point }
end
local function restoreCommit()
    commitRestored = true
    local c = QuestRouteCharDB and QuestRouteCharDB.commit
    if commit or not (c and c.key and c.at and time) then return end
    local gone = time() - c.at
    if gone < 0 or gone > 900 then return end
    commit = { key = c.key, since = GetTime() - (c.age or 0) - gone, point = c.point }
end

-- the route journal: a short record of what the route chose and why, kept in this character's saved data
-- (QuestRouteCharDB.journal, the last 500 entries) so the choices can be looked over later. Route data only: your
-- level, zone, map position, the step and the numbers behind it. Off with /qroute journal off.
R.JOURNAL_MAX = 500
R.session = { turnins = 0, questXP = 0, levels = 0 }       -- this login only (the journal may be switched off)
function R.Journal(kind, fields)
    if kind == "turnin" then
        R.session.turnins = R.session.turnins + 1
        R.session.questXP = R.session.questXP + (tonumber(tostring(fields and fields[2] or ""):match("%d+")) or 0)
    elseif kind == "level" then R.session.levels = R.session.levels + 1 end
    if QuestRouteDB and QuestRouteDB.journal == false then return end
    QuestRouteCharDB = QuestRouteCharDB or {}
    local j = QuestRouteCharDB.journal
    if type(j) ~= "table" then j = {} QuestRouteCharDB.journal = j end
    local m = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
    local pos = m and C_Map.GetPlayerMapPosition and C_Map.GetPlayerMapPosition(m, "player")
    local px, py
    if pos and pos.GetXY then px, py = pos:GetXY() end
    if px and issecretvalue and (issecretvalue(px) or issecretvalue(py)) then px, py = nil, nil end
    local parts = { date and date("%m-%d %H:%M:%S") or "", kind, "L" .. UnitLevel("player"),
                    (GetZoneText and GetZoneText() or "?") .. (px and format(" %.1f,%.1f", px * 100, py * 100) or "") }
    for _, f in ipairs(fields or {}) do parts[#parts + 1] = tostring(f) end
    j[#j + 1] = table.concat(parts, " | ")
    while #j > R.JOURNAL_MAX do table.remove(j, 1) end
end

-- the route: greedy, from where you stand
function R.Plan()
    if not R.Init() then return nil, "Waiting for Questie..." end
    local x, y, inst = HBD:GetPlayerWorldPosition()
    if not x then return nil, "No position here (instance?)" end
    if not commitRestored then restoreCommit() end
    local steps = R.Candidates()
    R.BuildSpotGrid(steps)
    R.Zones(steps, x, y, inst)
    -- does the zone you're in still have quests that suit you? then other zones cost extra
    local L = UnitLevel("player")
    local gray = (L <= 39) and (L - floor(L / 10) - 5) or (L - floor(L / 5) - 1)
    local hereZone = R.PlayerZone and R.PlayerZone()
    local suitable, seenQ = 0, {}
    -- what the guide covers in each zone (quests of the steps that are in it), then which of the others it skips
    local kb, covered = R.kb, {}
    if kb and next(kb) then
        for _, st in ipairs(steps) do
            local zp = st.zonePoint
            local zid = zp and zp[4] and R.ZoneOf and R.ZoneOf(zp[4])
            if zid and kb[st.questId] then covered[zid] = (covered[zid] or 0) + 1 end
        end
    end
    local DBq = Q.QuestieDB
    for _, st in ipairs(steps) do
        questLevel(st)
        st.guideSkip = nil
        local zp = st.zonePoint
        local zid = zp and zp[4] and R.ZoneOf and R.ZoneOf(zp[4])
        if kb and zid and (covered[zid] or 0) >= 3 and st.kind ~= "turnin" and st.questId and st.questId > 0 and st.questId < 80000
           and not kb[st.questId] and st.qlevel and st.qlevel >= L - 3 and st.qlevel <= L + 3 then
            local special = false
            if DBq.QueryQuestSingle then
                local okc, cl = pcall(DBq.QueryQuestSingle, st.questId, "requiredClasses")
                local okr, rc = pcall(DBq.QueryQuestSingle, st.questId, "requiredRaces")
                special = (okc and cl and cl ~= 0) or (okr and rc and rc ~= 0)
            end
            if not special and not st.itemStart then st.guideSkip = true end
        end
        local zp = st.zonePoint
        st.zone = zp and zp[4] and R.ZoneOf and R.ZoneOf(zp[4]) or nil
        local fits = (not st.qlevel or (st.qlevel > gray and st.qlevel >= L - R.FIT_BELOW and st.qlevel <= L + R.QUEST_ABOVE)) and st.solo ~= "risky"
        st.fitsHere = hereZone and st.zone == hereZone and fits or nil
        if st.fitsHere and not seenQ[st.questId] then
            seenQ[st.questId] = true
            suitable = suitable + 1
        end
    end
    -- a reduced-XP pick-up that doubles up with what you're doing anyway (its mobs are where another quest's are)
    -- isn't penalised: the kills count twice
    do
        local now = GetTime()
        R.alongCache = R.alongCache or {}
        for _, st in ipairs(steps) do
            if st.lowGap and st.kind == "pickup" then
                local c = R.alongCache[st.questId]
                if not c or now - c.t > 60 then
                    local hit = false
                    local okq, quest = pcall(DBq.GetQuest, st.questId)
                    local mine = {}
                    if okq and quest and quest.objectives then
                        for _, m in pairs(quest.objectives[1] or {}) do
                            for _, p in ipairs(npcOrObjectPoints("n", { m[1] }, false)) do mine[#mine + 1] = p end
                        end
                    end
                    for _, o in ipairs(steps) do
                        if hit then break end
                        if o ~= st and o.kind == "objective" and not o.planned and o.questId ~= st.questId and o.points then
                            for _, a in ipairs(mine) do
                                for _, b in ipairs(o.points) do
                                    if a[3] == b[3] and (a[1] - b[1]) ^ 2 + (a[2] - b[2]) ^ 2 <= 250 ^ 2 then hit = true break end
                                end
                                if hit then break end
                            end
                        end
                    end
                    c = { t = now, hit = hit }
                    R.alongCache[st.questId] = c
                end
                if c.hit then st.lowGap = nil st.alongside = true end
            end
        end
    end
    -- (a clearly better zone, here or across the sea, ends the hold)
    local stay = hereZone and suitable >= R.STAY_MIN and not R.zoneBetter and not R.zoneAway
    R.stayInfo = { zone = hereZone, n = suitable, stay = stay }
    -- doneHere: quests at your level here already done on the way (in a look-ahead); leaving is only charged
    -- while enough of them are still left
    local function leaveCost(p, doneHere)
        if not (stay and p and p[4] and R.ZoneOf) then return 0 end
        if suitable - (doneHere or 0) < R.STAY_MIN then return 0 end
        return (R.ZoneOf(p[4]) ~= hereZone) and R.LEAVE_ZONE or 0
    end
    local route, used = {}, {}
    local cx, cy = x, y
    local spd = speed()
    -- work waiting right here (objectives within R.HERE_WORK yd): a far step then costs the walk back too, so it has
    -- to be worth the round trip (lots of XP or mobs there), not just a little closer than the rest
    local hereWork = 0
    for _, s in ipairs(steps) do
        if s.kind == "objective" and s.points then
            local d0 = nearest(s.points, x, y, inst)
            if d0 < R.HERE_WORK then hereWork = hereWork + 1 end
        end
    end
    local function backCost(d)
        if hereWork < 1 or d < R.BACK_MIN then return 0 end
        return d / spd * R.BACK_SHARE
    end
    for _ = 1, R.CHAIN do
        local best, bestScore, bestDist, bestPoint, bestHow = nil, 0, nil, nil, nil
        local travelFrom = R.TravelFrom and R.TravelFrom(cx, cy, inst, spd)
        local far = {}                                   -- steps too far to walk: priced only if they could win
        local opts = {}                                  -- (first step) every option priced: { i, score, d, p, how }
        for i, s in ipairs(steps) do
            if not used[i] then
                local d, p = spotFor(s, cx, cy, inst)
                if d < huge then
                    local travel = d / spd
                    if travel > 90 and travelFrom then
                        far[#far + 1] = { i, s, d, p }
                    else
                        travel = travel + (_ == 1 and (leaveCost(p) + (s.kind == "objective" and backCost(d) or 0)) or 0)
                        local sc = score(s, travel) * fpBonus(p)
                        if _ == 1 then opts[#opts + 1] = { i, sc, d, p, nil, travel } end
                        if sc > bestScore then best, bestScore, bestDist, bestPoint, bestHow = i, sc, d, p, nil end
                    end
                end
            end
        end
        for _, f in ipairs(far) do
            local i, s, d, p = f[1], f[2], f[3], f[4]
            -- even an instant flight (just the time at the flight master) can't beat the best: skip the maths
            local extra = (_ == 1) and (leaveCost(p) + (s.kind == "objective" and backCost(d) or 0)) or 0
            if score(s, (R.FLIGHT_OVERHEAD or 25) + extra) * fpBonus(p) > bestScore then
                local travel, how, from, to = travelFrom(p)
                local raw = travel
                travel = travel + extra
                local sc = score(s, travel) * fpBonus(p)
                if _ == 1 then
                    opts[#opts + 1] = { i, sc, d, p, (how ~= "walk") and { how = how, from = from, to = to, time = raw } or nil, travel }
                end
                if sc > bestScore then
                    best, bestScore, bestDist, bestPoint = i, sc, d, p
                    bestHow = (how ~= "walk") and { how = how, from = from, to = to, time = raw } or nil
                end
            end
        end
        -- the first step, looking ahead: of the best few, the one whose next few steps add up to the most XP per second
        local function quickTravel(d)
            local t = d / spd * (R.WALK_DETOUR or 1.15)
            -- a long leg might be flown, but getting to and from flight masters isn't free
            if t > 300 then t = min(t, d / (R.TAXI_SPEED or 20) + R.LOOK_FLIGHT_OVERHEAD) end
            return t
        end
        local function look(i, p, travel)
            local s0 = steps[i]
            local v, a = parts(s0)
            v = v * fpBonus(p)
            if s0.kind == "pickup" and travel * spd <= R.NEARBY then v = v * R.NEARBY_BONUS end
            local V, T = v, travel + a
            local seen = { [i] = true }
            local doneHere = s0.fitsHere and 1 or 0
            -- objectives right here are done alongside this one
            if s0.kind == "objective" then
                for _, j in ipairs(R.OverlapsAt(steps, used, i, p, inst)) do
                    local vj, aj = parts(steps[j])
                    V, T = V + vj, T + aj * R.OVERLAP_WORK
                    seen[j] = true
                    if steps[j].fitsHere then doneHere = doneHere + 1 end
                end
            end
            local px, py = p[1], p[2]
            for _ = 1, R.LOOK_STEPS do
                if T >= R.LOOK_HORIZON then break end
                local bj, br, bp, bt, bv, ba = nil, 0, nil, 0, 0, 0
                for j, q in ipairs(steps) do
                    if not used[j] and not seen[j] then
                        local dq, pq = nearest(q.points, px, py, inst)
                        if dq < huge then
                            local tq = quickTravel(dq) + leaveCost(pq, doneHere)
                            local vq, aq = parts(q)
                            local r = vq / (tq + aq)
                            if r > br then bj, br, bp, bt, bv, ba = j, r, pq, tq, vq, aq end
                        end
                    end
                end
                if not bj then break end
                seen[bj] = true
                if steps[bj].fitsHere then doneHere = doneHere + 1 end
                V, T = V + bv, T + bt + ba
                px, py = bp[1], bp[2]
            end
            return V / max(T, 1)
        end
        if _ == 1 and #opts > 1 then
            table.sort(opts, function(a, b) return a[2] > b[2] end)
            local bestLook
            for k = 1, min(R.LOOKAHEAD, #opts) do
                local o = opts[k]
                local r = look(o[1], o[4], o[6])
                if not bestLook or r > bestLook then
                    bestLook = r
                    best, bestDist, bestPoint, bestHow = o[1], o[3], o[4], o[5]
                end
            end
            bestScore = bestLook
        end
        -- while this zone still holds you, a pick-up or kill step in another zone has to be clearly better than the
        -- best thing here (hand-ins have their own rule below)
        if _ == 1 and best and stay and R.ZoneOf and steps[best].kind ~= "turnin" and bestPoint and bestPoint[4] then
            local bz = R.ZoneOf(bestPoint[4])
            if bz and bz ~= hereZone then
                local lo
                for _, o in ipairs(opts) do
                    local pz = o[4] and o[4][4] and R.ZoneOf(o[4][4])
                    if pz == hereZone and o[2] > 0 and steps[o[1]].kind ~= "turnin" and (not lo or o[2] > lo[2]) then lo = o end
                end
                if lo then
                    local ls = look(lo[1], lo[4], lo[6])
                    if bestScore < ls * R.LEAVE_MARGIN then
                        best, bestDist, bestPoint, bestHow, bestScore = lo[1], lo[3], lo[4], lo[5], ls
                    end
                end
            end
        end
        -- A hand-in reached by hearthstone or flight can wait: the trip costs the same after the work around you, but
        -- going first means coming back for it. So finish what's within a minute's walk first, unless the hand-ins
        -- would level you, the log is full, or it has been put off for 20 minutes already.
        if _ == 1 and best and steps[best].kind == "turnin"
           and (bestHow and (bestHow.how == "hearth" or bestHow.how == "hearth+fly" or bestHow.how == "fly")
                or (not bestHow and (bestDist or 0) > 300)) then
            local nReady, xpReady, needXP = R.ReadyTurnins()
            local levels = nReady > 0 and needXP > 0 and xpReady >= needXP
            local used = 0
            for _ in pairs(Q.QuestLogCache.questLog_DO_NOT_MODIFY or {}) do used = used + 1 end
            R.deferSince = R.deferSince or GetTime()
            if not levels and used < (R.LOG_MAX or 40) - 1 and GetTime() - R.deferSince < R.DEFER_MAX then
                local lo
                for _, o in ipairs(opts) do
                    local st = steps[o[1]]
                    if not o[5] and o[3] <= R.LOCAL_WORK and (bestHow or o[3] <= bestDist) and o[2] > 0 and st.kind ~= "turnin" and (not lo or o[2] > lo[2]) then lo = o end
                end
                if lo then
                    if not R.deferLogged and GetTime() - (R.deferLogAt or -1e9) > 120 then
                        R.deferLogged, R.deferLogAt = true, GetTime()
                        R.Journal("defer", { stepKey(steps[best]), "hand-in by " .. (bestHow and bestHow.how or "walking") .. " waits; local work first: " .. stepKey(steps[lo[1]]) })
                    end
                    best, bestDist, bestPoint, bestHow = lo[1], lo[3], lo[4], nil
                    bestScore = look(lo[1], lo[4], lo[6])
                end
            end
        else
            R.deferSince, R.deferLogged = nil, nil
        end
        -- the first step: stay with the one you're already heading to unless the new pick is clearly better
        local commitScore, commitFound = nil, false
        local cI, cD, cP, cHow
        local margin = R.SWITCH_MARGIN
        if _ == 1 and commit and GetTime() - commit.since < R.COMMIT_MAX then
            -- killing or collecting for it right now (the count went down lately): it takes a lot more to pull you off
            for _, s in ipairs(steps) do
                if stepKey(s) == commit.key then
                    if s.left and commit.left and s.left < commit.left then commit.progressAt = GetTime() end
                    commit.left = s.left
                    break
                end
            end
            if commit.progressAt and GetTime() - commit.progressAt < R.PROGRESS_STICK then margin = R.PROGRESS_MARGIN end
            -- ...but a quest giver or hand-in right next to you isn't "pulling you off" anything: it only has to be better
            local cand = best and steps[best]
            if cand and cand.kind ~= "objective" and not bestHow and (bestDist or huge) <= 250 then margin = R.SWITCH_MARGIN end
            for i, s in ipairs(steps) do
                if not used[i] and stepKey(s) == commit.key and i == best then commitFound = true break end
                if not used[i] and stepKey(s) == commit.key and i ~= best then
                    local d, p = spotFor(s, cx, cy, inst)
                    -- a pick-up you've walked well away from (no longer on your way) doesn't hold you any more
                    if d < huge and commit.key:find("^pickup") and d > 350 and d > (commit.d0 or 0) + 250 then d = huge end
                    if d < huge then
                        local travel, how, from, to = d / spd, "walk", nil, nil
                        if travel > 90 and travelFrom then travel, how, from, to = travelFrom(p) end
                        local sc = (travel < huge) and look(i, p, travel + leaveCost(p)) or 0
                        commitScore, commitFound = sc, true
                        cI, cD, cP = i, d, p
                        cHow = (how ~= "walk") and { how = how, from = from, to = to, time = travel } or nil
                        if sc > 0 and bestScore < sc * margin then
                            best, bestScore, bestDist, bestPoint = i, sc, d, p
                            bestHow = (how ~= "walk") and { how = how, from = from, to = to, time = travel } or nil
                        end
                    end
                    break
                end
            end
        end
        -- a flip: the step you're on is still fine, so the new pick has to keep leading for a few seconds first
        -- (a one-moment change, say right after a reload or while a scan settles, shouldn't move your arrow)
        if _ == 1 and commit and cI and best and best ~= cI then
            local nk, now = stepKey(steps[best]), GetTime()
            if not R.pend or R.pend.key ~= nk then R.pend = { key = nk, since = now } end
            if now - R.pend.since < R.SWITCH_DELAY * (R.Unsettled() and 3 or 1) then
                best, bestScore, bestDist, bestPoint, bestHow = cI, commitScore, cD, cP, cHow
            end
        elseif _ == 1 then
            R.pend = nil
        end
        if not best then break end
        if _ == 1 then
            local k = stepKey(steps[best])
            if not commit or commit.key ~= k then
                local why
                if not commit then why = "start"
                elseif GetTime() - commit.since >= R.COMMIT_MAX then why = "20 min on the last step"
                elseif commitFound then
                    why = format("switched: %.1fx better than %s", bestScore / max(commitScore or bestScore, 1e-9), commit.key)
                    R.NoteFlip()
                else why = "last step done or gone: " .. commit.key end
                local s0 = steps[best]
                R.Journal("pick", { k, format("%d yd", floor(bestDist or 0)), bestHow and bestHow.how or "walk",
                    format("score %.2f", bestScore), format("%d XP", floor(s0.xp or 0)), why,
                    stay and format("staying: %d quests here suit you", suitable) or format("zone free (%d suit you here)", suitable),
                    R.NewFlightFor and R.NewFlightFor(bestPoint) and "new flight path near" or nil })
                if commit and R.RecordStepTime then R.RecordStepTime(commit.key, commit.since) end
                commit = { key = k, since = GetTime(), d0 = bestDist }
            end
            -- and stay with the spot you're heading to: a step with many spots (mobs, objects) only switches to
            -- another one when it is a lot closer, or once you've reached the first (its mobs may be gone)
            local cp = commit.point
            if cp and cp[3] == inst and not bestHow and (bestDist or 0) > R.POINT_FREE then
                local dx, dy = cp[1] - cx, cp[2] - cy
                local dOld = sqrt(dx * dx + dy * dy)
                if dOld > R.POINT_REACHED and dOld <= bestDist * R.POINT_SWITCH + 60 then
                    bestPoint, bestDist = cp, dOld
                elseif dOld > R.POINT_REACHED and cp ~= bestPoint then
                    R.Journal("spot", { commit.key, format("new spot %d yd, old %d yd", floor(bestDist or 0), floor(dOld)) })
                end
            end
            commit.point = bestPoint
        end
        used[best] = true
        local s = steps[best]
        local also
        if s.kind == "objective" then
            also = {}
            for _, j in ipairs(R.OverlapsAt(steps, used, best, bestPoint, inst)) do also[#also + 1] = steps[j] end
        end
        route[#route + 1] = { step = s, dist = bestDist, point = bestPoint, score = bestScore, travel = bestHow,
                              newFP = R.NewFlightFor and R.NewFlightFor(bestPoint) or nil, alsoHere = also }
        cx, cy = bestPoint[1], bestPoint[2]
        -- once picked up, the quest's objectives become a step too (a rough guess at where)
        if s.kind == "pickup" then
            local quest = Q.QuestieDB.GetQuest(s.questId)
            local objPts = {}
            if quest and quest.objectives then
                for _, m in pairs(quest.objectives[1] or {}) do          -- creatures to kill
                    local pts = npcOrObjectPoints("n", { m[1] }, false)
                    for _, p in ipairs(pts) do objPts[#objPts + 1] = p end
                end
            end
            if #objPts > 0 then
                steps[#steps + 1] = { kind = "objective", questId = s.questId, name = s.name, points = objPts, otype = "monster",
                                      xp = s.xp, work = 120, planned = true }
            end
        end
    end
    -- a timed quest (one with a countdown) goes first: it runs out
    do
        local pick, pickLeft
        for i, r in ipairs(route) do
            local qid = r.step.questId
            if qid and qid > 0 and r.step.kind ~= "pickup" then
                local left = R.TimedLeft(qid)
                if left and left > 20 and (not pickLeft or left < pickLeft) then pick, pickLeft = i, left end
            end
        end
        if pick and pick ~= 1 then
            local item = table.remove(route, pick)
            table.insert(route, 1, item)
            local k = stepKey(item.step)
            if not commit or commit.key ~= k then
                R.Journal("pick", { k, format("%d s left on its timer", floor(pickLeft)), "timed quest" })
                if commit and R.RecordStepTime then R.RecordStepTime(commit.key, commit.since) end
                commit = { key = k, since = GetTime() }
            end
        end
    end
    -- moving to another zone waits for what you're in the middle of: a timed quest, or an objective you're standing at
    local function busyHere()
        local r1 = route[1]
        if not r1 then return false end
        if r1.step.questId and r1.step.questId > 0 and R.TimedLeft(r1.step.questId) then return true end
        return r1.step.kind == "objective" and (r1.dist or huge) < 250
    end
    -- a much better zone on another continent: travel there, after any hand-ins right at the start of the route
    -- (they're quick and already earned)
    local away = R.zoneAway
    if away and away.point and not R.skipped[-away.id] then
        local pos = 1
        while route[pos] and route[pos].step.kind == "turnin" and pos <= 3 and (route[pos].dist or huge) < 1500 do pos = pos + 1 end
        if pos == 1 and busyHere() then pos = 2 end
        local name = R.ZoneName(away.id)
        local tstep = { kind = "travel", questId = -away.id, name = "Go to " .. name, zoneName = name, zone = away,
                        xp = away.xp, n = away.n, points = { away.point } }
        table.insert(route, pos, { step = tstep, dist = huge, point = away.point, score = away.rate, travel = nil })
        if pos == 1 and (not commit or commit.key ~= stepKey(tstep)) then
            R.Journal("pick", { stepKey(tstep), format("%d quests, %d XP there", away.n, floor(away.xp)), "other continent", "better zone" })
            if commit and R.RecordStepTime then R.RecordStepTime(commit.key, commit.since) end
            commit = { key = stepKey(tstep), since = GetTime() }
        end
    end
    -- a better zone on this continent (or across the sea but not enough for the away rule): listed after the step you're on
    local mv = R.zoneMove
    if mv and mv ~= away and mv.point and not R.skipped[-mv.id] then
        local pos = 1
        while route[pos] and route[pos].step.kind == "turnin" and pos <= 3 and (route[pos].dist or huge) < 1500 do pos = pos + 1 end
        if route[pos] and route[pos].step.kind ~= "travel" and pos == 1 then pos = 2 end
        local name = R.ZoneName(mv.id)
        local tstep = { kind = "travel", questId = -mv.id, name = "Go to " .. name, zoneName = name, zone = mv,
                        xp = mv.xp, n = mv.n, points = { mv.point }, sea = (mv.point[3] ~= inst) }
        table.insert(route, min(pos, #route + 1), { step = tstep, dist = huge, point = mv.point, score = mv.rate, travel = nil })
        local now = GetTime()
        if R.moveNoticed ~= mv.id or now - (R.moveNoticeAt or 0) > 1800 then
            R.moveNoticed, R.moveNoticeAt = mv.id, now
            R.Journal("move", { name, format("%d quests, %d XP", mv.n, floor(mv.xp)), R.ZoneTag(mv) })
            if R.Notice then R.Notice(format("Time to move: %s has %d quests for you%s. Finish what you're on, then go there.", name, mv.n, (R.ZoneTag(mv) ~= "") and (", " .. R.ZoneTag(mv):gsub("[()]", ""):gsub("^ ", "")) or "")) end
        end
    end
    R.route, R.considered, R.lastSteps = route, #steps, steps
    saveCommit()
    return route
end

--- how to get to a zone on another continent: short directions, from what you know
function R.TravelDirections(Z)
    local horde = UnitFactionGroup("player") == "Horde"
    local _, _, inst = HBD:GetPlayerWorldPosition()
    local toEK = Z.point and Z.point[3] == 0
    local lines = {}
    if Z.point and Z.point[3] == inst then            -- same continent: a flight, or just ride
        if Z.how == "fly" and Z.from and Z.to and R.FlightName then
            lines[1] = format("Fly: %s > %s", R.FlightName(Z.from) or "nearest flight master", R.FlightName(Z.to) or "the one near it")
        else
            lines[1] = "Ride to " .. R.ZoneName(Z.id)
        end
        if tostring(R.ZoneName(Z.id) or ""):lower():find("hyjal", 1, true) then
            lines[#lines + 1] = "Way in: Everlook in Winterspring, then south through Darkwhisper Gorge (elite demons: stay wide). Quests start at 56-57"
        end
        return lines
    end
    if horde then
        if toEK then
            lines[#lines + 1] = "Fly to Orgrimmar, take the zeppelin to Undercity (or Grom'gol)"
        else
            lines[#lines + 1] = "Take the zeppelin from Undercity or Grom'gol to Orgrimmar"
        end
    else
        if toEK then
            lines[#lines + 1] = "Take the boat from Theramore or Auberdine to Menethil Harbor"
        else
            lines[#lines + 1] = "Take the boat from Menethil Harbor to Theramore or Auberdine"
        end
    end
    -- the flight master you know nearest that zone's quests
    if R.KnownFlights and R.FlightName then
        local known = R.KnownFlights()
        local bestN, bestD = nil, huge
        for _, n in ipairs(R.FlightNodes and R.FlightNodes() or {}) do
            if known[n.id] and n.inst == Z.point[3] then
                local d = sqrt((n.x - Z.point[1]) ^ 2 + (n.y - Z.point[2]) ^ 2)
                if d < bestD then bestN, bestD = n, d end
            end
        end
        if bestN then lines[#lines + 1] = "Then fly to " .. (R.FlightName(bestN) or "the nearest flight path") end
    end
    return lines
end

-- direction and distance from you to a point: radians to turn (counter-clockwise), yards
function R.Bearing(point)
    if not (point and HBD) then return nil end
    local x, y, inst = HBD:GetPlayerWorldPosition()
    local secret = issecretvalue and (issecretvalue(x) or issecretvalue(y))
    if secret or not x or inst ~= point[3] then return nil end   -- hidden (some instances) or another map
    local dx, dy = point[1] - x, point[2] - y           -- (west, north)
    local bearing = atan2(dx, dy)                        -- counter-clockwise from north, like GetPlayerFacing
    local facing = GetPlayerFacing and GetPlayerFacing()
    if facing and issecretvalue and issecretvalue(facing) then facing = nil end
    return facing and (bearing - facing) or nil, sqrt(dx * dx + dy * dy)
end

-- ---------------------------------------------------------------- zones ---
-- Is another zone better than this one? Each zone's quests (to pick up, do or hand in there) are added up: their
-- XP over the time to get there and do them all. Getting there: walking when it's close, a flight (about 3x
-- faster, plus time at the flight master) when it's far, a fixed 15 minutes when it's on another continent.
R.TAXI_SPEED, R.TAXI_OVERHEAD, R.OTHER_CONTINENT = 20, 90, 900
-- how far into your level you are (0 to 1): other zones' quests are judged at that much above your level, so when
-- you're about to level they're judged as if you already had; just after a level-up, at your real level
function R.ZoneLevelAhead()
    local cur, mx = UnitXP("player") or 0, UnitXPMax("player") or 0
    if mx <= 0 then return 0 end
    return min(1, max(0, cur / mx))
end
R.ZONE_STAY_MIN = 8                                            -- quests (with chains) a zone needs to be worth moving to
R.WALK_IN_ZONE = 45                                             -- seconds between steps inside a zone
R.BETTER_BY = 1.3                                               -- another zone must be this much better
R.MOVE_BY = 1.5                                                 -- ...and this much, for the route to ask you to move (when the guide agrees, 1.3 is enough)
R.NEARLY_DONE = 900                                             -- seconds of quests left here: time to plan the next zone
R.AWAY_MIN = 8                                                  -- quests a zone on another continent needs to be worth the trip

local function zoneOf(areaId)
    local Z = Q.ZoneDB
    local parent = Z.GetParentZoneId and Z:GetParentZoneId(areaId)
    return (parent and parent ~= 0) and parent or areaId
end

-- the rest of a chain that stays in the zone: follow-ups (and theirs) whose quest belongs to the same zone, that you
-- can do alone, aren't grey and aren't done. They're real quests there, so the zone counts them in full.
-- Returns a list of { id, xp }. Cached for a minute (a hand-in changes what's done).
local zoneChainCache, zoneChainAt = {}, 0
local function zoneChain(questId, zoneId, gray)
    local now = GetTime()
    if now - zoneChainAt > 60 then wipe(zoneChainCache) zoneChainAt = now end
    local key = questId .. ":" .. tostring(zoneId)
    local c = zoneChainCache[key]
    if c then return c end
    c = {}
    local seen = { [questId] = true }
    local function walk(id, depth)
        if depth > R.CHAIN_DEPTH then return end
        local ok, q = pcall(Q.QuestieDB.GetQuest, id)
        if not ok or not q then return end
        for _, nextId in ipairs(followUps(q)) do
            if not seen[nextId] then
                seen[nextId] = true
                local ok2, nq = pcall(Q.QuestieDB.GetQuest, nextId)
                if ok2 and nq and canDo(nq) and not done(nextId) and not nq.IsRepeatable then
                    local zs = tonumber(nq.zoneOrSort)
                    local inZone = zs and zs > 0 and zoneOf(zs) == zoneId
                    local ql = tonumber(nq.level or nq.questLevel)
                    local w, verdict = 1, nil
                    if R.SoloWeight then w, verdict = R.SoloWeight(nextId) end
                    if inZone then
                        if not (ql and ql <= gray) and w > 0 and verdict ~= "dungeon" then
                            c[#c + 1] = { nextId, questXP(nextId) * w, ql }
                        end
                        walk(nextId, depth + 1)            -- only follow the chain while it stays here
                    end
                end
            end
        end
    end
    walk(questId, 1)
    zoneChainCache[key] = c
    return c
end

function R.ZoneName(areaId)
    local ok, n = pcall(Q.ZoneDB.GetZoneName, areaId)
    return ok and n or ("zone " .. tostring(areaId))
end

local function playerZone()
    local m = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
    local a = m and Q.ZoneDB.GetAreaIdByUiMapId and Q.ZoneDB:GetAreaIdByUiMapId(m)
    local z = a and zoneOf(a)
    -- right after a /reload or a loading screen the map isn't known for a moment: use the last zone you were in, or
    -- the route briefly thinks you're nowhere and sends you off to a far zone's hand-ins
    if z then
        if QuestRouteCharDB and QuestRouteCharDB.lastZone ~= z then QuestRouteCharDB.lastZone = z end
        R.zoneKnownAt = GetTime()
        return z
    end
    return QuestRouteCharDB and QuestRouteCharDB.lastZone or nil
end
R.PlayerZone, R.ZoneOf = playerZone, zoneOf

-- capital cities: their quests count, but a city isn't a place to go and quest in
R.CITY = { [1497] = true, [1637] = true, [1638] = true, [1519] = true, [1537] = true, [1657] = true }
local qzCache = {}
local function questZone(questId)
    local c = qzCache[questId]
    if c == nil then
        local ok, q = pcall(Q.QuestieDB.GetQuest, questId)
        local zs = ok and q and tonumber(q.zoneOrSort)
        c = (zs and zs > 0) and zoneOf(zs) or false
        qzCache[questId] = c
    end
    return c or nil
end
function R.Zones(steps, x, y, inst)
    local zones = {}
    -- grey quests (the game's own cut-off: 40 and below at 51) pay next to nothing: they don't make a zone worth going to
    local L0 = UnitLevel("player")
    local hereZ0 = playerZone()
    local grayZ = (L0 <= 39) and (L0 - floor(L0 / 10) - 5) or (L0 - floor(L0 / 5) - 1)
    for _, s in ipairs(steps) do
      local qlz = s.kind ~= "turnin" and questLevel(s)
      -- dungeon quests: their XP comes from a dungeon run, not from going to the zone; noted, not counted
      local dz = s.solo == "dungeon" and s.kind ~= "turnin"
      if dz then
          local pz = s.points and s.points[1]
          local zid = pz and zoneOf(pz[4])
          if zid then
              local Z = zones[zid]
              if not Z then Z = { id = zid, xp = 0, cost = 0, n = 0, quests = {}, dist = huge } zones[zid] = Z end
              Z.dungeonQ = Z.dungeonQ or {}
              Z.dungeonQ[s.questId] = true
          end
      end
      if not dz and not (qlz and qlz <= grayZ) then
        local d, p = nearest(s.points, x, y, inst)
        p = p or s.points[1]
        s.zonePoint = p
        if p then
            -- a quest belongs to the zone it's about (its own zone in the quest data), not where its giver stands:
            -- a hub on a zone's edge that sends you next door counts for next door. Hand-ins go where the NPC is.
            local z = (s.kind ~= "turnin" and questZone(s.questId)) or zoneOf(p[4])
            local Z = zones[z]
            if not Z then Z = { id = z, xp = 0, cost = 0, n = 0, quests = {}, dist = huge, city = R.CITY[z] } zones[z] = Z end
            if not Z.quests[s.questId] then
                Z.quests[s.questId] = true
                Z.n = Z.n + 1
                -- another zone is a stay of a level or more: its quests are judged at your level + 1
                local zAhead = (z ~= hereZ0) and R.ZoneLevelAhead() or 0
                local lv = levelFactor(s, zAhead)
                local qlv = s.kind ~= "turnin" and questLevel(s)
                if qlv then Z.lv = Z.lv or {} Z.lv[#Z.lv + 1] = qlv end
                local tf, when, fade, tsrc = timing(s)
                if tsrc == "forever" then Z.foreverN = (Z.foreverN or 0) + 1 end
                local raw = s.xp
                local ql0 = s.kind == "pickup" and questLevel(s)
                s.lowGap = (ql0 and UnitLevel("player") - ql0 > R.FIT_BELOW and (s.chainN or 0) == 0) or nil
                Z.xp = Z.xp + raw                         -- what you'd actually get (shown)
                Z.val = (Z.val or 0) + raw * tf * lv * (s.lowGap and R.LOW_QUEST_W or 1) * (s.soloW or 1)      -- what it's worth, by timing and level (ranked)
                if when == "now" then Z.guideNow = (Z.guideNow or 0) + 1
                elseif when == "later" then Z.guideLater = (Z.guideLater or 0) + 1 end
                if fade then Z.fading = (Z.fading or 0) + 1 end
                Z.chainN = (Z.chainN or 0) + (s.chainN or 0)
                -- the split of what's left: waiting to be handed in, still to do, and what chains would open up (undiscounted)
                if s.kind == "turnin" then Z.turnXP = (Z.turnXP or 0) + (s.xp or 0) else Z.workXP = (Z.workXP or 0) + (s.xp or 0) end
                Z.chainRaw = (Z.chainRaw or 0) + (s.chainRaw or 0)
                -- the chain's later quests in this zone: counted as quests of the zone (each its own pick-up, work and hand-in)
                do
                    for _, f in ipairs(zoneChain(s.questId, z, grayZ)) do
                        if not Z.quests[f[1]] then
                            Z.quests[f[1]] = true
                            Z.chainQ = (Z.chainQ or 0) + 1
                            if f[3] then Z.lv = Z.lv or {} Z.lv[#Z.lv + 1] = f[3] end
                            Z.xp = Z.xp + f[2]
                            Z.val = (Z.val or 0) + f[2] * lv
                            Z.cost = Z.cost + R.QUEST_COST.pickup + R.WALK_IN_ZONE      -- the same as a quest you can pick up now
                        end
                    end
                end
            end
            local _, lw = levelFactor(s, (z ~= hereZ0) and R.ZoneLevelAhead() or 0)
            Z.cost = Z.cost + (s.kind == "objective" and (s.work * lw + R.QUEST_COST.objective) or R.QUEST_COST[s.kind] * lw)
                     + R.WALK_IN_ZONE
            -- where the zone is: the nearest of its steps that's actually inside it (else any, until one is)
            local inZ = zoneOf(p[4]) == z
            if inZ and (d < Z.dist or not Z.pointIn) then Z.dist, Z.point, Z.pointIn = d, p, true
            elseif not Z.pointIn and (d < Z.dist or not Z.point) then Z.dist, Z.point = d, p end
        end
      end
    end
    -- each zone's quest levels: lowest, highest, and the middle one (the level most of them suit)
    for _, Z in pairs(zones) do
        if Z.lv and #Z.lv > 0 then
            table.sort(Z.lv)
            Z.lvMin, Z.lvMax, Z.lvMid = Z.lv[1], Z.lv[#Z.lv], Z.lv[math.floor((#Z.lv + 1) / 2)]
        end
    end
    R.zoneStats = zones
    local here = playerZone()
    local best, bestRate, hereRate = nil, 0, 0
    for z, Z in pairs(zones) do
        local travel, how, from, to = 0, nil, nil, nil
        if z ~= here then
            if R.TravelTime and Z.point then travel, how, from, to = R.TravelTime(x, y, inst, Z.point, speed())
            elseif Z.dist == huge then travel = R.OTHER_CONTINENT
            else travel = Z.dist / speed() end
            if travel == huge then travel = R.OTHER_CONTINENT end
        end
        Z.travel, Z.how, Z.from, Z.to = travel, how, from, to
        Z.rate = (Z.val or Z.xp) / max(1, travel + Z.cost)
        if z == here then hereRate = Z.rate end
        if z ~= here and not Z.city and Z.n + (Z.chainQ or 0) >= R.ZONE_STAY_MIN and Z.rate > bestRate then best, bestRate = Z, Z.rate end
    end
    -- nearly done here (under R.NEARLY_DONE of quests left): the best of the rest is the next zone
    local hz = here and zones[here]
    local hereLeft = hz and hz.cost or 0
    R.zoneHere = here and zones[here] or { id = here, xp = 0, n = 0, rate = 0 }
    -- steady, not flickering: keep last time's pick unless another beats it by 25%, and keep calling it "better"
    -- while it is still 10% ahead (it takes 30% to start calling it better)
    if not R.zonePick and not R.zonePickLoaded then            -- after a /reload: keep the pick from before it
        R.zonePickLoaded = true
        local sv = QuestRouteCharDB and QuestRouteCharDB.zonePick
        if sv and sv.id and sv.at and time and time() - sv.at < 900 then R.zonePick = sv.id end
    end
    local keep = R.Unsettled() and 1.7 or 1.25
    local prev = R.zonePick and zones[R.zonePick]
    if prev and prev ~= zones[here] and prev.n + (prev.chainQ or 0) >= R.ZONE_STAY_MIN and prev.rate > 0 and (not best or best == prev or best.rate < prev.rate * keep) then
        best, bestRate = prev, prev.rate
    end
    if best and R.zonePick and best.id ~= R.zonePick then R.NoteFlip() end
    R.zonePick = best and best.id or nil
    if QuestRouteCharDB and time then QuestRouteCharDB.zonePick = best and { id = best.id, at = time() } or nil end
    local need = (best and R.zoneBetterId == best.id) and 1.1 or R.BETTER_BY
    R.zoneBetter = (here and best and bestRate > hereRate * need) and best or nil
    R.zoneBetterId = R.zoneBetter and R.zoneBetter.id or nil
    R.zoneNext = (here and best and not R.zoneBetter and hereLeft < R.NEARLY_DONE) and best or nil
    -- a clearly better zone, worth the trip: ask for the move (it shows in the route after what you're on)
    R.zoneMove = nil
    local b, hzone = R.zoneBetter, here and zones[here]
    if b and b.n >= 6 and (b.travel or 0) > 120 then
        local bNow = (b.guideNow or 0) * 2 >= b.n
        local hereNow = hzone and hzone.n >= 3 and (hzone.guideNow or 0) * 2 >= hzone.n
        if (bNow or b.rate > hereRate * R.MOVE_BY) and not hereNow then R.zoneMove = b end
    end
    -- another continent: the route itself can't reach it, so compare it with the best zone on this one (not with a
    -- city you happen to stand in); clearly better and with plenty to do, and the route sends you there
    local bestHere, bestAway = 0, nil
    for _, Z in pairs(zones) do
        if Z.point and Z.point[3] == inst then
            if Z.n >= 3 and Z.rate > bestHere then bestHere = Z.rate end
        elseif Z.n >= R.AWAY_MIN and (not bestAway or Z.rate > bestAway.rate) then
            bestAway = Z
        end
    end
    if not R.awayId and not R.awayLoaded then
        R.awayLoaded = true
        local sv = QuestRouteCharDB and QuestRouteCharDB.awayPick
        if sv and sv.id and sv.at and time and time() - sv.at < 900 then R.awayId = sv.id end
    end
    local pa = R.awayId and zones[R.awayId]
    if bestAway and pa and pa ~= bestAway and pa.n >= R.AWAY_MIN and pa.point and pa.point[3] ~= inst
       and pa.rate * (R.Unsettled() and 1.7 or 1.25) > bestAway.rate then
        bestAway = pa                                    -- the last pick stays unless another is clearly better
    end
    R.zoneAway = (bestAway and bestAway.rate > bestHere * R.BETTER_BY) and bestAway or nil
    if R.zoneAway and R.awayId and R.zoneAway.id ~= R.awayId then R.NoteFlip() end
    R.awayId = R.zoneAway and R.zoneAway.id or nil
    if QuestRouteCharDB and time then QuestRouteCharDB.awayPick = R.awayId and { id = R.awayId, at = time() } or nil end
    R.zoneTable = zones
    -- what RestedXP's guides do at this level
    R.rxpZone = nil
    local names
    local lvl = UnitLevel("player")
    for _, g in ipairs((R.KB_GUIDES or {})[R.faction] or {}) do
        local race = select(2, UnitRace("player"))
        local skyOnly = g[3]:find("Zephras") and race ~= "Skyborne"      -- the Skyborne starting isle
        local special = g[3]:find("%(") or g[3]:find("Mage") or g[3]:find("AoE") or g[3]:find("Hunter") or g[3]:find("^_")
        if not skyOnly and not special and lvl >= g[1] and lvl < g[2] + (g[1] == g[2] and 1 or 0) then
            -- the guides for everyone (not a race, class or AoE-grind one): up to two names
            names = names or {}
            local dup = false
            for _, n in ipairs(names) do if n == g[3] then dup = true end end
            if not dup and #names < 2 then names[#names + 1] = g[3] end
        end
    end
    if names then R.rxpZone = table.concat(names, ", ") end
end


-- the journal also notes hand-ins and new levels, so the time each choice took can be read back
do
    local f = CreateFrame("Frame")
    pcall(f.RegisterEvent, f, "QUEST_TURNED_IN")
    pcall(f.RegisterEvent, f, "PLAYER_LEVEL_UP")
    f:SetScript("OnEvent", function(_, e, a, b)
        if e == "QUEST_TURNED_IN" then
            local rec = R.xpRaw and R.xpRaw[a]
            local note
            if rec and rec[1] > 0 and rec[3] and tonumber(b) and tonumber(b) > 0 and rec[2] == UnitLevel("player") and rec[2] > rec[3] then
                local gap = math.min(rec[2] - rec[3], 12)
                QuestRouteDB = QuestRouteDB or {}
                QuestRouteDB.xpLearn = QuestRouteDB.xpLearn or {}
                local t = QuestRouteDB.xpLearn[gap] or { n = 0, sum = 0 }
                t.n = t.n + 1
                t.sum = t.sum + math.min(3, tonumber(b) / rec[1])
                if t.n > 40 then t.n, t.sum = t.n / 2, t.sum / 2 end        -- newer hand-ins count more over time
                QuestRouteDB.xpLearn[gap] = t
                note = format("figure was %d (gap %d)", rec[1], gap)
            end
            R.Journal("turnin", { "quest " .. tostring(a), tostring(b or 0) .. " XP", note })
        else R.Journal("level", { "reached " .. tostring(a) }) end
    end)
end

-- ------------------------------------------------------------- what to do ---
-- Plain instructions for a step, from Questie's quest data: { action = one line for the arrow, lines = the
-- objectives with progress, summary = the quest's own one-line goal }.
local function clip(t, n) t = tostring(t or "") if #t > n then return t:sub(1, n - 3) .. "..." end return t end
function R.StepHelp(step)
    if step and step.kind == "travel" and step.zone then
        local Z = step.zone
        local out = { lines = R.TravelDirections(Z) }
        out.lines[#out.lines + 1] = format("|cff33ff33%d quests there, ~%dk XP|r: better than what's left %s%s", Z.n, floor(Z.xp / 1000), step.sea and "on this side" or "here", R.ZoneTag(Z))
        out.action = clip(out.lines[1], 70)
        return out
    end
    if not (step and Q.QuestieDB) then return nil end
    local ok, quest = pcall(Q.QuestieDB.GetQuest, step.questId)
    if not ok or not quest then return nil end
    local out = { lines = {} }
    local desc = quest.Description
    if type(desc) == "table" then desc = desc[1] end
    if type(desc) == "string" and desc ~= "" then out.summary = clip(desc:gsub("%s+", " "), 140) end
    if step.kind == "pickup" and step.itemStart then
        out.action = "Right-click the item in your bags"
        out.lines[1] = format("Right-click |cffffffff%s|r in your bags to start the quest", step.who or "the item")
    elseif step.kind == "pickup" then
        out.action = "Talk to " .. clip(step.who or "the quest giver", 24)
        out.lines[1] = format("Talk to |cffffffff%s|r to get the quest", step.who or "the quest giver")
        if step.needsRoom == true then out.lines[2] = "|cffffaa33Log is full:|r abandon a quest you don't need first"
        elseif step.needsRoom then out.lines[2] = format("|cffffaa33Log is full:|r drop |cffffffff%s|r first (you can spare it)", clip(step.needsRoom, 30)) end
    elseif step.kind == "turnin" then
        out.action = "Hand in to " .. clip(step.who or "the quest giver", 22)
        out.lines[1] = format("Talk to |cffffffff%s|r to hand it in (+%d XP)", step.who or "the quest giver", floor(step.xp or 0))
        out.summary = nil
    else
        local VERBS = { monster = "Kill", item = "Collect", object = "Use", event = "", killcount = "Kill" }
        local ents = {}   -- every objective of the quest: with several, they share one line
        local function add(list)
            for _, obj in pairs(list or {}) do
                local needed, got = tonumber(obj.Needed) or 1, tonumber(obj.Collected) or 0
                local done = obj.Completed or got >= needed
                local name = obj.Description or obj.Text
                if not name then for _, sd in pairs(obj.spawnList or {}) do name = sd.Name break end end
                name = name or "objective"
                -- "Dunemaul Brute slain" with a "Kill" in front reads twice: say it once
                if (VERBS[obj.Type or ""] or "") == "Kill" then
                    name = name:gsub("%s+slain$", ""):gsub("%s+killed$", "")
                end
                local count = needed > 1 and format(" %d/%d", got, needed) or ""
                local front = needed > 1 and format("%d/%d ", got, needed) or ""   -- the count in front of the name
                local verbW = VERBS[obj.Type or ""] or ""
                if done then
                    local ln = format("|cff33ff33done:|r |cff808080%s%s|r", front, name)
                    out.lines[#out.lines + 1] = ln
                    ents[#ents + 1] = { line = ln, part = format("|cff808080%s%s|r", front, name), idx = #out.lines }
                else
                    local verb = VERBS[obj.Type or ""] or ""
                    local from, denseLine = {}, nil
                    if obj.Type == "item" then
                        -- the sources that live on this continent, nearest first (Questie lists them all, and some
                        -- are across the sea: Hinterlands owlbeasts for a Feralas quest)
                        local px, py, pinst = HBD:GetPlayerWorldPosition()
                        local cands = {}
                        for _, sd in pairs(obj.spawnList or {}) do
                            if sd.Name and sd.Name ~= name then
                                local d = huge
                                if px then
                                    local key = "s" .. quest.Id .. ":" .. tostring(sd.Name) .. ":" .. tostring(sd.Id or "")
                                    local c = worldCache[key]
                                    if not c then c = toWorld(sd.Spawns) worldCache[key] = c end
                                    for _, p in ipairs(c) do
                                        if p[3] == pinst then
                                            local dd = sqrt((p[1] - px) ^ 2 + (p[2] - py) ^ 2)
                                            if dd < d then d = dd end
                                        end
                                    end
                                end
                                local pk = px and d < huge and not sd.IsRare and packedSpawns("p" .. quest.Id .. ":" .. tostring(sd.Name) .. ":" .. tostring(sd.Id or ""), sd.Spawns, pinst)
                                cands[#cands + 1] = { sd.Name, d, sd.IsRare and 1 or 0, pk }
                            end
                        end
                        table.sort(cands, function(a, b)
                            if (a[2] < huge) ~= (b[2] < huge) then return a[2] < huge end   -- on this continent first
                            if a[3] ~= b[3] then return a[3] < b[3] end                      -- rares last
                            return a[2] < b[2]
                        end)
                        local dens = {}
                        for _, c in ipairs(cands) do if c[4] then dens[#dens + 1] = c end end
                        if #dens >= 1 then
                            -- mobs that stand on the same spawn points (a pack of different types) are one group,
                            -- not several times the mobs
                            table.sort(dens, function(a, b) if a[4][1] ~= b[4][1] then return a[4][1] > b[4][1] end return a[2] < b[2] end)
                            local groups = {}
                            for _, c in ipairs(dens) do
                                local joined
                                for _, g in ipairs(groups) do
                                    local lead, hit = g.lead[4][3], 0
                                    for _, p in ipairs(c[4][3]) do
                                        for _, q2 in ipairs(lead) do
                                            if (p[1] - q2[1]) ^ 2 + (p[2] - q2[2]) ^ 2 <= 30 * 30 then hit = hit + 1 break end
                                        end
                                    end
                                    if hit >= 0.6 * #c[4][3] then g.names[#g.names + 1] = c[1] g.n = max(g.n, c[4][1]) joined = true break end
                                end
                                if not joined then groups[#groups + 1] = { lead = c, names = { c[1] }, n = c[4][1] } end
                            end
                            if #groups >= 2 or #groups[1].names >= 2 then
                                local dp = {}
                                for k = 1, math.min(3, #groups) do
                                    local g = groups[k]
                                    local nm = g.names[1]
                                    if #g.names > 1 then nm = nm .. " + " .. g.names[2] .. (#g.names > 2 and (" +" .. (#g.names - 2)) or "") end
                                    dp[#dp + 1] = format("%s ~%d%s", nm, g.n, #g.names > 1 and " (same spawns)" or "")
                                end
                                denseLine = "|cffa0a0a0  most mobs close together (spawns within 120 yd): " .. table.concat(dp, ", ") .. "|r"
                            end
                        end
                        local anyHere = cands[1] and cands[1][2] < huge
                        for _, c in ipairs(cands) do
                            if #from < 3 and (c[2] < huge or not anyHere) then from[#from + 1] = c[1] end
                        end
                    end
                    -- a "kill N of any of these" objective: name the mobs that count, nearest first
                    if obj.Type == "killcount" or (obj.Type == "monster" and needed > 1) then
                        local px, py, pinst = HBD:GetPlayerWorldPosition()
                        local cands = {}
                        for _, sd in pairs(obj.spawnList or {}) do
                            if sd.Name then
                                local nm = sd.Name:gsub("%s+slain$", "")
                                if nm ~= name then
                                    local d = huge
                                    if px then
                                        local key = "s" .. quest.Id .. ":" .. tostring(sd.Name) .. ":" .. tostring(sd.Id or "")
                                        local c = worldCache[key]
                                        if not c then c = toWorld(sd.Spawns) worldCache[key] = c end
                                        for _, p in ipairs(c) do
                                            if p[3] == pinst then
                                                local dd = sqrt((p[1] - px) ^ 2 + (p[2] - py) ^ 2)
                                                if dd < d then d = dd end
                                            end
                                        end
                                    end
                                    cands[#cands + 1] = { nm, d, sd.IsRare and 1 or 0 }
                                end
                            end
                        end
                        table.sort(cands, function(a, b)
                            if a[3] ~= b[3] then return a[3] < b[3] end
                            return a[2] < b[2]
                        end)
                        for _, c in ipairs(cands) do
                            if #from < 4 and c[2] < huge then from[#from + 1] = c[1] end
                        end
                        if #from > 0 then from.any = true end
                    end
                    local src = #from > 0 and ((from.any and " (any of: " or " from ") .. table.concat(from, ", ") .. (from.any and ")" or "")) or ""
                    out.lines[#out.lines + 1] = format("%s%s|cffffffff%s|r%s", verb ~= "" and (verb .. " ") or "", front, name, src)
                    ents[#ents + 1] = { part = format("%s|cffffffff%s|r", front, name), verb = verb, idx = #out.lines }
                    -- density is only used to order the mob list above, not shown
                    -- what you've actually looted it from (Questie's list can miss some)
                    -- drop memory (R.DropRates) feeds the recommendations only; not shown
                    out.action = out.action or clip(format("%s%s%s", verb ~= "" and (verb .. " ") or "", front, name), 60)
                end
            end
        end
        add(quest.Objectives)
        add(quest.SpecialObjectives)
        if #ents > 1 then
            -- one line: "Kill 5/15 Scout, 0/15 Warrior, 3/10 Shaman" (verb once per run of the same verb)
            local verbs, parts, last = {}, {}, nil
            for _, e in ipairs(ents) do
                local v = e.verb
                if v and v ~= "" and v ~= last then parts[#parts + 1] = (#parts > 0 and "; " or "") .. v .. " " .. e.part
                else parts[#parts + 1] = (#parts > 0 and ", " or "") .. e.part end
                if v then last = v end
            end
            local keep = {}
            for _, e in ipairs(ents) do keep[e.idx] = true end
            local rest = {}
            for i, l in ipairs(out.lines) do if not keep[i] then rest[#rest + 1] = l end end
            out.lines = rest
            table.insert(out.lines, 1, table.concat(parts))
        end
        -- a quest item you have to use (a gun, a sprayer, a totem...): say so, and on what
        local use = R.QuestUseItem(quest)
        if use then
            local target = out.summary and (out.summary:match("[Ff]rom ([%w%s'%-]-) using") or out.summary:match("[Oo]n ([%w%s'%-]-) to ")
                           or out.summary:match("[Uu]se .- on ([%w%s'%-]+)"))
            local line
            out.useTarget = target
            if not out.useTarget and step.otype == "monster" and step.who then out.useTarget = step.who end
            if use.have then
                line = format("|cff66ccffUse|r |cffffffff%s|r%s", use.name, target and (" on " .. target) or "")
                out.action = clip(format("Use %s%s", use.name, target and (" on " .. target) or ""), 70)
                -- the item is how you get them, so "from <mob>" would only mislead
                if target then for i, l in ipairs(out.lines) do out.lines[i] = l:gsub(" from [^|]+$", "") end end
            else
                line = format("|cffff7777Missing quest item:|r %s (from the quest giver)", use.name)
            end
            table.insert(out.lines, 1, line)
        end
    end
    return out
end

--- the quest's own item to use, if it has one: { id, name, have } (an item with a "Use:" effect that the quest
--- gives you or needs)
function R.QuestUseItem(quest)
    local ids = {}
    if quest.sourceItemId and quest.sourceItemId ~= 0 then ids[#ids + 1] = quest.sourceItemId end
    for _, id in pairs(quest.requiredSourceItems or {}) do ids[#ids + 1] = id end
    for _, id in ipairs(ids) do
        local spell = (C_Item and C_Item.GetItemSpell and C_Item.GetItemSpell(id)) or (GetItemSpell and GetItemSpell(id))
        if spell then
            local name = (C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(id))
                      or ((C_Item and C_Item.GetItemInfo) or GetItemInfo)(id) or ("item " .. id)
            local count = (C_Item and C_Item.GetItemCount and C_Item.GetItemCount(id)) or (GetItemCount and GetItemCount(id)) or 0
            return { id = id, name = name, have = count > 0 }
        end
    end
end

-- ------------------------------------------------------ quests you can't get ---
-- A profession quest (fishing, first aid, ...) needs that skill at a level: without it the quest giver won't offer
-- it, though Questie may still list it. And any pickup the quest giver doesn't actually offer when you talk to them
-- is set aside (and remembered across reloads), so the route never sends you to a quest you can't take.
R.notOffered = R.notOffered or {}
local SKILL_NAMES = { [356] = "Fishing", [129] = "First Aid", [185] = "Cooking", [171] = "Alchemy", [164] = "Blacksmithing",
    [333] = "Enchanting", [202] = "Engineering", [182] = "Herbalism", [165] = "Leatherworking", [186] = "Mining",
    [393] = "Skinning", [197] = "Tailoring" }
-- spells that mean you know a profession (any rank), for clients without the old skill list
local SKILL_SPELLS = { [356] = { 7620, 7731, 7732, 18248 }, [129] = { 3273, 3274, 7924, 10846 },
                       [185] = { 2550, 3102, 3413, 18260 } }
local function mySkill(skillId)
    local want = SKILL_NAMES[skillId]
    if not want then return nil end
    -- the old skill list (Classic)
    if GetNumSkillLines and GetSkillLineInfo and (GetNumSkillLines() or 0) > 0 then
        for i = 1, GetNumSkillLines() do
            local name, isHeader, _, rank = GetSkillLineInfo(i)
            if not isHeader and name == want then return rank or 0 end
        end
        return 0
    end
    -- the newer profession list
    if GetProfessions and GetProfessionInfo then
        local list = { GetProfessions() }
        for i = 1, 6 do
            local idx = list[i]
            if idx then
                local name, _, rank, _, _, _, line = GetProfessionInfo(idx)
                if line == skillId or name == want then return rank or 0 end
            end
        end
        return 0
    end
    -- last resort: do you know the profession's spell at all?
    local spells = SKILL_SPELLS[skillId]
    local known = IsPlayerSpell or IsSpellKnown
    if spells and known then
        for _, id in ipairs(spells) do if known(id) then return 1 end end
        return 0
    end
    return nil
end
R.MySkill = mySkill
function R.MeetsSkill(quest)
    local req = quest.requiredSkill
    if type(req) ~= "table" or not req[1] then
        -- no requirement in the data: a quest that's plainly about fishing still needs Fishing
        local d = quest.Description
        if type(d) == "table" then d = table.concat(d, " ") end
        if type(d) == "string" and (d:find("[Ff]ish up") or d:find("[Ff]ishing")) then
            local r = mySkill(356)
            if r ~= nil and r == 0 then return false end
        end
        return true
    end
    local P = QuestieLoader and QuestieLoader.ImportModule and QuestieLoader:ImportModule("QuestieProfessions")
    if P and P.HasProfessionAndSkillLevel then
        local ok, has = pcall(P.HasProfessionAndSkillLevel, P, req)
        if ok and has ~= nil then return has and true or false end
    end
    local rank = mySkill(req[1])
    if rank == nil then return true end             -- can't tell: leave it in
    return rank >= (req[2] or 1)
end

-- Remembered between sessions (QuestRouteCharDB.notOffered), so a /reload doesn't send you back for it. It is
-- tried again when you gain a level, or hand in a quest that is one of its earlier quests.
function R.SaveNotOffered(id)
    QuestRouteCharDB = QuestRouteCharDB or {}
    QuestRouteCharDB.notOffered = QuestRouteCharDB.notOffered or {}
    QuestRouteCharDB.notOffered[id] = { lvl = UnitLevel("player") }
end
local function forgetNotOffered(id)
    R.notOffered[id] = nil
    if QuestRouteCharDB and QuestRouteCharDB.notOffered then QuestRouteCharDB.notOffered[id] = nil end
end
R.recentlyAccepted = {}
do
    local f = CreateFrame("Frame")
    for _, e in ipairs({ "PLAYER_LOGIN", "QUEST_TURNED_IN", "PLAYER_LEVEL_UP", "QUEST_ACCEPTED" }) do pcall(f.RegisterEvent, f, e) end
    f:SetScript("OnEvent", function(_, e, a, b)
        if e == "QUEST_ACCEPTED" then
            -- (the quest id is the last argument; the first is the log slot on some clients)
            for _, id in ipairs({ a, b }) do
                if type(id) == "number" then R.recentlyAccepted[id] = GetTime() forgetNotOffered(id) end
            end
        elseif e == "PLAYER_LOGIN" then
            local saved = QuestRouteCharDB and QuestRouteCharDB.notOffered
            if type(saved) ~= "table" then return end
            local L = UnitLevel("player")
            for id, v in pairs(saved) do
                if type(v) == "table" and v.lvl == L then R.notOffered[id] = true else saved[id] = nil end
            end
        elseif e == "PLAYER_LEVEL_UP" then
            for id in pairs(R.notOffered) do forgetNotOffered(id) end
        elseif e == "QUEST_TURNED_IN" and a then
            for id in pairs(R.notOffered) do
                local ok, quest = pcall(Q.QuestieDB.GetQuest, id)
                local hit = false
                if ok and quest then
                    for _, key in ipairs({ "preQuestSingle", "preQuestGroup" }) do
                        local t = quest[key]
                        if type(t) == "table" then for _, q in ipairs(t) do if q == a then hit = true end end end
                    end
                end
                if hit then forgetNotOffered(id) end
            end
        end
    end)
end

-- when you talk to the quest giver of the current pickup and it isn't offered, set it aside
local function offeredIds()
    local ids, titles = {}, {}
    if C_GossipInfo and C_GossipInfo.GetAvailableQuests then
        for _, q in ipairs(C_GossipInfo.GetAvailableQuests() or {}) do
            if q.questID then ids[q.questID] = true end
            if q.title then titles[q.title] = true end
        end
    end
    if GetNumAvailableQuests and GetAvailableTitle then
        for i = 1, GetNumAvailableQuests() or 0 do local t = GetAvailableTitle(i) if t then titles[t] = true end end
    end
    if GetQuestID and GetTitleText then
        local id = GetQuestID() if id and id > 0 then ids[id] = true end
        local t = GetTitleText() if t then titles[t] = true end
    end
    return ids, titles
end
do
    local f = CreateFrame("Frame")
    -- Only the lists of quests count (GOSSIP_SHOW, QUEST_GREETING): a single quest's own window (QUEST_DETAIL) shows
    -- only that quest, so every other quest the giver has would wrongly look "not offered".
    for _, e in ipairs({ "GOSSIP_SHOW", "QUEST_GREETING" }) do pcall(f.RegisterEvent, f, e) end
    f:SetScript("OnEvent", function()
        local cur = R.current and R.current.step
        if not (cur and cur.kind == "pickup") then return end
        local npc = UnitName and UnitName("npc")
        if not (npc and cur.who and npc == cur.who) then return end
        C_Timer.After(0.2, function()
            -- accepted a moment ago (by hand or by an auto-accept addon): it was offered
            if R.recentlyAccepted[cur.questId] and GetTime() - R.recentlyAccepted[cur.questId] < 10 then return end
            if C_QuestLog and C_QuestLog.GetLogIndexForQuestID and C_QuestLog.GetLogIndexForQuestID(cur.questId) then return end
            local ids, titles = offeredIds()
            if not ids[cur.questId] and not titles[cur.name or ""] then
                R.notOffered[cur.questId] = true
                R.SaveNotOffered(cur.questId)
                if R.ClearCommit then R.ClearCommit() end
                R.Journal("not offered", { tostring(cur.questId) .. ":" .. tostring(cur.name), "by " .. npc })
                print(format("|cffffd100QuestRoute:|r %s doesn't offer \"%s\" to you, so it's off the route for now.", npc, cur.name or "?"))
                if R.MarkDirty then R.MarkDirty() end
            end
        end)
    end)
end

-- ------------------------------------------------- can you take this quest? ---
-- Questie decides what's available; this checks it again against the game's own record of what you've done, so a
-- gap in Questie's data doesn't send you to a quest giver for nothing:
--   already done                     (the game says you've completed it)
--   prerequisites                    (any one of preQuestSingle, every one of preQuestGroup, must be done)
--   one of a pair                    (exclusiveTo: doing one closes the others)
--   your level                       (requiredLevel / requiredMaxLevel)
-- Anything set aside is noted in the journal once per session, with the reason.
local doneQ = function(id) return C_QuestLog and C_QuestLog.IsQuestFlaggedCompleted and C_QuestLog.IsQuestFlaggedCompleted(id) end
local reported = {}
local function setAside(quest, why)
    if not reported[quest.Id or quest.name] then
        reported[quest.Id or quest.name] = true
        if R.Journal then R.Journal("can't take", { tostring(quest.Id) .. ":" .. tostring(quest.name), why }) end
    end
    return false
end
function R.CanTake(quest)
    local id = quest.Id
    if id and doneQ(id) then return setAside(quest, "already done") end
    local single = quest.preQuestSingle
    if type(single) == "table" and #single > 0 then
        local any = false
        for _, q in ipairs(single) do if doneQ(q) then any = true break end end
        if not any then return setAside(quest, "needs one of its earlier quests first") end
    end
    local group = quest.preQuestGroup
    if type(group) == "table" then
        for _, q in ipairs(group) do
            if not doneQ(q) then return setAside(quest, "needs quest " .. tostring(q) .. " first") end
        end
    end
    local excl = quest.exclusiveTo
    if type(excl) == "table" then
        for _, q in ipairs(excl) do
            if doneQ(q) or (C_QuestLog and C_QuestLog.GetLogIndexForQuestID and C_QuestLog.GetLogIndexForQuestID(q)) then
                return setAside(quest, "you did or have its alternative (" .. tostring(q) .. ")")
            end
        end
    end
    local L = UnitLevel("player")
    if (tonumber(quest.requiredLevel) or 0) > L then return false end     -- (quietly: it'll come in a level or two)
    if (tonumber(quest.requiredMaxLevel) or 0) > 0 and L > tonumber(quest.requiredMaxLevel) then
        return setAside(quest, "you're above its level limit")
    end
    return true
end

-- ------------------------------------------------------------- PvP quests ---
-- Battleground and other PvP quests need you to queue and play matches: not route material. Off unless
-- QuestRouteDB.pvpQuests is set (/qroute pvp).
local BG_ZONES = { [3277] = true, [3358] = true, [2597] = true }   -- Warsong Gulch, Arathi Basin, Alterac Valley
local BG_WORDS = { "Warsong Gulch", "Arathi Basin", "Alterac Valley", "Battleground" }
function R.IsPvPQuest(quest, id)
    if QuestRouteDB and QuestRouteDB.pvpQuests then return false end
    local z = quest.zoneOrSort
    if z and (BG_ZONES[z] or z == -25) then return true end             -- -25: the Battlegrounds quest category
    local okT, tag = pcall(Q.QuestieDB.GetQuestTagInfo, id)
    if okT and tag == 41 then return true end                           -- 41: PvP
    local name = quest.name or ""
    local d = quest.Description
    if type(d) == "table" then d = table.concat(d, " ") end
    for _, w in ipairs(BG_WORDS) do
        if name:find(w, 1, true) or (type(d) == "string" and d:find(w, 1, true)) then return true end
    end
    return false
end

--- the other objective steps (not yet used) with a spot within R.OVERLAP yards of p: indexes into steps
function R.OverlapsAt(steps, used, i, p, inst)
    local out = {}
    if not p then return out end
    local r2 = R.OVERLAP * R.OVERLAP
    for j, q in ipairs(steps) do
        if j ~= i and not used[j] and q.kind == "objective" and q.questId ~= steps[i].questId then
            for _, pt in ipairs(q.points) do
                if pt[3] == inst then
                    local dx, dy = pt[1] - p[1], pt[2] - p[2]
                    if dx * dx + dy * dy <= r2 then out[#out + 1] = j break end
                end
            end
        end
    end
    return out
end

-- ------------------------------------------------------------ on the way ---
-- Other quests' mobs and objects close to the line from you to where the route sends you: worth doing as you pass.
R.ON_WAY = 80             -- yards from the line
R.ON_WAY_MIN = 120        -- only for trips longer than this
local function segDist(px, py, ax, ay, bx, by)
    local dx, dy = bx - ax, by - ay
    local L2 = dx * dx + dy * dy
    local t = L2 > 0 and max(0, min(1, ((px - ax) * dx + (py - ay) * dy) / L2)) or 0
    local cx, cy = ax + t * dx, ay + t * dy
    return sqrt((px - cx) ^ 2 + (py - cy) ^ 2), t
end
--- { { step, at = 0..1 along the way } }, nearest the start first, at most n
function R.OnTheWay(n)
    local cur = R.current
    if not (cur and cur.point and R.lastSteps and HBD) then return {} end
    local x, y, inst = HBD:GetPlayerWorldPosition()
    if not x or inst ~= cur.point[3] then return {} end
    local bx, by = cur.point[1], cur.point[2]
    if sqrt((bx - x) ^ 2 + (by - y) ^ 2) < R.ON_WAY_MIN then return {} end
    local skip = { [cur.step] = true }
    for _, a in ipairs(cur.alsoHere or {}) do skip[a] = true end
    local out = {}
    for _, st in ipairs(R.lastSteps) do
        if st.kind == "objective" and not skip[st] and st.questId ~= cur.step.questId then
            local bestD, bestT = huge, nil
            for _, pt in ipairs(st.points) do
                if pt[3] == inst then
                    local d, t = segDist(pt[1], pt[2], x, y, bx, by)
                    if d < bestD then bestD, bestT = d, t end
                end
            end
            -- along the way, not at the very end (that's "also here")
            if bestD <= R.ON_WAY and bestT and bestT < 0.9 then out[#out + 1] = { step = st, at = bestT } end
        end
    end
    table.sort(out, function(a, b) return a.at < b.at end)
    while #out > (n or 2) do table.remove(out) end
    return out
end

--- the quest item to use for where the route has you now: the current step's, else one of the quests worked here
--- (returns item id, the step it's for) or nil
function R.CurrentUseItem()
    local cur = R.current
    if not (cur and Q.QuestieDB) then return nil end
    local list = { cur.step }
    for _, a in ipairs(cur.alsoHere or {}) do list[#list + 1] = a end
    for _, st in ipairs(list) do
        if st.kind == "objective" then
            local ok, quest = pcall(Q.QuestieDB.GetQuest, st.questId)
            local use = ok and quest and R.QuestUseItem(quest)
            if use and use.have then
                local okh, help = pcall(R.StepHelp, st)
                return use.id, st, okh and help and help.useTarget or nil
            end
        end
    end
end

-- the countdown first, on a timed quest's lines
do
    local base = R.StepHelp
    R.StepHelp = function(step)
        local out = base(step)
        local tl = out and step and step.questId and step.questId > 0 and R.TimedLeft(step.questId)
        if tl then table.insert(out.lines, 1, format("|cffffaa33Timed quest: %d min %02d s left|r", floor(tl / 60), floor(tl % 60))) end
        if out and step and step.kind == "pickup" and out.lines and R.SeenRewardUpgrade then
            local link, ratio = R.SeenRewardUpgrade(step.questId)
            if link then out.lines[#out.lines + 1] = format("|cff33ff33Reward you saw: %s, about %d%% better than what you wear|r", link, floor((ratio - 1) * 100 + 0.5)) end
        end
        if out and step and step.guideSkip and out.lines then
            out.lines[#out.lines + 1] = "|cffa0a0a0RestedXP's guide skips this quest: low priority.|r"
        end
        return out
    end
end

--- quests the route leaves out or ranks low because they look too tough alone (elite or group quests), most useful first:
--- ones already in your log, then by verdict
function R.GroupQuests()
    local out = {}
    for _, e in pairs(R.leftOut or {}) do out[#out + 1] = e end
    table.sort(out, function(a, b)
        if a.have ~= b.have then return a.have end
        if a.verdict ~= b.verdict then return a.verdict == "group" end
        return (a.name or "") < (b.name or "")
    end)
    return out
end

--- what else you could do in one trip to a group quest: other quests (in your log or to pick up) with spots within
--- 400 yards of its own, and the chain after it. Returns a short text for the quest's hover.
function R.GroupBundle(e)
    local lines = {}
    if R.Chain then
        local okc, xp, n = pcall(R.Chain, e.id)
        if okc and n and n > 0 then lines[#lines + 1] = format("%d more quest%s follow it in its chain (~%s XP)", n, n > 1 and "s" or "", R.KXP and R.KXP(xp) or floor(xp)) end
    end
    local near, seen = {}, { [e.id] = true }
    for _, st in ipairs(R.lastSteps or {}) do
        if st.questId and st.questId > 0 and not seen[st.questId] and not (R.leftOut and R.leftOut[st.questId]) and st.points then
            local hit = false
            for _, p in ipairs(st.points) do
                for _, g in ipairs(e.points or {}) do
                    if p[3] == g[3] and (p[1] - g[1]) ^ 2 + (p[2] - g[2]) ^ 2 <= 400 ^ 2 then hit = true break end
                end
                if hit then break end
            end
            if hit then seen[st.questId] = true near[#near + 1] = st.name or "?" end
        end
    end
    if #near > 0 then
        local shown = {}
        for i = 1, math.min(#near, 5) do shown[i] = near[i] end
        lines[#lines + 1] = "Same area, for one trip: " .. table.concat(shown, ", ") .. (#near > 5 and format(" and %d more", #near - 5) or "")
    end
    return table.concat(lines, "\n")
end

-- ------------------------------------------------------------- escort waits ---
-- Measures how long escorts keep you waiting (the NPC away on someone else's escort, or not spawned): from when
-- you reach the giver of an escort quest you haven't taken until you take it. Over 30 minutes, or leaving first
-- (more than 150 yards away), isn't counted. Saved per quest in QuestRouteDB.escortWait = { [questId] = { n, sum } }.
do
    local waiting = {}            -- questId -> time you got there
    local f, acc = CreateFrame("Frame"), 0
    f:RegisterEvent("QUEST_ACCEPTED")
    f:SetScript("OnEvent", function(_, _, a1, a2)
        local qid = (type(a2) == "number" and a2 > 0) and a2 or a1
        local t0 = qid and waiting[qid]
        if not t0 then return end
        waiting[qid] = nil
        local w = GetTime() - t0
        if w < 1800 then
            QuestRouteDB.escortWait = QuestRouteDB.escortWait or {}
            local e = QuestRouteDB.escortWait[qid] or { n = 0, sum = 0 }
            e.n, e.sum = e.n + 1, e.sum + w
            QuestRouteDB.escortWait[qid] = e
            if R.Journal then R.Journal("escort", { format("waited %d s for escort %d (average now %d s)", floor(w), qid, floor(e.sum / e.n)) }) end
        end
    end)
    f:SetScript("OnUpdate", function(_, dt)
        acc = acc + dt
        if acc < 2 then return end
        acc = 0
        if not (HBD and R.lastSteps) then return end
        local x, y, inst = HBD:GetPlayerWorldPosition()
        if not x then return end
        for _, st in ipairs(R.lastSteps) do
            if st.kind == "pickup" and st.questId and st.points and isEscort(st.questId) then
                local d = nearest(st.points, x, y, inst)
                if d < 30 and not waiting[st.questId] then waiting[st.questId] = GetTime()
                elseif d > 150 and waiting[st.questId] then waiting[st.questId] = nil end
            end
        end
    end)
end
