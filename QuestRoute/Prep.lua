-- Level 60 prep: the best gear you can work toward for level 60, per slot, scored for your current spec at
-- level 60, from three sources:
--   dungeon drops and dungeon quest rewards (the Dungeon Journal addon's loot tables, if it's installed)
--   the auction house (the gear list's scan: anything up to level 60, at TSM's price)
-- Read-only: it reads other addons' tables and item stats, nothing else. Built in the background, a few items
-- a frame, out of combat only.
local ADDON, R = ...
local format, floor, min, max = string.format, math.floor, math.min, math.max

R.PREP_MIN_DUNGEON_LEVEL = 55      -- dungeons whose range reaches at least this level
R.BOSS_HIT_CAP = 9                 -- melee hit to stop missing level 63 bosses (Classic's number, not yet checked on Forever)
R.PREP_PER_SLOT = 3

local prep = { state = "idle", items = {}, done = 0, total = 0, results = {}, spec = nil }
R.Prep = prep

local SLOT_NAMES = { [1] = "Head", [2] = "Neck", [3] = "Shoulder", [5] = "Chest", [6] = "Waist", [7] = "Legs",
    [8] = "Feet", [9] = "Wrist", [10] = "Hands", [11] = "Finger", [12] = "Finger", [13] = "Trinket", [14] = "Trinket",
    [15] = "Back", [16] = "Main hand", [17] = "Off hand", [18] = "Ranged" }
R.SLOT_NAMES = SLOT_NAMES

local function journal()
    local ns = rawget(_G, "ForeverDungeonJournal_NS")
    return type(ns) == "table" and type(ns.DB) == "table" and ns.DB or nil
end

--- every candidate: { id, source } from dungeons for level 55+ and their quests
local function candidates()
    local out, seen = {}, {}
    local function add(id, source)
        id = tonumber(id)
        if id and not seen[id] then seen[id] = true out[#out + 1] = { id = id, source = source } end
    end
    for dungeon, d in pairs(journal() or {}) do
        local hi = type(d) == "table" and type(d.level) == "string" and tonumber(d.level:match("%-(%d+)"))
        if hi and hi >= R.PREP_MIN_DUNGEON_LEVEL then
            for _, b in ipairs(d.bosses or {}) do
                for _, l in ipairs(b.loot or {}) do
                    if type(l) == "table" and (l[4] or 0) >= 3 then add(l[1], format("%s: %s", dungeon, b.name or "?")) end
                end
            end
            for _, q in ipairs(d.quests or {}) do
                for _, l in ipairs(q.rewardItems or {}) do
                    if type(l) == "table" then add(l[1], format("Quest: %s (%s)", q.name or "?", dungeon)) end
                end
            end
        end
    end
    return out
end

-- level-60 weights for your spec (RestedXP's 50-60 set, or the Holy set), used while scoring
local function weights60()
    local spec = R.MySpec and R.MySpec()
    if spec == "Holy" and R.HolyWeights then return R.HolyWeights() end
    local _, class = UnitClass("player")
    local className = class and (class:sub(1, 1) .. class:sub(2):lower()) or ""
    local best, rank
    for _, w in pairs((R.StatWeightSets and R.StatWeightSets() or {})) do
        if w.Class == className and (w.MAX_LEVEL or 0) >= 60 then
            local r = ((w.Spec == spec) and 0 or 2) + ((w.Kind == "Speedrun") and 0 or 1)
            if not rank or r < rank then best, rank = w, r end
        end
    end
    return best
end

local runner = CreateFrame("Frame")
runner:Hide()
local retries = {}

local function step()
    for _ = 1, 15 do
        local c = table.remove(prep.items)
        if not c then
            prep.state = "done"
            if R.PrepChanged then R.PrepChanged() end
            return true
        end
        prep.done = prep.done + 1
        local link = "item:" .. c.id
        local ratio, slot, minLevel, gain, empty = R.WithWeights(prep.weights, R.CompareToWorn, link)
        if ratio == nil and slot == "loading" then
            retries[c.id] = (retries[c.id] or 0) + 1
            if retries[c.id] <= 4 then
                if C_Item and C_Item.RequestLoadItemDataByID then pcall(C_Item.RequestLoadItemDataByID, c.id) end
                table.insert(prep.items, 1, c)
                prep.done = prep.done - 1
            end
        elseif ratio and ratio > 1.0 and (minLevel or 0) <= 60 then
            -- hit against level 60 bosses: full value up to the boss cap, little past it (the plain score counts
            -- every point of hit the same). Base: your hit now, minus what the worn item in that slot gives.
            local W = prep.weights
            local wHit = W and W[R.HIT_KEY]
            if wHit and wHit > 0 and R.HitValue and R.HitNow and R.ItemStats and type(slot) == "number" then
                local function hitOf(l) local t = l and R.ItemStats(l) return t and t[R.HIT_KEY] or 0 end
                local hNew, hOld = hitOf(link), hitOf(GetInventoryItemLink and GetInventoryItemLink("player", slot))
                if hNew ~= hOld then
                    local base = R.HitNow() - hOld
                    local cap = R.BOSS_HIT_CAP
                    local capped = R.HitValue(base + hNew, cap, wHit) - R.HitValue(base + hOld, cap, wHit)
                    gain = (gain or 0) + capped - wHit * (hNew - hOld)
                end
            end
        end
        if ratio and ratio > 1.0 and (minLevel or 0) <= 60 and (gain or 0) > 0 then
            local name, fullLink, _, _, _, _, _, _, _, icon = ((C_Item and C_Item.GetItemInfo) or GetItemInfo)(link)
            prep.results[#prep.results + 1] = { id = c.id, link = fullLink or link, name = name, icon = icon, slot = slot,
                gain = gain or 0, ratio = ratio, empty = empty, source = c.source, minLevel = minLevel or 0, cost = c.cost }
        end
    end
end

R.PrepStep = step          -- (also used by the test harness)
runner:SetScript("OnUpdate", function(self)
    if InCombatLockdown() then return end
    local ok, finished = pcall(step)
    if not ok then
        prep.state, prep.why = "blocked", tostring(finished)
        self:Hide()
    elseif finished then
        self:Hide()
    end
end)

--- start (or restart) building the list
function R.PrepStart()
    prep.weights = weights60()
    if not prep.weights then prep.state, prep.why = "blocked", "no level 60 stat weights for your class" return end
    prep.items = candidates()
    -- the auction house: what the gear scan found, any level up to 60
    local scan = R.GearScan
    for _, r in ipairs(scan and scan.results or {}) do
        if (r.minLevel or 0) <= 60 then prep.items[#prep.items + 1] = { id = r.id, source = "Auction house", cost = r.cost } end
    end
    prep.total, prep.done, prep.results, prep.spec = #prep.items, 0, {}, R.MySpec and R.MySpec()
    wipe(retries)
    prep.state = (#prep.items > 0) and "scanning" or "done"
    if #prep.items == 0 and not journal() then
        prep.why = "install the Dungeon Journal addon for dungeon loot"
    end
    runner:Show()
end

--- the list: per slot, the best few (sorted by how much they add), slots in paper-doll order
function R.PrepPicks()
    local bySlot = {}
    for _, r in ipairs(prep.results) do
        local k = r.slot
        if k == 12 then k = 11 elseif k == 14 then k = 13 end        -- rings and trinkets share a list
        bySlot[k] = bySlot[k] or {}
        table.insert(bySlot[k], r)
    end
    local out = {}
    for _, slot in ipairs({ 1, 2, 3, 15, 5, 9, 10, 6, 7, 8, 11, 13, 16, 17, 18 }) do
        local t = bySlot[slot]
        if t then
            table.sort(t, function(a, b) return a.gain > b.gain end)
            out[#out + 1] = { slot = slot, name = SLOT_NAMES[slot], items = { unpack(t, 1, min(#t, R.PREP_PER_SLOT)) } }
        end
    end
    return out
end

-- rebuild when your spec changes (scores are per spec)
local ev = CreateFrame("Frame")
ev:RegisterEvent("CHARACTER_POINTS_CHANGED")
pcall(ev.RegisterEvent, ev, "PLAYER_TALENT_UPDATE")
ev:RegisterEvent("PLAYER_EQUIPMENT_CHANGED")
ev:SetScript("OnEvent", function()
    if prep.state ~= "idle" then
        C_Timer.After(2, function() if prep.state ~= "idle" then R.PrepStart() end end)
    end
end)
