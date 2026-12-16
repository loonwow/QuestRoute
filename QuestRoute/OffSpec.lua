-- Cheap upgrades for your other spec (Holy while you level as Ret): auction house items that beat the best gear you
-- own for that spec, planned on a small budget of their own. Scored with that spec's weights, against your best
-- owned set for it (worn, bags, bank). Background, out of combat, a few items a frame. Reads only.
local ADDON, R = ...
local format, floor, max = string.format, math.floor, math.max
local function ItemInfo(i) return ((C_Item and C_Item.GetItemInfo) or GetItemInfo)(i) end

R.OFFSPEC_PER_FRAME = 20
R.OFFSPEC_MIN = 1.03
local SLOT_FOR = {
    INVTYPE_HEAD = { 1 }, INVTYPE_NECK = { 2 }, INVTYPE_SHOULDER = { 3 }, INVTYPE_CHEST = { 5 }, INVTYPE_ROBE = { 5 },
    INVTYPE_WAIST = { 6 }, INVTYPE_LEGS = { 7 }, INVTYPE_FEET = { 8 }, INVTYPE_WRIST = { 9 }, INVTYPE_HAND = { 10 },
    INVTYPE_FINGER = { 11, 12 }, INVTYPE_TRINKET = { 13, 14 }, INVTYPE_CLOAK = { 15 },
    INVTYPE_WEAPON = { 16 }, INVTYPE_2HWEAPON = { 16 }, INVTYPE_WEAPONMAINHAND = { 16 }, INVTYPE_WEAPONOFFHAND = { 17 },
    INVTYPE_SHIELD = { 17 }, INVTYPE_HOLDABLE = { 17 }, INVTYPE_RELIC = { 18 },
}

local off = { state = "idle", results = {}, done = 0, total = 0 }
R.OffSpecScan = off
local queue, base, weights = {}, {}, nil

--- the budget for these, in copper (setting "offspecBudget", gold; default 5)
function R.OffSpecBudget() return ((QuestRouteDB and QuestRouteDB.offspecBudget) or 5) * 10000 end

local function step()
    local lvl = UnitLevel("player")
    for _ = 1, R.OFFSPEC_PER_FRAME do
        local id = table.remove(queue)
        if not id then break end
        off.done = off.done + 1
        local name, link, quality, _, minLevel, _, _, _, equipLoc, icon, _, classID, subClassID, bind
        -- only items worth a lookup (listed now, wearable, in range): the same cheap test the gear scan uses
        if not R.GearWorthLoading or R.GearWorthLoading(id, lvl) then
            name, link, quality, _, minLevel, _, _, _, equipLoc, icon, _, classID, subClassID, bind = ItemInfo(id)
        end
        local slots = name and SLOT_FOR[equipLoc]
        if slots and (quality or 0) >= 2 and bind ~= 1 and (minLevel or 0) <= lvl
           and R.WithWeights(weights, R.CanUse, classID, subClassID, equipLoc) then
            local cost = R.GearPrice(id)
            if cost and cost <= R.OffSpecBudget() then
                local score = R.WithWeights(weights, R.ItemScore, link)
                if score then
                    -- against the weaker of its slots (rings, trinkets)
                    local slot, b = nil, math.huge
                    for _, sl in ipairs(slots) do if (base[sl] or 0) < b then slot, b = sl, base[sl] or 0 end end
                    local gain = score - b
                    if gain > 0 and (b <= 0 or score / b >= R.OFFSPEC_MIN) then
                        off.results[#off.results + 1] = { id = id, link = link, icon = icon, slot = slot, gain = gain,
                            cost = cost, equipLoc = equipLoc, minLevel = minLevel or 0, empty = b <= 0 }
                    end
                end
            end
        end
    end
    if #queue == 0 then
        off.state, off.at = "done", GetTime()
        if R.GearChanged then R.GearChanged() end
        return true
    end
end

local runner = CreateFrame("Frame")
runner:Hide()
runner:SetScript("OnUpdate", function(self)
    if InCombatLockdown() then return end
    local ok, finished = pcall(step)
    if not ok then self:Hide() off.state, off.why = "blocked", tostring(finished) return end
    if finished then self:Hide() end
end)

function R.OffSpecStart()
    local spec = R.OtherSpec and R.OtherSpec()
    if not spec then off.state, off.why = "blocked", "no other spec" return false end
    if not (R.HasPrices and R.HasPrices() and R.GEAR_IDS) then off.state, off.why = "blocked", "needs auction prices (TradeSkillMaster or Auctionator)" return false end
    local set, w = R.BestOwnedSet(spec)
    if not set then off.state, off.why = "blocked", "no weights for " .. spec return false end
    weights = w
    wipe(base)
    for slot, o in pairs(set) do base[slot] = o.score or 0 end
    -- a two-hander in the set fills the off hand too
    if set[16] and set[16].equipLoc == "INVTYPE_2HWEAPON" then base[17] = math.huge end
    wipe(queue)
    for i = 1, #R.GEAR_IDS do queue[i] = R.GEAR_IDS[i] end
    off.results, off.done, off.total, off.state, off.spec, off.level = {}, 0, #queue, "scanning", spec, UnitLevel("player")
    runner:Show()
    return true
end

--- the plan: { picks (best gain for the gold, one per slot), spent, budget }
function R.OffSpecPicks()
    if off.state ~= "done" then return {}, 0, R.OffSpecBudget() end
    local bySlot = {}
    for _, r in ipairs(off.results) do
        local k = tostring(r.slot)
        bySlot[k] = bySlot[k] or {}
        table.insert(bySlot[k], r)
    end
    for k, t in pairs(bySlot) do
        table.sort(t, function(a, b) return a.gain > b.gain end)
        while #t > 8 do table.remove(t) end
    end
    local plan = R.GearKnapsack(bySlot, R.OffSpecBudget())
    local picks, spent = {}, 0
    for _, r in pairs(plan) do picks[#picks + 1] = r spent = spent + r.cost end
    table.sort(picks, function(a, b) return a.gain > b.gain end)
    return picks, spent, R.OffSpecBudget()
end

-- start again after a level, a respec or a bank visit
local ev = CreateFrame("Frame")
for _, e in ipairs({ "PLAYER_LEVEL_UP", "BANKFRAME_CLOSED", "ACTIVE_TALENT_GROUP_CHANGED" }) do pcall(ev.RegisterEvent, ev, e) end
ev:SetScript("OnEvent", function() if off.state ~= "idle" then off.state = "idle" end end)
