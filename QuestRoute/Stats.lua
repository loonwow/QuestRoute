-- QuestRoute stat values: what one point of a stat is really worth on this server, measured in game.
--
-- RestedXP's weights assume Classic's conversions (15 mana per Intellect, 10 health per Stamina, 2 attack power per
-- Strength for most melee). Forever may differ, so the real values are worked out here (best source first):
--   * from your combat logs, through ManaLog's export, when its many comparisons agree closely;
--   * from the game itself where it tells addons (crit per Agility, spell crit per Intellect);
--   * from your own changes: whenever a stat changes out of combat (new gear, a buff), the change in mana divided by
--     the change in Intellect is what one Intellect is worth - the same for health, attack power and crit. The median
--     of many changes is kept, so an item that also adds other stats doesn't throw it off.
-- Note: in Classic the first 20 Intellect / Stamina give only 1 mana / health each; what matters for gear is the next
-- point, which is what is measured here. (Total mana from Intellect / total Intellect comes out lower: e.g. 12.8.)
local ADDON, R = ...
local floor, abs = math.floor, math.abs

local CLASSIC = { manaPerInt = 15, hpPerSta = 10 }
local AP_PER_STR = { WARRIOR = 2, PALADIN = 2, SHAMAN = 2, DRUID = 2 }    -- others: 1

local function db()
    QuestRouteCharDB = QuestRouteCharDB or {}
    local s = QuestRouteCharDB.stats
    if not s then s = { samples = {} } QuestRouteCharDB.stats = s end
    return s
end

