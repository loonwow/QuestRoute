-- Whole-character gear value.
-- Most stats are worth the same per point no matter how much you have, so an item's value is just
-- its stats times RestedXP's weights. Hit is different: it only stops misses, so once you never miss
-- (the hit cap) more hit is worth almost nothing, and losing hit below the cap hurts at full weight.
-- This file scores sets of swaps together, so "lose 2% hit on the chest, get it back on the gloves"
-- comes out right.
local ADDON, R = ...
local format, floor, min, max, abs = string.format, math.floor, math.min, math.max, math.abs

local HIT = "ITEM_MOD_HIT_RATING_SHORT"     -- in percent once R.ItemStats has converted the rating
R.HIT_KEY = HIT
R.OVERCAP_VALUE = 0.1                       -- hit past the cap keeps 10% of its weight (higher-level mobs, bad luck)
R.MIN_SWINGS = 300                          -- swings needed before your own miss rate is trusted

local function GetStats(l) return R.ItemStats(l) end    -- crit and hit in percent (Score.lua)
local function GetInfo(l) return ((C_Item and C_Item.GetItemInfo) or GetItemInfo)(l) end

local function stats(link)
    if not link then return nil end
    local ok, t = pcall(GetStats, link)
    return ok and t or nil
end

--- your hit chance from gear right now (the game's own number when it has one)
function R.HitNow()
    -- what the character sheet shows: hit from talents and effects (GetHitModifier) plus hit from gear's hit
    -- rating (this client has ratings; the gear part isn't in GetHitModifier)
    if GetHitModifier then
        local ok, v = pcall(GetHitModifier)
        if ok and type(v) == "number" and not (issecretvalue and issecretvalue(v)) then
            if GetCombatRatingBonus then
                local okR, r = pcall(GetCombatRatingBonus, _G.CR_HIT_MELEE or 6)
                if okR and type(r) == "number" and not (issecretvalue and issecretvalue(r)) then v = v + r end
            end
            return v
        end
    end
    local h = 0
    for slot = 1, 18 do
        local s = stats(GetInventoryItemLink("player", slot))
        if s and s[HIT] then h = h + s[HIT] end
    end
    return h
end

-- ----------------------------------------------------------------- weapon skill ---
-- Classic: your miss chance depends on the mob's defense (5 x its level) minus your weapon skill.
-- A weapon you haven't trained (say a new sword type) misses far more until the skill catches up,
-- and that is temporary, so gear decisions use the hit you'd need with the skill trained.
local SKILL_NAME = { [0] = "Axes", [1] = "Two-Handed Axes", [2] = "Bows", [3] = "Guns", [4] = "Maces",
    [5] = "Two-Handed Maces", [6] = "Polearms", [7] = "Swords", [8] = "Two-Handed Swords", [10] = "Staves",
    [13] = "Fist Weapons", [15] = "Daggers", [16] = "Thrown", [18] = "Crossbows", [19] = "Wands" }

--- main-hand weapon skill: rank, max, skill name, main-hand item id (nil when the game doesn't say)
function R.WeaponSkill()
    local id = GetInventoryItemID and GetInventoryItemID("player", 16)
    local name = "Unarmed"
    if id then
        local info = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant
        local ok, _, _, _, _, _, classID, subID = pcall(info, id)
        if ok and classID == 2 and SKILL_NAME[subID] then name = SKILL_NAME[subID] end
    end
    if not (GetNumSkillLines and GetSkillLineInfo) then return nil, nil, name, id end
    for i = 1, GetNumSkillLines() do
        local ok, sName, isHeader, _, rank, temp, mod, maxRank = pcall(GetSkillLineInfo, i)
        if ok and not isHeader and sName == name then
            return (rank or 0) + (temp or 0) + (mod or 0), maxRank, name, id
        end
    end
    return nil, nil, name, id
end

--- miss chance against a mob `above` levels over you, for a given weapon skill (Classic numbers)
function R.MissChance(skill, above)
    local diff = 5 * (UnitLevel("player") + (above or 0)) - skill
    if diff > 10 then return 7 + (diff - 10) * 0.4, true end        -- and 1% of your hit stops counting
    return 5 + max(0, diff) * 0.1, false
end

--- the hit you need to stop missing questing mobs (1 level above you on average), with your weapon skill trained.
--- From your own recent swings (ManaLog) when you have enough with this weapon at full skill; else Classic's numbers.
function R.HitCap()
    local L = UnitLevel("player")
    local skill, maxSkill, _, mh = R.WeaponSkill()
    local trained = (skill and maxSkill) and skill >= maxSkill
    local m = QuestRoute_ManaLog and QuestRoute_ManaLog.melee
    local w = m and m.level == L and mh and m[mh]
    if w and trained then
        local sw, missed = 0, 0
        for d = 0, 1 do
            local r = w[d]
            if r and r[2] then sw = sw + r[2] missed = missed + r[2] * r[1] / 100 end
        end
        if sw >= R.MIN_SWINGS then
            local observed = missed / sw * 100
            return max(4, min(12, observed + R.HitNow())), format("your recent swings: %.1f%% missed in %d", observed, sw)
        end
    end
    local miss = R.MissChance(5 * L, 1)
    return miss, "Classic: mobs 1 level above you, weapon skill trained"
end

--- a note when your weapon skill is low: how much more you miss than you will once it's trained
function R.SkillAdvice()
    local skill, maxSkill, name = R.WeaponSkill()
    if not (skill and maxSkill) or skill >= maxSkill - 4 then return nil end
    local now = R.MissChance(skill, 1)
    local trained = R.MissChance(maxSkill, 1)
    return format("%s skill %d/%d: you miss about %.0f%% more than you will once it's trained", name, skill, maxSkill, now - trained),
        skill, maxSkill, name, now, trained
end

local function hitValue(h, cap, w)
    return w * (min(h, cap) + R.OVERCAP_VALUE * max(0, h - cap))
end
R.HitValue = hitValue

--- what wearing `link` in `slot` changes: linear value (everything but hit), hit change, and the stat differences
function R.SwapDelta(link, slot)
    local w = R.Weights()
    if not w then return nil end
    local diff = {}
    local new = stats(link)
    if not new then return nil end
    for k, v in pairs(new) do if type(v) == "number" then diff[k] = v end end
    local function sub(l)
        local s = stats(l)
        if s then for k, v in pairs(s) do if type(v) == "number" then diff[k] = (diff[k] or 0) - v end end end
    end
    if slot then
        sub(GetInventoryItemLink("player", slot))
        local _, _, _, _, _, _, _, _, equipLoc = GetInfo(link)
        if equipLoc == "INVTYPE_2HWEAPON" and slot ~= 17 then sub(GetInventoryItemLink("player", 17)) end
    end
    local lin = 0
    for k, v in pairs(diff) do
        if k ~= HIT and type(w[k]) == "number" then lin = lin + w[k] * v end
    end
    return lin, diff[HIT] or 0, diff
end

--- value of a whole set of swaps: { {lin=, dh=}, ... } -> value added, hit after
function R.SetValue(list, h0, cap, wHit)
    local lin, dh = 0, 0
    for _, o in ipairs(list) do lin, dh = lin + o.lin, dh + o.dh end
    return lin + hitValue(h0 + dh, cap, wHit) - hitValue(h0, cap, wHit), h0 + dh
end

-- --------------------------------------------------------------------------- planning ---
-- Pick at most one option per slot, total cost within the budget, maximizing
--   (sum of linear values) + hitValue(your hit + sum of hit changes).
-- Exact dynamic programme over (gold, total hit change). Hit changes are whole percents on Classic items,
-- so the second dimension stays small.
local MAX_BUCKETS = 250

local function planSet(bySlot, budget, roundUp)
    local w = R.Weights()
    if not w then return {}, 0 end
    local wHit = type(w[HIT]) == "number" and w[HIT] or 0
    local h0, cap = R.HitNow(), R.HitCap()
    -- gold in buckets: costs rounded down first (exact fits like 10g + 8g = 18g stay possible),
    -- and if that overspends, planned again rounding up
    local unit = max(100, budget / MAX_BUCKETS)
    local B = floor(budget / unit + 1e-9)
    -- options per slot, summarized
    local slots, lo, hi = {}, 0, 0
    for key, list in pairs(bySlot) do
        local opts, mn, mx = {}, 0, 0
        for _, r in ipairs(list) do
            if r.lin == nil then
                local lin, dh = R.SwapDelta(r.link, r.slot)
                r.lin, r.dh = lin or r.gain or 0, floor((dh or 0) + 0.5)
            end
            local c = roundUp and math.ceil(r.cost / unit - 1e-9) or floor(r.cost / unit + 1e-9)
            if c <= B and r.cost <= budget then
                opts[#opts + 1] = { r = r, c = c }
                mn, mx = min(mn, r.dh), max(mx, r.dh)
            end
        end
        if #opts > 0 then slots[#slots + 1] = { key = key, opts = opts } lo, hi = lo + mn, hi + mx end
    end
    local H = hi - lo + 1
    local NEG = -1e18
    local best = {}
    for b = 0, B do for h = 0, H - 1 do best[b * H + h] = (h == -lo) and 0 or NEG end end
    local choice = {}
    for i, sl in ipairs(slots) do
        local nb, pick = {}, {}
        for idx = 0, (B + 1) * H - 1 do nb[idx], pick[idx] = best[idx], 0 end
        for j, o in ipairs(sl.opts) do
            local c, dh, lin = o.c, o.r.dh, o.r.lin
            for b = c, B do
                local from, to = (b - c) * H, b * H
                for h = max(0, -dh), min(H - 1, H - 1 - dh) do
                    local v = best[from + h]
                    if v > NEG then
                        v = v + lin
                        if v > nb[to + h + dh] then nb[to + h + dh], pick[to + h + dh] = v, j end
                    end
                end
            end
        end
        best, choice[i] = nb, pick
    end
    -- best end state, counting what the hit change is worth
    local bestV, bestH = NEG, -lo
    for h = 0, H - 1 do
        local v = best[B * H + h]
        if v > NEG then
            v = v + hitValue(h0 + h + lo, cap, wHit) - hitValue(h0, cap, wHit)
            if v > bestV + 1e-9 then bestV, bestH = v, h end
        end
    end
    local plan, b, h = {}, B, bestH
    for i = #slots, 1, -1 do
        local j = choice[i][b * H + h]
        if j and j > 0 then
            local o = slots[i].opts[j]
            plan[slots[i].key] = o.r
            b, h = b - o.c, h - o.r.dh
        end
    end
    return plan, max(0, bestV)
end

function R.PlanSet(bySlot, budget)
    local plan, v = planSet(bySlot, budget, false)
    local spent = 0
    for _, r in pairs(plan) do spent = spent + r.cost end
    if spent > budget then plan, v = planSet(bySlot, budget, true) end
    return plan, v
end

--- how much one item adds on top of (or instead of its slot in) a plan, hit cap included
function R.ValueInPlan(plan, key, r)
    local w = R.Weights()
    local wHit = w and type(w[HIT]) == "number" and w[HIT] or 0
    local h0, cap = R.HitNow(), R.HitCap()
    local with, without = {}, {}
    for k, p in pairs(plan) do
        if k ~= key then with[#with + 1] = p without[#without + 1] = p end
    end
    if r.lin == nil then
        local lin, dh = R.SwapDelta(r.link, r.slot)
        r.lin, r.dh = lin or r.gain or 0, floor((dh or 0) + 0.5)
    end
    with[#with + 1] = r
    local v1, hitAfter = R.SetValue(with, h0, cap, wHit)
    local v0 = R.SetValue(without, h0, cap, wHit)
    return v1 - v0, hitAfter
end

--- the hit you'd have with every item in the plan worn
function R.PlanHit(plan)
    local h = R.HitNow()
    for _, r in pairs(plan) do h = h + (r.dh or 0) end
    return h
end

local ev = CreateFrame("Frame")
ev:RegisterEvent("PLAYER_EQUIPMENT_CHANGED")
ev:SetScript("OnEvent", function()
    -- worn gear changed: every item's swap value changes too
    R.gearEpoch = (R.gearEpoch or 0) + 1
    if R.GearScan and R.GearScan.results then for _, r in ipairs(R.GearScan.results) do r.lin, r.dh = nil, nil end end
end)
