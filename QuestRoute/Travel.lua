-- QuestRoute travel: how long it takes to get somewhere, walking or by the flight paths you know.
--
-- Flight masters and flight times come from RestedXP's Forever data when it's installed (RXP.taxiPos: where each
-- flight master is; RXP.FPDB: seconds between two of them). Without RestedXP, QuestRoute's own copy: flight masters
-- from the flight maps you open and from Questie's NPC data, flight times from the flights you take (else an estimate
-- from the distance). The flight paths you know are the ones RestedXP has recorded
-- for this character, plus every one this addon sees as reachable when you open a flight master's map.
local ADDON, R = ...
local sqrt, huge, min = math.sqrt, math.huge, math.min
local format = string.format

R.FLIGHT_OVERHEAD = 25
R.FLY_MARGIN, R.FLY_EXTRA = 1.2, 30   -- a flight must beat the walk by this much: walks to a flight master can't see mountains, so they are guesses     -- seconds: talking to the flight master, taking off, landing
R.BOAT_TIME = 600          -- seconds to another continent (boat or zeppelin, with the wait)

local function rxp() return type(RXP) == "table" and RXP.FPDB and RXP.taxiPos and RXP end

-- flight paths this character knows: nodeId -> true
function R.KnownFlights()
    local known = {}
    local c = QuestRouteCharDB and QuestRouteCharDB.flights
    if c then for id in pairs(c) do known[id] = true end end
    local rx = RXPCData and RXPCData.flightPaths
    if type(rx) == "table" then for id in pairs(rx) do if type(id) == "number" then known[id] = true end end end
    return known
end

