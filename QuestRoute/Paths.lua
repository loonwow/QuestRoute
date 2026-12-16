-- Walking estimates from routes the RestedXP guides walk (PathData.lua).
-- WoW gives addons no terrain or path data, so this is a guess from where guide authors actually ran: when the
-- straight line to a spot is a lot shorter than the way the guide's own routes go (cliffs, water, ridges between),
-- it says so, and when the straight line is blocked it can name a waypoint on the known way around.
-- Display only: it reads your position and tells you where a known route runs; you do the running.
local _, R = ...
local sqrt, floor, huge = math.sqrt, math.floor, math.huge

local P = R.PATH
local ready, adj, grid
local CELL = 200
local NEAR = 400        -- yards: how far from a known route point a start or end may be

local function build()
    ready = true
    if not (P and P.X) then return false end
    adj, grid = {}, {}
    local X, Y, E, n0 = P.X, P.Y, P.E, P.n0
    local function inst(i) return i <= n0 and 0 or 1 end
    for i = 1, #X do
        local k = inst(i) .. ":" .. floor(X[i] / CELL) .. ":" .. floor(Y[i] / CELL)
        local c = grid[k]
        if not c then c = {} grid[k] = c end
        c[#c + 1] = i
    end
    for i = 1, #E, 2 do
        local a, b = E[i], E[i + 1]
        local d = sqrt((X[a] - X[b]) ^ 2 + (Y[a] - Y[b]) ^ 2)
        local la, lb = adj[a], adj[b]
        if not la then la = {} adj[a] = la end
        if not lb then lb = {} adj[b] = lb end
        la[#la + 1] = b la[#la + 1] = d
        lb[#lb + 1] = a lb[#lb + 1] = d
    end
    return true
end

-- the known route point nearest (x, y) within NEAR yards
local function nearest(x, y, inst)
    local X, Y = P.X, P.Y
    local cx, cy = floor(x / CELL), floor(y / CELL)
    local best, bd = nil, NEAR * NEAR
    local rings = floor(NEAR / CELL) + 1
    for dx = -rings, rings do
        for dy = -rings, rings do
            local c = grid[inst .. ":" .. (cx + dx) .. ":" .. (cy + dy)]
            if c then
                for _, i in ipairs(c) do
                    local d2 = (X[i] - x) ^ 2 + (Y[i] - y) ^ 2
                    if d2 < bd then best, bd = i, d2 end
                end
            end
        end
    end
    return best, best and sqrt(bd) or nil
end

-- A* over the known legs; returns the node list from a to b and its length
local function search(a, b)
    local X, Y = P.X, P.Y
    local function h(i) return sqrt((X[i] - X[b]) ^ 2 + (Y[i] - Y[b]) ^ 2) end
    local g, from, closed = { [a] = 0 }, {}, {}
    -- a small binary heap of { f, node }
    local heap, hn = {}, 0
    local function push(f, n)
        hn = hn + 1
        heap[hn] = { f, n }
        local i = hn
        while i > 1 do
            local p = floor(i / 2)
            if heap[p][1] <= heap[i][1] then break end
            heap[p], heap[i] = heap[i], heap[p]
            i = p
        end
    end
    local function pop()
        local top = heap[1]
        heap[1] = heap[hn] heap[hn] = nil hn = hn - 1
        local i = 1
        while true do
            local l, r, s = i * 2, i * 2 + 1, i
            if l <= hn and heap[l][1] < heap[s][1] then s = l end
            if r <= hn and heap[r][1] < heap[s][1] then s = r end
            if s == i then break end
            heap[s], heap[i] = heap[i], heap[s]
            i = s
        end
        return top
    end
    push(h(a), a)
    local steps = 0
    while hn > 0 and steps < 9000 do
        steps = steps + 1
        local top = pop()
        local u = top[2]
        if u == b then
            local path, n = {}, b
            while n do table.insert(path, 1, n) n = from[n] end
            return path, g[b]
        end
        if not closed[u] then
            closed[u] = true
            local l = adj[u]
            if l then
                for k = 1, #l, 2 do
                    local v, d = l[k], l[k + 1]
                    local ng = g[u] + d
                    if not g[v] or ng < g[v] then
                        g[v], from[v] = ng, u
                        push(ng + h(v), v)
                    end
                end
            end
        end
    end
    return nil
end

local H
local cache = { key = nil, at = 0, px = nil, py = nil, info = nil }
local MIN_STRAIGHT = 250          -- yards: shorter trips aren't worth estimating

-- the trip from where you stand to (tx, ty): { len, straight, ratio, path = { {x,y}, ... } } or nil
function R.PathInfo(tx, ty, tinst)
    if not (tx and ty) then return nil end
    if not ready and not build() then return nil end
    if not adj then return nil end
    H = H or (LibStub and LibStub("HereBeDragons-2.0", true))
    if not H then return nil end
    local px, py, pinst = H:GetPlayerWorldPosition()
    if not px or (issecretvalue and (issecretvalue(px) or issecretvalue(py))) or pinst ~= tinst then return nil end
    local now = GetTime()
    local key = floor(tx / 30) .. ":" .. floor(ty / 30)
    local moved = cache.px and ((px - cache.px) ^ 2 + (py - cache.py) ^ 2) or huge
    if cache.key == key and now - cache.at < 8 and moved < 60 * 60 then return cache.info end
    cache.key, cache.at, cache.px, cache.py = key, now, px, py
    cache.info = nil
    local straight = sqrt((tx - px) ^ 2 + (ty - py) ^ 2)
    if straight < MIN_STRAIGHT then return nil end
    local a, da = nearest(px, py, pinst)
    local b, db = nearest(tx, ty, tinst)
    if not (a and b) then return nil end
    local path, len
    if a == b then path, len = { a }, 0 else path, len = search(a, b) end
    if not path then return nil end
    len = len + da + db
    local pts = {}
    for _, n in ipairs(path) do pts[#pts + 1] = { P.X[n], P.Y[n] } end
    cache.info = { len = len, straight = straight, ratio = len / straight, path = pts, key = key }
    return cache.info
end

-- a waypoint on the known way around, once the detour warning fired for this target (you ran and the straight line
-- didn't get shorter): returns { x, y, inst }, info. It latches for a few minutes so the arrow doesn't flip between
-- the wall and the way around. (The route's length alone says little: the guide routes are sparse, so a "way
-- around" is often longer than it needs to be. Only the blocked line you actually ran into counts as a sign.)
local latchKey, latchAt = nil, 0
function R.PathVia(target)
    if not (target and target[1]) then return nil end
    local now = GetTime()
    local key = floor(target[1] / 30) .. ":" .. floor(target[2] / 30)
    if R.detour and now - R.detour.at <= 25 then latchKey, latchAt = key, now end
    if not (latchKey == key and now - latchAt < 180) then return nil end
    local info = R.PathInfo(target[1], target[2], target[3])
    if not info then return nil end
    H = H or (LibStub and LibStub("HereBeDragons-2.0", true))
    local px, py = H:GetPlayerWorldPosition()
    if not px then return nil end
    -- first point of the route still ahead (a bit more than a stone's throw away)
    local path = info.path
    local pick = path[#path]
    for _, p in ipairs(path) do
        if (p[1] - px) ^ 2 + (p[2] - py) ^ 2 > 45 * 45 then pick = p break end
    end
    return { pick[1], pick[2], target[3] }, info
end