local function median(t)
    if not t or #t == 0 then return nil end
    local c = {}
    for i, v in ipairs(t) do c[i] = v end
    table.sort(c)
    return c[floor((#c + 1) / 2)]
end

local function stat(i) local _, eff = UnitStat("player", i) return eff or 0 end
local function snapshot()
    local base, pos, neg = UnitAttackPower("player")
    return {
        str = stat(1), agi = stat(2), sta = stat(3), int = stat(4), spi = stat(5),
        mana = UnitPowerMax("player", 0) or 0, hp = UnitHealthMax("player") or 0,
        ap = (base or 0) + (pos or 0) + (neg or 0), crit = GetCritChance and GetCritChance() or 0,
        lvl = UnitLevel("player"),
    }
end

local last
local function push(key, v)
    local s = db().samples
    s[key] = s[key] or {}
    table.insert(s[key], v)
    while #s[key] > 40 do table.remove(s[key], 1) end
end

local function measure()
    if InCombatLockdown() then return end
    local now = snapshot()
    -- skip anything that can be secret to addons on this client
    for _, v in pairs(now) do if issecretvalue and issecretvalue(v) then return end end
    local p = last
    last = now
    if not p or p.lvl ~= now.lvl then return end              -- a level-up changes everything at once
    local d = {}
    for k, v in pairs(now) do d[k] = v - (p[k] or 0) end
    if abs(d.int) >= 2 and d.mana ~= 0 then push("manaPerInt", d.mana / d.int) end
    if abs(d.sta) >= 2 and d.hp ~= 0 then push("hpPerSta", d.hp / d.sta) end
    if abs(d.str) >= 2 and d.agi == 0 then push("apPerStr", d.ap / d.str) end
    if abs(d.agi) >= 2 and d.str == 0 and d.crit ~= 0 then push("critPerAgi", d.crit / d.agi) end
end

--- the conversions in use: value, where it came from ("game", "measured", "Classic"), and how many changes back it
function R.StatValues()
    local s = db().samples
    local _, class = UnitClass("player")
    local out = {}
    local ml = QuestRoute_ManaLog and QuestRoute_ManaLog.stats or {}
    local function put(key, classic)
        local m = median(s[key])
        local h = ml[key]          -- { value, comparisons, low, high } from your combat logs (ManaLog)
        if m and #s[key] >= 5 then out[key] = { m, "measured", #s[key] }
        elseif h and h[2] >= 10 and h[3] and h[4] and (h[4] - h[3]) <= 0.15 * h[1] then
            out[key] = { h[1], "ManaLog", h[2] }                        -- only when your logs agree with themselves
        elseif m and #s[key] >= 3 then out[key] = { m, "measured", #s[key] }
        elseif classic then
            out[key] = { classic, "Classic", s[key] and #s[key] or 0 }
            if h then out[key].note = format("ManaLog: %.1f, but uncertain (%.1f to %.1f)", h[1], h[3] or 0, h[4] or 0) end
        end
    end
    put("manaPerInt", CLASSIC.manaPerInt)
    put("hpPerSta", CLASSIC.hpPerSta)
    put("apPerStr", AP_PER_STR[class] or 1)
    put("critPerAgi", nil)
    if GetCritChanceFromAgility then
        local ok, v = pcall(GetCritChanceFromAgility, "player")
        local agi = stat(2)
        if ok and type(v) == "number" and v > 0 and agi > 0 then out.critPerAgi = { v / agi, "game", 0 } end
    end
    if GetSpellCritChanceFromIntellect then
        local ok, v = pcall(GetSpellCritChanceFromIntellect, "player")
        local int = stat(4)
        if ok and type(v) == "number" and v > 0 and int > 0 then out.spellCritPerInt = { v / int, "game", 0 } end
    end
    return out
end

--- how far a stat's weight should be scaled from RestedXP's (which assume Classic's conversions)
function R.StatFactors()
    local v = R.StatValues()
    local _, class = UnitClass("player")
    local f = {}
    local function ratio(key, classic)
        local e = v[key]
        if e and e[2] ~= "Classic" and classic and classic > 0 then
            local r = e[1] / classic
            if r > 0.5 and r < 2 and math.abs(r - 1) >= 0.02 then return r end   -- a sane range; ignore tiny gaps
        end
    end
    f.ITEM_MOD_INTELLECT_SHORT = ratio("manaPerInt", CLASSIC.manaPerInt)
    f.ITEM_MOD_STAMINA_SHORT = ratio("hpPerSta", CLASSIC.hpPerSta)
    f.ITEM_MOD_STRENGTH_SHORT = ratio("apPerStr", AP_PER_STR[class] or 1)
    return f
end

local ev = CreateFrame("Frame")
ev:RegisterEvent("PLAYER_EQUIPMENT_CHANGED")
ev:RegisterEvent("PLAYER_ENTERING_WORLD")
ev:RegisterUnitEvent("UNIT_AURA", "player")
ev:RegisterEvent("PLAYER_REGEN_ENABLED")
local pending
ev:SetScript("OnEvent", function(_, event)
    if event == "PLAYER_REGEN_ENABLED" then last = nil end          -- combat may have changed things unseen
    if pending then return end
    pending = true
    C_Timer.After(1, function() pending = false pcall(measure) end)  -- let the stats settle first
end)

--- /qroute stats: the report
function R.StatReport(say)
    local v = R.StatValues()
    local names = { manaPerInt = "Mana per Intellect", hpPerSta = "Health per Stamina", apPerStr = "Attack power per Strength",
                    critPerAgi = "Crit % per Agility", spellCritPerInt = "Spell crit % per Intellect" }
    for _, k in ipairs({ "manaPerInt", "hpPerSta", "apPerStr", "critPerAgi", "spellCritPerInt" }) do
        local e = v[k]
        if e then
            local val = (k == "critPerAgi" or k == "spellCritPerInt") and format("%.4f (1%% per %.1f)", e[1], 1 / e[1])
                        or format("%.2f", e[1])
            say(format("%s: %s  [%s%s]%s", names[k], val, e[2],
                (e[2] == "measured" and format(", %d changes", e[3])) or (e[2] == "ManaLog" and format(", %d comparisons", e[3])) or "",
                e.note and ("  " .. e.note) or ""))
        else
            say(names[k] .. ": not measured yet")
        end
    end
    local f = R.StatFactors()
    local any = false
    for stat, r in pairs(f) do
        any = true
        say(format("  %s weight adjusted x%.2f to match", _G[stat] or stat, r))
    end
    if not any then say("Weights: RestedXP's as they are (nothing measured differs yet). Swap gear out of combat to measure.") end
    local w = R.Weights and R.Weights()
    if w then say("Weight set: " .. (w.Title or "?") .. " - " .. (w.Spec or "?")) end
end