-- the flight masters of your faction, as { id, x, y, inst } in the planner's world positions (x west, y north)
local nodesCache, nodesFaction
-- QuestRoute's own copy (no RestedXP needed): every flight master on a flight map you've opened, with its position,
-- saved account-wide per faction (positions don't change). One flight master per continent fills in all of it.
local function ownNodes()
    local faction = UnitFactionGroup("player")
    local t = QuestRouteDB and QuestRouteDB.taxiNodes and QuestRouteDB.taxiNodes[faction]
    local list = {}
    for id, n in pairs(t or {}) do list[#list + 1] = { id = id, x = n.x, y = n.y, inst = n.inst, name = n.name } end
    return list
end
-- Flight masters from Questie's NPC database (QuestRoute needs Questie anyway): name and position of every flight
-- master friendly to you. They carry no flight path number, so they only fill gaps: one that isn't on a flight map
-- you've opened yet shows up as a flight path you don't know (for the "talk to the flight master" tip).
local qfm, mergedCache, mergedMine
local function questieFlightMasters()
    if qfm then return qfm end
    local QL = rawget(_G, "QuestieLoader")
    if not QL then return {} end
    local okT, T = pcall(QL.ImportModule, QL, "Townsfolk")
    local okD, DB = pcall(QL.ImportModule, QL, "QuestieDB")
    local okZ, ZDB = pcall(QL.ImportModule, QL, "ZoneDB")
    local H = LibStub and LibStub("HereBeDragons-2.0", true)
    local ids = okT and T and T.townsfolk and T.townsfolk["Flight Master"]
    if not (ids and okD and DB and DB.GetNPC and okZ and ZDB and H) then return {} end   -- Questie still loading: try later
    local list = {}
    for _, id in ipairs(ids) do
        local ok, npc = pcall(DB.GetNPC, DB, id)
        if ok and npc and npc.spawns and npc.friendly ~= false then
            for areaId, spawns in pairs(npc.spawns) do
                local ui = ZDB:GetUiMapIdByAreaId(areaId)
                local sp = ui and spawns and spawns[1]
                if sp and sp[1] and sp[1] >= 0 then
                    local wx, wy, wi = H:GetWorldCoordinatesFromZone(sp[1] / 100, sp[2] / 100, ui)
                    if wx then list[#list + 1] = { id = "q" .. id, x = wx, y = wy, inst = wi, name = npc.subName and npc.name or npc.name, questie = true } end
                end
            end
        end
    end
    qfm = list
    return list
end
R.QuestieFlightMasters = questieFlightMasters

local function nodes()
    local A = rxp()
    if not A then
        -- what your flight maps showed, plus Questie's flight masters that aren't near any of those (kept until a
        -- flight map adds nodes, so the route planner doesn't redo it on every call)
        local list = ownNodes()
        local mine = #list
        if mergedCache and mergedMine == mine and qfm then return mergedCache end
        for _, q in ipairs(questieFlightMasters()) do
            local near = false
            for i = 1, mine do
                local n = list[i]
                if n.inst == q.inst and (n.x - q.x) ^ 2 + (n.y - q.y) ^ 2 < 80 * 80 then near = true break end
            end
            if not near then list[#list + 1] = q end
        end
        if qfm then mergedCache, mergedMine = list, mine end
        return list
    end
    local faction = UnitFactionGroup("player")
    if nodesCache and nodesFaction == faction then return nodesCache end
    local fid = faction == "Alliance" and 1 or 2
    local list = {}
    for inst, byNode in pairs(A.taxiPos) do
        for id, t in pairs(byNode) do
            local flag = t.flag or 3
            if flag == 3 or flag % (fid * 2) >= fid then
                -- RestedXP keeps UnitPosition's order (north, west); the planner uses (west, north)
                list[#list + 1] = { id = id, x = t.wy, y = t.wx, inst = inst }
            end
        end
    end
    nodesCache, nodesFaction = list, faction
    return list
end

-- shortest flight times between known flight paths (through other known ones), from each known node
local flightCache, flightKey
local function flightTimes(known)
    local A = rxp()
    local faction = UnitFactionGroup("player")
    local graph = A and A.FPDB[faction]
    if not graph then
        -- without RestedXP: every pair of known flight masters on one continent, at the time you've flown it, else
        -- an estimate from the distance (flights don't go straight: a third longer)
        graph = {}
        local byId, list = {}, ownNodes()
        for _, n in ipairs(list) do byId[n.id] = n end
        local flown = QuestRouteCharDB and QuestRouteCharDB.flightTimes or {}
        for a in pairs(known) do
            local na = byId[a]
            if na then
                graph[a] = {}
                for b in pairs(known) do
                    local nb = byId[b]
                    if nb and b ~= a and nb.inst == na.inst then
                        local dx, dy = nb.x - na.x, nb.y - na.y
                        local t = flown[(na.name or "") .. ">" .. (nb.name or "")]
                        graph[a][b] = t or sqrt(dx * dx + dy * dy) / (R.TAXI_SPEED or 20) * 1.33
                    end
                end
            end
        end
    end
    local key = faction .. (A and "" or ":own")
    for id in pairs(known) do key = key .. ":" .. id end
    if flightKey == key then return flightCache end
    local all = {}
    for src in pairs(known) do
        local dist, seen = { [src] = 0 }, {}
        while true do
            local u, best = nil, huge
            for n, d in pairs(dist) do if not seen[n] and d < best then u, best = n, d end end
            if not u then break end
            seen[u] = true
            for v, t in pairs(graph[u] or {}) do
                if type(v) == "number" and known[v] and type(t) == "number" then
                    local nd = best + t
                    if nd < (dist[v] or huge) then dist[v] = nd end
                end
            end
        end
        all[src] = dist
    end
    flightCache, flightKey = all, key
    return all
end

--- Seconds to get from (x, y) on instance inst to point p ({x, y, inst, ...}), and how: "walk", "fly" or "boat".
--- Also the flight masters to use when flying.
function R.TravelTime(x, y, inst, p, speed, noHearth)
    speed = speed or R.SPEED
    local walk = huge
    if p[3] == inst then walk = R.WalkTime(x, y, p[1], p[2], inst, speed) end
    local best, how, from, to = walk, "walk", nil, nil
    if walk < 90 then return best, how end          -- close enough: no flight beats it
    local known = R.KnownFlights()
    if next(known) then
        local times = flightTimes(known)
        local list = nodes()
        -- walking time to each known flight master near you, and from each near the target
        local starts, ends = {}, {}
        for _, n in ipairs(list) do
            if known[n.id] then
                if n.inst == inst then
                    starts[#starts + 1] = { n.id, R.WalkTime(x, y, n.x, n.y, inst, speed), n }
                end
                if n.inst == p[3] then
                    ends[#ends + 1] = { n.id, R.WalkTime(n.x, n.y, p[1], p[2], p[3], speed), n }
                end
            end
        end
        for _, s in ipairs(starts) do
            local row = times[s[1]]
            if row then
                for _, e in ipairs(ends) do
                    local ft = row[e[1]]
                    if ft then
                        local total = s[2] + ft + e[2] + R.FLIGHT_OVERHEAD
                        if total < best and total * R.FLY_MARGIN + R.FLY_EXTRA < walk then best, how, from, to = total, "fly", s[3], e[3] end
                    end
                end
            end
        end
    end
    if best == huge and p[3] ~= inst then best, how = R.BOAT_TIME, "boat" end
    -- the hearthstone, when it is ready and lands you nearer: hearth, then walk or fly from the inn
    if not noHearth and R.HearthReady and best > 180 and R.HearthReady() then
        local hp = R.HearthPoint()
        if hp then
            local t2, how2, f2, to2 = R.TravelTime(hp[1], hp[2], hp[3], p, speed, true)
            t2 = t2 + R.HEARTH_TIME
            if t2 < best - 60 - (R.HEARTH_WORTH or 0) then best, how, from, to = t2, (how2 == "fly") and "hearth+fly" or "hearth", f2, to2 end
        end
    end
    return best, how, from, to
end

--- A fast version of TravelTime for many targets from one place: the flight part (walk to a known flight master,
--- fly to each other one) is worked out once, then each target only looks at the flight masters near it.
--- Returns function(p) -> seconds, how, from, to (same as TravelTime).
function R.TravelFrom(x, y, inst, speed)
    speed = speed or R.SPEED
    local known = R.KnownFlights()
    local arrive = {}             -- node -> { seconds to be standing there by air, the node you flew from, node }
    if next(known) then
        local times = flightTimes(known)
        local starts = {}
        for _, n in ipairs(nodes()) do
            if known[n.id] and n.inst == inst then
                starts[#starts + 1] = { n, R.WalkTime(x, y, n.x, n.y, inst, speed) }
            end
        end
        for _, e in ipairs(nodes()) do
            if known[e.id] then
                local best, bestFrom = huge, nil
                for _, s in ipairs(starts) do
                    local ft = times[s[1].id] and times[s[1].id][e.id]
                    if ft and s[2] + ft < best then best, bestFrom = s[2] + ft, s[1] end
                end
                if bestFrom then arrive[#arrive + 1] = { e, best + R.FLIGHT_OVERHEAD, bestFrom } end
            end
        end
    end
    local hearthReady = R.HearthReady and R.HearthReady()
    local hp = hearthReady and R.HearthPoint and R.HearthPoint()
    return function(p)
        local walk = huge
        if p[3] == inst then walk = R.WalkTime(x, y, p[1], p[2], inst, speed) end
        if walk < 90 then return walk, "walk" end
        local best, how, from, to = walk, "walk", nil, nil
        for _, a in ipairs(arrive) do
            local e = a[1]
            if e.inst == p[3] and a[2] < best then
                local dx, dy = e.x - p[1], e.y - p[2]
                local leg = sqrt(dx * dx + dy * dy) / speed
                if a[2] + leg < best then leg = R.WalkTime(e.x, e.y, p[1], p[2], p[3], speed) end
                local total = a[2] + leg
                if total < best and total * R.FLY_MARGIN + R.FLY_EXTRA < walk then best, how, from, to = total, "fly", a[3], e end
            end
        end
        if best == huge and p[3] ~= inst then best, how = R.BOAT_TIME, "boat" end
        if hp and best > 180 then
            local t2, how2, f2, to2 = R.TravelTime(hp[1], hp[2], hp[3], p, speed, true)
            t2 = t2 + R.HEARTH_TIME
            if t2 < best - 60 - (R.HEARTH_WORTH or 0) then best, how, from, to = t2, (how2 == "fly") and "hearth+fly" or "hearth", f2, to2 end
        end
        return best, how, from, to
    end
end

function R.FlightName(node)
    local A = rxp()
    local f = A and A.FPDB[UnitFactionGroup("player")]
    local e = node and f and f[node.id]
    local name = (e and e.name) or (node and node.name)
    return name and (name:match("^([^,]+)") or name) or nil
end

-- remember the flight paths you know whenever a flight master's map is open
local ev = CreateFrame("Frame")
ev:RegisterEvent("TAXIMAP_OPENED")
ev:SetScript("OnEvent", function()
    QuestRouteCharDB = QuestRouteCharDB or {}
    QuestRouteCharDB.flights = QuestRouteCharDB.flights or {}
    local store = QuestRouteCharDB.flights
    local added = false
    -- the modern way: every node on this map with its state
    local mapID = GetTaxiMapID and GetTaxiMapID()
    if C_TaxiMap and C_TaxiMap.GetAllTaxiNodes and mapID then
        local ok, list = pcall(C_TaxiMap.GetAllTaxiNodes, mapID)
        if ok and type(list) == "table" then
            local H = LibStub and LibStub("HereBeDragons-2.0", true)
            QuestRouteDB = QuestRouteDB or {}
            QuestRouteDB.taxiNodes = QuestRouteDB.taxiNodes or {}
            local faction = UnitFactionGroup("player")
            local own = QuestRouteDB.taxiNodes[faction] or {}
            QuestRouteDB.taxiNodes[faction] = own
            for _, n in ipairs(list) do
                -- state 0 = here, 1 = reachable (known); 2 = not known yet
                if n.nodeID and (n.state == 0 or n.state == 1) and not store[n.nodeID] then store[n.nodeID] = true added = true end
                -- where it is (all of them, known or not): the map position turned into world coordinates
                local pos = n.position
                local px, py = pos and (pos.x or (pos.GetXY and pos:GetXY())), pos and pos.y
                if n.nodeID and px and py and H and H.GetWorldCoordinatesFromZone then
                    local wx, wy, winst = H:GetWorldCoordinatesFromZone(px, py, mapID)
                    if wx and wy then own[n.nodeID] = { x = wx, y = wy, inst = winst, name = n.name } end
                end
            end
            nodesCache = nil
        end
    end
    -- the old way: match the names in the list to RestedXP's flight data
    local A = rxp()
    if not added and A and NumTaxiNodes and TaxiNodeName and TaxiNodeGetType then
        local byName = {}
        for id, e in pairs(A.FPDB[UnitFactionGroup("player")] or {}) do if e.name then byName[e.name] = id end end
        for i = 1, NumTaxiNodes() do
            local t = TaxiNodeGetType(i)
            local id = byName[TaxiNodeName(i) or ""]
            if id and (t == "CURRENT" or t == "REACHABLE") then store[id] = true end
        end
    end
    flightKey = nil
    if R.Refresh then pcall(R.Refresh) end
end)

-- ------------------------------------------------------------ zones on the way ---
-- The zones a straight walk from (x1, y1) to (x2, y2) passes through, in order, by name. Zone shapes come from
-- HereBeDragons' map rectangles, so a border crossed only at a corner can be missed or added: it's a guide.
local zoneList, zoneListInst
local function zonesOn(inst)
    if zoneListInst == inst and zoneList then return zoneList end
    local H = LibStub and LibStub("HereBeDragons-2.0", true)
    local out = {}
    if H and H.mapData then
        local ZONE = (Enum and Enum.UIMapType and Enum.UIMapType.Zone) or 3
        for id, m in pairs(H.mapData) do
            if type(m) == "table" and m.instance == inst and m.mapType == ZONE and (m[1] or 0) > 0 then
                local name = m.name
                if not name and C_Map and C_Map.GetMapInfo then local info = C_Map.GetMapInfo(id) name = info and info.name end
                if name then out[#out + 1] = { id = id, name = name, area = (m[1] or 0) * (m[2] or 0) } end
            end
        end
        table.sort(out, function(a, b) return a.area < b.area end)     -- smallest first: the best match for a point
    end
    zoneList, zoneListInst = out, inst
    return out
end

local function zoneAt(H, x, y, inst)
    for _, z in ipairs(zonesOn(inst)) do
        local zx, zy = H:GetZoneCoordinatesFromWorld(x, y, z.id, true)
        if zx and zx >= 0 and zx <= 1 and zy >= 0 and zy <= 1 then return z.name end
    end
end
R.ZoneAtWorld = function(x, y, inst)
    local H = LibStub and LibStub("HereBeDragons-2.0", true)
    return H and H.GetZoneCoordinatesFromWorld and zoneAt(H, x, y, inst)
end

local alongCache = {}
function R.ZonesAlong(x1, y1, x2, y2, inst)
    local H = LibStub and LibStub("HereBeDragons-2.0", true)
    if not (H and H.GetZoneCoordinatesFromWorld and x1 and x2) then return {} end
    local key = format("%d:%d:%d:%d:%s", math.floor(x1 / 40), math.floor(y1 / 40), math.floor(x2 / 40), math.floor(y2 / 40), tostring(inst))
    if alongCache[key] then return alongCache[key] end
    local dx, dy = x2 - x1, y2 - y1
    local n = math.max(6, math.min(40, math.floor(sqrt(dx * dx + dy * dy) / 120)))
    local out = {}
    for i = 0, n do
        local name = zoneAt(H, x1 + dx * i / n, y1 + dy * i / n, inst)
        if name and out[#out] ~= name then out[#out + 1] = name end
    end
    alongCache = { [key] = out }            -- one route at a time is all the panel needs
    return out
end

-- ------------------------------------------------------------ new flight paths ---
-- A flight master you haven't talked to yet, near a place, in a part of the world none of your known flight paths
-- covers: worth picking up on the way, because every later trip there gets shorter.
R.FP_NEAR = 700           -- yards: a flight master this close to a quest spot is "on the way"
R.FP_COVER = 1200         -- yards: a known flight path this close already covers the area
R.NEW_FP_BONUS = 1.3      -- a step that also gets you a new flight path is worth this much more

local newFpCache, newFpKey = setmetatable({}, { __mode = "k" }), nil
function R.NewFlightNear(x, y, inst, radius)
    radius = radius or R.FP_NEAR
    local known = R.KnownFlights()
    local list = nodes()
    local bestNode, bestD, covered = nil, huge, false
    for _, n in ipairs(list) do
        if n.inst == inst then
            local dx, dy = n.x - x, n.y - y
            local d = sqrt(dx * dx + dy * dy)
            if known[n.id] then
                if d <= R.FP_COVER then covered = true end
            elseif d <= radius and d < bestD then
                bestNode, bestD = n, d
            end
        end
    end
    if covered or not bestNode then return nil end
    return bestNode, bestD
end

--- the same for a route point ({x, y, inst}), remembered until you learn another flight path
function R.NewFlightFor(p)
    if not p then return nil end
    local n = 0
    for _ in pairs(R.KnownFlights()) do n = n + 1 end
    if newFpKey ~= n then newFpCache = setmetatable({}, { __mode = "k" }) newFpKey = n end
    local c = newFpCache[p]
    if c == nil then
        c = R.NewFlightNear(p[1], p[2], p[3]) or false
        newFpCache[p] = c
    end
    return c or nil
end

--- the nearest flight master you don't know yet within radius yards (whether or not the area is covered)
--- true when routes can't use flights yet: no RestedXP and no flight master's map opened on this character
function R.NeedsFlightMap()
    return not rxp() and not next(R.KnownFlights())
end

function R.FlightNodesNear(x, y, inst, radius)
    local known = R.KnownFlights()
    local best, bd = nil, radius or 250
    for _, n in ipairs(nodes()) do
        if n.inst == inst and not known[n.id] then
            local dx, dy = n.x - x, n.y - y
            local d = sqrt(dx * dx + dy * dy)
            if d <= bd then best, bd = n, d end
        end
    end
    return best, best and bd
end

-- ------------------------------------------------------------ walking for real ---
-- A straight line isn't a walk: some zones can't be crossed on foot (Mount Hyjal is a wall of mountains in this
-- version of the game), and paths wind around hills. So a long walk is checked for those zones and counted a bit
-- longer for each zone it crosses.
R.NO_WALK = {}                -- zones you can't cross on foot at all
-- zones with only one way in: a walk may enter or leave them only from these neighbours. Mount Hyjal (new in
-- WoW Forever) is reached only through Darkwhisper Gorge in southern Winterspring, so a straight line from
-- Azshara or Felwood "through Hyjal" isn't a walk at all.
R.ONE_WAY_IN = {
    ["Mount Hyjal"] = { ["Winterspring"] = true },
    ["Hyjal"] = { ["Winterspring"] = true },
}
-- zones where a way through is doubtful: a walk through them counts this many times as long, and the panel
-- says the walk is uncertain (none at the moment)
R.HARD_WALK = {}
R.WALK_DETOUR = 1.15          -- paths aren't straight
R.WALK_PER_ZONE = 0.15        -- and each border crossed adds a bit more
R.WALK_CHECK = 400            -- yards: shorter walks are taken as they are

local walkCache, walkN = {}, 0
function R.WalkTime(x1, y1, x2, y2, inst, speed)
    local dx, dy = x2 - x1, y2 - y1
    local d = sqrt(dx * dx + dy * dy)
    local t = d / (speed or R.SPEED)
    if d < R.WALK_CHECK then return t end
    local key = format("%d:%d:%d:%d:%s", math.floor(x1 / 100), math.floor(y1 / 100), math.floor(x2 / 100), math.floor(y2 / 100), tostring(inst))
    local f = walkCache[key]
    if f == nil then
        local H = LibStub and LibStub("HereBeDragons-2.0", true)
        f = R.WALK_DETOUR
        if H and H.GetZoneCoordinatesFromWorld then
            local n = math.max(6, math.min(30, math.floor(d / 150)))
            local seq, hard = {}, 1
            for i = 0, n do
                local z = zoneAt(H, x1 + dx * i / n, y1 + dy * i / n, inst)
                if z and R.NO_WALK[z] then f = false break end
                if z and R.HARD_WALK[z] then hard = math.max(hard, R.HARD_WALK[z]) end
                if z and seq[#seq] ~= z then seq[#seq + 1] = z end
            end
            -- a one-way-in zone: every step into or out of it must be from one of its allowed neighbours
            if f then
                for i, z in ipairs(seq) do
                    local ok = R.ONE_WAY_IN[z]
                    if ok and ((seq[i - 1] and seq[i - 1] ~= z and not ok[seq[i - 1]])
                            or (seq[i + 1] and seq[i + 1] ~= z and not ok[seq[i + 1]])) then
                        f = false break
                    end
                end
            end
            if f then f = f * (1 + R.WALK_PER_ZONE * math.max(0, #seq - 1)) * hard end
        end
        if walkN > 2000 then walkCache, walkN = {}, 0 end
        walkCache[key], walkN = f, walkN + 1
    end
    return f and t * f or huge
end

R.FlightNodes = function() return nodes() end
