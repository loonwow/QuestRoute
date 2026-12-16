-- QuestRoute item scoring: how good an item is for you, and whether it beats what you wear.
--
-- Weights: RestedXP's stat weights for your class, spec (the talent tree with the most points) and level
-- (RXP.statWeights; on Forever RestedXP loads the weights but not its own upgrade module). Stats: the game's
-- GetItemStats. An item's score is the sum of stat x weight; it is compared with what you wear in its slot.
local ADDON, R = ...
local floor, max = math.floor, math.max

local function RawStats(l) return ((C_Item and C_Item.GetItemStats) or GetItemStats)(l) end

-- ------------------------------------------------------------------ ratings ---
-- This client stores melee crit and hit on items as ratings (14 for "+1% crit" at your level), while
-- RestedXP's weights are per 1%. So ratings are turned into percents before anything is scored.
-- How many rating points make 1% is learned from the game: your own rating and bonus when you have some,
-- else an item's tooltip ("...critical strike by 1%"), else 14.
local RATING = {
    ITEM_MOD_CRIT_RATING_SHORT = { cr = "CR_CRIT_MELEE", words = { "critical strike by (%d+)%%" } },
    ITEM_MOD_HIT_RATING_SHORT  = { cr = "CR_HIT_MELEE",  words = { "chance to hit by (%d+)%%", "hit by (%d+)%%" } },
}
R.RATING_DEFAULT = 14
local perPct, perPctLevel = {}, nil

local function learnFromTooltip(link, key, value)
    if not (C_TooltipInfo and C_TooltipInfo.GetHyperlink) then return end
    local ok, data = pcall(C_TooltipInfo.GetHyperlink, link)
    if not (ok and data and data.lines) then return end
    for _, line in ipairs(data.lines) do
        local text = line.leftText
        if type(text) == "string" and not (issecretvalue and issecretvalue(text)) then
            for _, pat in ipairs(RATING[key].words) do
                local pct = tonumber(text:lower():match(pat))
                if pct and pct > 0 then perPct[key] = value / pct return end
            end
        end
    end
end

--- rating points per 1% for this stat key (nil if it isn't a rating)
function R.RatingPerPct(key, link, value)
    local r = RATING[key]
    if not r then return nil end
    local L = UnitLevel("player")
    if perPctLevel ~= L then wipe(perPct) perPctLevel = L end
    if perPct[key] then return perPct[key] end
    local cr = _G[r.cr]
    if cr and GetCombatRating and GetCombatRatingBonus then
        local ok, rating = pcall(GetCombatRating, cr)
        local ok2, bonus = pcall(GetCombatRatingBonus, cr)
        if ok and ok2 and type(rating) == "number" and type(bonus) == "number" and rating > 0 and bonus > 0 then
            perPct[key] = rating / bonus
            return perPct[key]
        end
    end
    if link and value then learnFromTooltip(link, key, value) end
    return perPct[key] or R.RATING_DEFAULT
end

-- what +1 spell damage is worth to a melee paladin next to +1 attack power. RestedXP says 0.17 (Classic).
-- Worked out from your own fights (ManaLog, level 44+, hits per second of each ability) and the spell power share
-- each ability gets (Holy Strike 43%, Seal of Command 29%, Consecration 9.5% a tick, Judgement of Command 43%,
-- Hammer of Wrath 29%, Seal of Righteousness 12%, Judgement of Righteousness 50%, Exorcism 43%):
--   +1 spell damage = about 0.076 damage a second; +1 attack power (white hits, Holy Strike, Seal of Command,
--   which are weapon-based) = about 0.053. Ratio ~1.4, before spell misses and Consecration's mana cost: 0.8 here.
R.SPELLDMG_DEFAULT = 0.8

-- From ManaLog's export (abilities: hits a second for each ability) this works out the same ratio as above for
-- you: damage a second from +1 spell damage / from +1 attack power. Spell power share of each ability (Classic and
-- Forever figures); weapon-based hits gain attack power / 14 x weapon speed, and white hits lose some to armor.
local SP_SHARE = { ["Seal of Command"] = 0.29, ["Holy Strike"] = 0.429, ["Judgement of Command"] = 0.429,
    ["Hammer of Wrath"] = 0.35, ["Seal of Righteousness"] = 0.12, ["Exorcism"] = 0.429, ["Consecration"] = 0.095,
    ["Judgement of Righteousness"] = 0.5, ["Holy Shock"] = 0.429 }
local AP_SHARE = { Melee = 0.75, ["Holy Strike"] = 1, ["Seal of Command"] = 0.7 }     -- 0.75: armor takes a quarter off white hits
local SD_CAUTION = 0.6      -- the estimate ignores spell misses, mana cost and uncertain shares: only count this much of it
local sdKey, sdVal
function R.SpellDmgWeight()
    local d = QuestRouteDB
    if d and d.spellDmgW then return d.spellDmgW, "your setting" end
    local ml = QuestRoute_ManaLog
    local ab = ml and ml.formatVersion == 1 and type(ml.abilities) == "table" and ml.abilities
    if not (ab and (tonumber(ml.fightSeconds) or 0) >= 300) then return R.SPELLDMG_DEFAULT, "default" end
    local mh = GetInventoryItemLink and GetInventoryItemLink("player", 16)
    local key = tostring(mh) .. ":" .. tostring(ml.generated)
    if key == sdKey then return sdVal, "ManaLog" end
    local speed = (mh and R.WeaponSpeed and R.WeaponSpeed(mh)) or 3.3
    local sp, ap = 0, 0
    for name, a in pairs(ab) do
        local hps = type(a) == "table" and tonumber(a.hitsPerSec) or 0
        if SP_SHARE[name] then sp = sp + hps * SP_SHARE[name] end
        if AP_SHARE[name] then ap = ap + hps * AP_SHARE[name] * speed / 14 end
    end
    if sp <= 0 or ap <= 0 then return R.SPELLDMG_DEFAULT, "default" end
    local w = math.max(0.2, math.min(1.5, sp / ap * SD_CAUTION))
    sdKey, sdVal = key, w
    return w, "ManaLog"
end
local mySpec                                  -- defined further down (talent points per tree)
local override                                -- weights used instead of yours while R.WithWeights runs
local anyArmor                                -- true while checking for your other spec
local function mySpecKey() return tostring((mySpec())) end

-- ------------------------------------------------------------- weapon speed ---
-- For Ret, Holy Strike and Seal of Command hit for the weapon's damage per swing, so a slower weapon with
-- the same DPS does more damage. The share of your damage that works this way comes from ManaLog
-- (your own logs) when it has it; otherwise 30%. A weapon of speed S then counts as
--   DPS x (1 + share x (S / 3.0 - 1))
-- so a 3.6 two-hander with that share counts as 6% more DPS than its tooltip, a 2.4 one as 6% less.
R.SPEED_REFERENCE = 3.0
R.SPEED_SHARE_DEFAULT = 0.30
local SPEED_SPECS = { Retribution = true }
local speedCache = {}

function R.SpeedShare()
    local spec = mySpec()
    if not (spec and SPEED_SPECS[spec]) then return nil end
    local ml = QuestRoute_ManaLog
    local v = ml and tonumber(ml.speedShare)
    return (v and v > 0.05 and v < 0.9) and v or R.SPEED_SHARE_DEFAULT
end

--- weapon speed from the item's tooltip ("Speed 3.60"), cached
function R.WeaponSpeed(link)
    if speedCache[link] ~= nil then return speedCache[link] or nil end
    local speed = false
    if C_TooltipInfo and C_TooltipInfo.GetHyperlink then
        local ok, data = pcall(C_TooltipInfo.GetHyperlink, link)
        for _, line in ipairs(ok and data and data.lines or {}) do
            for _, text in ipairs({ line.rightText, line.leftText }) do
                if type(text) == "string" and not (issecretvalue and issecretvalue(text)) then
                    local v = tonumber(text:match("^%s*[Ss]peed%s+(%d+[%.,]%d+)") and text:match("(%d+[%.,]%d+)"):gsub(",", ".") or nil)
                    if v and v > 1 and v < 5 then speed = v break end
                end
            end
            if speed then break end
        end
    end
    speedCache[link] = speed
    return speed or nil
end

-- "Reduces chance to be dodged or parried by 1.5%": this client lists it as expertise rating. Read the percent from
-- the tooltip; else assume the Classic rate (each point = 0.25%)
local expCache = {}
local function expertisePct(link, v)
    if expCache[link] ~= nil then return expCache[link] or nil end
    local pct
    if C_TooltipInfo and C_TooltipInfo.GetHyperlink then
        local ok, data = pcall(C_TooltipInfo.GetHyperlink, link)
        if ok and data and data.lines then
            for _, line in ipairs(data.lines) do
                local text = line.leftText
                if type(text) == "string" and not (issecretvalue and issecretvalue(text)) then
                    local t = text:lower()
                    local n = tonumber(t:match("dodged or parried by ([%d%.]+)%%")) or tonumber(t:match("parried or dodged by ([%d%.]+)%%"))
                        or tonumber(t:match("dodged by ([%d%.]+)%%"))
                    if n and n > 0 then pct = n break end
                end
            end
        end
    end
    expCache[link] = pct or false
    return pct or (v * 0.25)
end

local STAT_ALIAS = {
    ITEM_MOD_SPELL_POWER_SHORT = "STAT_SPELLDAMAGE",
    ITEM_MOD_SPELL_DAMAGE_DONE_SHORT = "STAT_SPELLDAMAGE",
    ITEM_MOD_SPELL_DAMAGE_DONE = "STAT_SPELLDAMAGE",
    ITEM_MOD_SPELL_HEALING_DONE_SHORT = "ITEM_MOD_SPELL_HEALING_DONE",
    ITEM_MOD_SPELL_CRIT_RATING_SHORT = "ITEM_MOD_CRIT_SPELL_RATING_SHORT",
    ITEM_MOD_SPELL_HIT_RATING_SHORT = "ITEM_MOD_HIT_SPELL_RATING_SHORT",
    ITEM_MOD_MANA_REGENERATION_SHORT = "ITEM_MOD_POWER_REGEN0_SHORT",     -- mana per 5 sec (the name this client uses)
}
--- an item's stats with melee crit and hit in percent (what the weights expect); cached per link
local normCache = {}
function R.ItemStats(link)
    if not link then return nil end
    local c = normCache[link]
    if c and c.level == UnitLevel("player") and c.spec == mySpecKey() then return c.stats end
    local ok, raw = pcall(RawStats, link)
    if not (ok and raw) then return nil end
    local out = {}
    for k, v in pairs(raw) do
        if type(v) == "number" and RATING[k] then
            local per = R.RatingPerPct(k, link, v)
            -- a stat already given in percent (1-5) is left alone; ratings are many times larger
            out[k] = (v > 6 and per and per > 1) and (v / per) or v
        else
            out[k] = v
        end
    end
    -- this client may name spell stats the modern way (spell power) where RestedXP's weights use the Classic names:
    -- move them to the Classic names so spell damage / healing / spell crit and hit are counted at all
    -- "+N Holy damage" style stats (one school): a paladin's attacks are Holy, so these matter; other schools don't
    local holy
    for k, v in pairs(out) do
        if type(k) == "string" and type(v) == "number" and k ~= "STAT_SPELLDAMAGE_HOLY" and k:find("HOLY", 1, true)
           and not k:find("HEAL", 1, true)
           and (k:find("DAMAGE", 1, true) or k:find("POWER", 1, true) or k:find("SPELL", 1, true)) then
            holy = holy or {}
            holy[k] = v
        end
    end
    for k, v in pairs(holy or {}) do
        out.STAT_SPELLDAMAGE_HOLY = (out.STAT_SPELLDAMAGE_HOLY or 0) + v
        out[k] = nil
    end
    if type(out.ITEM_MOD_EXPERTISE_RATING_SHORT) == "number" then
        out.QR_EXPERTISE = expertisePct(link, out.ITEM_MOD_EXPERTISE_RATING_SHORT)
        out.ITEM_MOD_EXPERTISE_RATING_SHORT = nil
    end
    for from, to in pairs(STAT_ALIAS) do
        local v = out[from]
        if v and out[to] == nil then out[to] = v out[from] = nil end
    end
    -- slow weapons for specs whose attacks hit for weapon damage per swing (Ret: Holy Strike, Seal of Command)
    local dps = out.ITEM_MOD_DAMAGE_PER_SECOND_SHORT
    if dps and R.SpeedShare() then
        local speed = R.WeaponSpeed(link)
        if speed then out.QR_WEAPON_SPEED = dps * R.SpeedShare() * (speed / R.SPEED_REFERENCE - 1) end
    end
    normCache[link] = { stats = out, level = UnitLevel("player"), spec = mySpecKey() }
    return out
end
local GetStats = R.ItemStats
local function GetInfo(l) return ((C_Item and C_Item.GetItemInfo) or GetItemInfo)(l) end

-- ---------------------------------------------------------------- weights ---
local SPECS = {
    WARRIOR = { "Arms", "Fury", "Protection" }, PALADIN = { "Holy", "Protection", "Retribution" },
    HUNTER = { "Beast Mastery", "Marksmanship", "Survival" }, ROGUE = { "Assassination", "Combat", "Subtlety" },
    PRIEST = { "Discipline", "Holy", "Shadow" }, SHAMAN = { "Elemental", "Enhancement", "Restoration" },
    MAGE = { "Arcane", "Fire", "Frost" }, WARLOCK = { "Affliction", "Demonology", "Destruction" },
    DRUID = { "Balance", "Feral Combat", "Restoration" },
}

function mySpec()   -- (declared near the top)
    local _, class = UnitClass("player")
    local names = SPECS[class] or {}
    local best, bestPts = nil, -1
    for tab = 1, (GetNumTalentTabs and GetNumTalentTabs() or 0) do
        local a, b, c = GetTalentTabInfo(tab)
        -- the points spent are the 3rd value on Classic clients, the 5th on newer ones
        local pts = (type(c) == "number" and c) or select(5, GetTalentTabInfo(tab)) or 0
        if type(pts) == "number" and pts > bestPts then best, bestPts = names[tab], pts end
    end
    if bestPts <= 0 then
        best = (class == "PALADIN" and "Retribution") or (class == "WARRIOR" and "Arms") or names[1]   -- leveling default
    end
    return best, class
end

local weightCache, weightKey
-- Melee specs feel armor while questing: RestedXP's weight for it (0.025 per point) is tuned for speed,
-- not for taking hits. For these specs QuestRoute counts armor more and can skip lighter armor types.
local HEAVY_SPECS = { Retribution = true, Protection = true, Arms = true, Fury = true, Enhancement = true }
local function heavySpec()
    local spec = mySpec()
    return spec and HEAVY_SPECS[spec]
end
--- only suggest your heaviest armor type (plate for a level 40+ paladin) in the body slots?
function R.WantsHeavy()
    if override and anyArmor then return false end   -- checking for your other spec: any armor it could wear
    local d = QuestRouteDB or {}
    if override and override.Spec then                 -- scoring for a chosen spec: that spec's armor rule
        return HEAVY_SPECS[override.Spec] and d.heavyOnly ~= false or false
    end
    return heavySpec() and d.heavyOnly ~= false
end
--- how much more armor counts for a melee spec (Settings; 1 = RestedXP's own weight)
function R.ArmorMult()
    local d = QuestRouteDB or {}
    return heavySpec() and (d.armorMult or 3) or 1
end

-- ------------------------------------------------------------------ Holy ---
-- RestedXP has no Holy Paladin weights, only Retribution. These are built from your own healing in ManaLog
-- (471 healing fights, levels 35-45, read on Dec 11), in units of "+1 healing":
--   +1 healing  = heals a minute x the share of +healing each heal gets x what isn't overheal
--   1% crit     = half a heal more on 1% of heals (crits heal 150%), plus Illumination's mana back
--   1 mp5       = 12 mana a minute;  1 Spirit = Spirit regen while casting 70% of the time (Reverence 30%)
--   1 Intellect = 15 mana to your pool (it matters in the fights that drain you) plus a little crit
-- Mana turns into healing at your healing per mana (ManaLog's export when it has it).
R.HOLY = {
    healing_pm = 5952,         -- effective healing a minute
    plus_healing_pm = 5.2,     -- healing a minute from +1 healing (Classic coefficients on your spell mix, 6.6% overheal)
    crit_mana_pm = 14.8,       -- Illumination mana a minute per 1% crit
    spirit_mana_pm = 3.05,     -- mana a minute per Spirit
    heal_per_mana = 2.25,
    dry_share = 0.185,         -- share of fights that took you below 10% mana
    fight_minutes = 0.70,
    int_per_crit = 54,
}
function R.HolyWeights()
    local h = R.HOLY
    local ml = QuestRoute_ManaLog
    local hpm = (ml and tonumber(ml.healPerMana) and ml.healPerMana > 0.5) and ml.healPerMana or h.heal_per_mana
    local unit = h.plus_healing_pm
    local crit = (h.healing_pm * 0.01 * 0.5 + h.crit_mana_pm * hpm) / unit
    local mp5 = 12 * hpm / unit
    local int = (15 * h.dry_share / h.fight_minutes * hpm) / unit + crit / h.int_per_crit
    local per = R.RatingPerPct and R.RatingPerPct("ITEM_MOD_CRIT_RATING_SHORT") or 14
    return {
        Title = "Holy (from your ManaLog healing)", Spec = "Holy", Kind = "Healer", Class = "Paladin",
        ITEM_MOD_SPELL_HEALING_DONE = 1, STAT_SPELLDAMAGE = 1, ITEM_MOD_SPELL_POWER_SHORT = 1,
        ITEM_MOD_CRIT_RATING_SHORT = crit,                 -- in % (converted from rating first)
        ITEM_MOD_CRIT_SPELL_RATING_SHORT = crit / per,     -- left as rating: weight per rating point
        ITEM_MOD_POWER_REGEN0_SHORT = mp5,
        ITEM_MOD_SPIRIT_SHORT = h.spirit_mana_pm * hpm / unit,
        ITEM_MOD_INTELLECT_SHORT = int,
        ITEM_MOD_STAMINA_SHORT = 0.3,                      -- staying alive still matters a little
        RESISTANCE0_NAME = 0.01,
        -- heals can't miss: hit, Strength, Agility, attack power and weapon damage are worth nothing here
    }
end

-- ------------------------------------------------------------ built-in weights ---
-- Used only without RestedXP (it brings its own). QuestRoute's own rough estimates, per class and spec, with the
-- main stat at 1: crit and hit are per 1%, weapon DPS per point, armor per point. They're starting points, not
-- measured; your own stat checks (Stats.lua) and ManaLog data adjust them the same way they adjust RestedXP's.
local function set(class, spec, t, leveling)
    t.Class, t.Spec, t.Kind, t.MIN_LEVEL, t.MAX_LEVEL = class, spec, leveling and "Speedrun" or "Builtin", 1, 60
    t.Title = spec .. " (QuestRoute estimate)"
    return t
end
local function melee(extra)
    local t = { ITEM_MOD_STRENGTH_SHORT = 1, ITEM_MOD_AGILITY_SHORT = 0.6, ITEM_MOD_ATTACK_POWER_SHORT = 0.5,
        ITEM_MOD_CRIT_RATING_SHORT = 12, ITEM_MOD_HIT_RATING_SHORT = 12, ITEM_MOD_DAMAGE_PER_SECOND_SHORT = 3.5,
        ITEM_MOD_STAMINA_SHORT = 0.3, RESISTANCE0_NAME = 0.01 }
    for k, v in pairs(extra or {}) do t[k] = v end
    return t
end
local function agile(extra)
    local t = { ITEM_MOD_AGILITY_SHORT = 1, ITEM_MOD_STRENGTH_SHORT = 0.5, ITEM_MOD_ATTACK_POWER_SHORT = 0.5,
        ITEM_MOD_CRIT_RATING_SHORT = 11, ITEM_MOD_HIT_RATING_SHORT = 12, ITEM_MOD_DAMAGE_PER_SECOND_SHORT = 3,
        ITEM_MOD_STAMINA_SHORT = 0.3, RESISTANCE0_NAME = 0.01 }
    for k, v in pairs(extra or {}) do t[k] = v end
    return t
end
local function caster(extra)
    local t = { ITEM_MOD_SPELL_POWER_SHORT = 1, STAT_SPELLDAMAGE = 1, ITEM_MOD_SPELL_DAMAGE_DONE = 1,
        ITEM_MOD_INTELLECT_SHORT = 0.4, ITEM_MOD_SPIRIT_SHORT = 0.25, ITEM_MOD_POWER_REGEN0_SHORT = 1,
        ITEM_MOD_STAMINA_SHORT = 0.3, RESISTANCE0_NAME = 0.005 }
    for k, v in pairs(extra or {}) do t[k] = v end
    return t
end
local function healer(extra)
    local t = { ITEM_MOD_SPELL_HEALING_DONE = 1, ITEM_MOD_SPELL_POWER_SHORT = 1, STAT_SPELLDAMAGE = 0.3,
        ITEM_MOD_INTELLECT_SHORT = 0.5, ITEM_MOD_SPIRIT_SHORT = 0.4, ITEM_MOD_POWER_REGEN0_SHORT = 1.2,
        ITEM_MOD_STAMINA_SHORT = 0.25, RESISTANCE0_NAME = 0.005 }
    for k, v in pairs(extra or {}) do t[k] = v end
    return t
end
local function tank(extra)
    local t = { ITEM_MOD_STAMINA_SHORT = 1, RESISTANCE0_NAME = 0.05, ITEM_MOD_DEFENSE_SKILL_RATING_SHORT = 1,
        ITEM_MOD_STRENGTH_SHORT = 0.5, ITEM_MOD_AGILITY_SHORT = 0.6, ITEM_MOD_HIT_RATING_SHORT = 6,
        ITEM_MOD_DAMAGE_PER_SECOND_SHORT = 1.5 }
    for k, v in pairs(extra or {}) do t[k] = v end
    return t
end
R.BUILTIN_WEIGHTS = {
    set("Warrior", "Arms", melee(), true), set("Warrior", "Fury", melee()), set("Warrior", "Protection", tank()),
    set("Paladin", "Retribution", melee({ ITEM_MOD_INTELLECT_SHORT = 0.2, ITEM_MOD_POWER_REGEN0_SHORT = 0.5 }), true),
    set("Paladin", "Protection", tank({ ITEM_MOD_INTELLECT_SHORT = 0.2 })),
    set("Shaman", "Enhancement", melee({ ITEM_MOD_INTELLECT_SHORT = 0.25, ITEM_MOD_POWER_REGEN0_SHORT = 0.5 }), true),
    set("Shaman", "Elemental", caster()), set("Shaman", "Restoration", healer()),
    set("Rogue", "Combat", agile(), true), set("Rogue", "Assassination", agile()), set("Rogue", "Subtlety", agile()),
    set("Hunter", "Beast Mastery", agile({ ITEM_MOD_RANGED_ATTACK_POWER_SHORT = 0.45, ITEM_MOD_ATTACK_POWER_SHORT = 0.1,
        ITEM_MOD_STRENGTH_SHORT = 0, ITEM_MOD_INTELLECT_SHORT = 0.3, ITEM_MOD_DAMAGE_PER_SECOND_SHORT = 2.5 }), true),
    set("Hunter", "Marksmanship", agile({ ITEM_MOD_RANGED_ATTACK_POWER_SHORT = 0.45, ITEM_MOD_ATTACK_POWER_SHORT = 0.1,
        ITEM_MOD_STRENGTH_SHORT = 0, ITEM_MOD_INTELLECT_SHORT = 0.3, ITEM_MOD_DAMAGE_PER_SECOND_SHORT = 2.5 })),
    set("Hunter", "Survival", agile({ ITEM_MOD_RANGED_ATTACK_POWER_SHORT = 0.45, ITEM_MOD_ATTACK_POWER_SHORT = 0.1,
        ITEM_MOD_STRENGTH_SHORT = 0, ITEM_MOD_INTELLECT_SHORT = 0.3, ITEM_MOD_DAMAGE_PER_SECOND_SHORT = 2.5 })),
    set("Druid", "Feral Combat", agile({ ITEM_MOD_STRENGTH_SHORT = 0.9, ITEM_MOD_DAMAGE_PER_SECOND_SHORT = 0 }), true),
    set("Druid", "Balance", caster()), set("Druid", "Restoration", healer()),
    set("Mage", "Frost", caster(), true), set("Mage", "Fire", caster()), set("Mage", "Arcane", caster()),
    set("Warlock", "Affliction", caster({ ITEM_MOD_STAMINA_SHORT = 0.5 }), true), set("Warlock", "Demonology", caster({ ITEM_MOD_STAMINA_SHORT = 0.5 })),
    set("Warlock", "Destruction", caster()),
    set("Priest", "Shadow", caster(), true), set("Priest", "Holy", healer()), set("Priest", "Discipline", healer()),
}
--- the weight sets to choose from: RestedXP's when it's loaded, else the built-in estimates
function R.StatWeightSets()
    local W = type(RXP) == "table" and type(RXP.statWeights) == "table" and RXP.statWeights
    if W and next(W) then return W end
    return R.BUILTIN_WEIGHTS
end

-- the other spec's weights, for "would your other spec still want this?" (Bags never sells dual-spec gear)
function R.WithOtherSpec(fn, ...)
    local spec, class = mySpec()
    if class ~= "PALADIN" then return nil end
    local W = R.StatWeightSets()
    local other
    if spec == "Holy" then
        local lvl = UnitLevel("player")
        for _, w in pairs(W or {}) do
            if w.Class == "Paladin" and w.Spec == "Retribution" and w.Kind == "Speedrun"
               and (w.MIN_LEVEL or 0) <= lvl and lvl <= (w.MAX_LEVEL or 60) then other = w end
        end
    else
        other = R.HolyWeights()
    end
    if not other then return nil end
    anyArmor = true
    local ok, a, b, c, d, e = pcall(R.WithWeights, other, fn, ...)
    anyArmor = nil
    if ok then return a, b, c, d, e end
end

--- weights for a spec at a level (RestedXP's, or the Holy set): for gear swap and level 60 lists
function R.SpecWeights(spec, level)
    if spec == "Holy" then return R.HolyWeights() end
    local _, class = UnitClass("player")
    local className = class and (class:sub(1, 1) .. class:sub(2):lower()) or ""
    level = level or UnitLevel("player")
    local best, rank
    for _, w in pairs(R.StatWeightSets()) do
        if w.Class == className and (w.MIN_LEVEL or 0) <= level and level <= (w.MAX_LEVEL or 60) then
            local r = ((w.Spec == spec) and 0 or 2) + ((w.Kind == "Speedrun") and 0 or 1)
            if not rank or r < rank then best, rank = w, r end
        end
    end
    return best
end

--- run fn with these weights instead of yours (and no armor-type limits), then put yours back
function R.WithWeights(w, fn, ...)
    if not w then return nil end
    local before = override
    override = w
    local ok, a, b, c, d, e = pcall(fn, ...)
    override = before
    if ok then return a, b, c, d, e end
end

function R.Weights()
    if override then return override end
    local W = R.StatWeightSets()
    if not W then return nil end
    local lvl = UnitLevel("player")
    local spec, class = mySpec()
    -- measured stat values (Stats.lua) scale RestedXP's weights where this server differs from Classic
    local factors = R.StatFactors and R.StatFactors() or {}
    local sig = ""
    for k, v in pairs(factors) do sig = sig .. k .. format("%.2f", v) end
    local mult = R.ArmorMult()
    local sdw = R.SpellDmgWeight()
    local key = (class or "") .. (spec or "") .. lvl .. sig .. mult .. tostring(R.WantsHeavy()) .. sdw
    if key == weightKey then return weightCache end
    local className = class and (class:sub(1, 1) .. class:sub(2):lower()) or ""
    local best, bestRank
    if class == "PALADIN" and spec == "Holy" then bestRank, best = -1, R.HolyWeights() end
    for name, w in pairs(W) do
        if w.Class == className and (w.MIN_LEVEL or 0) <= lvl and lvl <= (w.MAX_LEVEL or 60) then
            -- prefer your spec, then the speedrun weights (leveling), then anything for your class
            local rank = ((w.Spec == spec) and 0 or 2) + ((w.Kind == "Speedrun") and 0 or 1)
            if not bestRank or rank < bestRank then best, bestRank = w, rank end
        end
    end
    if best then
        -- a copy: RestedXP's own table is never changed
        local copy = {}
        for k, v in pairs(best) do copy[k] = (type(v) == "number" and factors[k]) and v * factors[k] or v end
        if type(copy.RESISTANCE0_NAME) == "number" then copy.RESISTANCE0_NAME = copy.RESISTANCE0_NAME * mult end
        -- the slow-weapon bonus is extra weapon DPS, so it's worth what weapon DPS is
        copy.QR_WEAPON_SPEED = copy.ITEM_MOD_DAMAGE_PER_SECOND_SHORT
        -- less dodging and parrying (face to face): each 1% turns about as many swings into hits as 1% hit does
        copy.QR_EXPERTISE = copy.ITEM_MOD_HIT_RATING_SHORT or copy.ITEM_MOD_HIT_MELEE_RATING_SHORT
        -- a melee paladin: spell damage (and Holy-only spell damage) worth what the setting says
        if class == "PALADIN" and spec ~= "Holy" then
            copy.STAT_SPELLDAMAGE = sdw
            copy.STAT_SPELLDAMAGE_HOLY = sdw
        end
        best = copy
    end
    weightCache, weightKey = best, key
    return best
end

-- ---------------------------------------------------------------- can I use it ---
local WEAPONS = {   -- weapon subclasses each class can use (Classic)
    WARRIOR = { [0] = 1, 1, 2, 3, 4, 5, 6, 7, 8, [10] = 1, [13] = 1, [15] = 1, [16] = 1, [18] = 1 },
    PALADIN = { [0] = 1, 1, [4] = 1, [5] = 1, [6] = 1, [7] = 1, [8] = 1 },
    HUNTER = { [0] = 1, 1, 2, 3, [6] = 1, [7] = 1, [8] = 1, [10] = 1, [13] = 1, [15] = 1, [16] = 1, [18] = 1 },
    ROGUE = { [2] = 1, [3] = 1, [4] = 1, [7] = 1, [13] = 1, [15] = 1, [16] = 1, [18] = 1 },
    PRIEST = { [4] = 1, [10] = 1, [15] = 1, [19] = 1 },
    SHAMAN = { [0] = 1, 1, [4] = 1, [5] = 1, [10] = 1, [13] = 1, [15] = 1 },
    MAGE = { [7] = 1, [10] = 1, [15] = 1, [19] = 1 },
    WARLOCK = { [7] = 1, [10] = 1, [15] = 1, [19] = 1 },
    DRUID = { [4] = 1, [5] = 1, [10] = 1, [13] = 1, [15] = 1 },
}
local ARMOR = {     -- the heaviest armor each class wears: 1 cloth, 2 leather, 3 mail, 4 plate (and at what level)
    WARRIOR = { 3, 4 }, PALADIN = { 3, 4 }, HUNTER = { 2, 3 }, SHAMAN = { 2, 3 },
    ROGUE = { 2, 2 }, DRUID = { 2, 2 }, PRIEST = { 1, 1 }, MAGE = { 1, 1 }, WARLOCK = { 1, 1 },
}
local SHIELD = { WARRIOR = true, PALADIN = true, SHAMAN = true }
local RELIC = { PALADIN = 7, DRUID = 8, SHAMAN = 9 }

function R.CanUse(classID, subClassID, equipLoc)
    local _, class = UnitClass("player")
    if classID == 2 then return WEAPONS[class] and WEAPONS[class][subClassID] ~= nil end
    if classID == 4 then
        if subClassID == 0 then return true end                      -- rings, necks, trinkets, held items
        if subClassID == 6 then return SHIELD[class] or false end
        if subClassID >= 7 and subClassID <= 9 then return RELIC[class] == subClassID end
        if equipLoc == "INVTYPE_CLOAK" then return true end
        local a = ARMOR[class]
        if not a then return true end
        local maxArmor = (UnitLevel("player") >= 40) and a[2] or a[1]
        if subClassID > maxArmor then return false end
        -- a melee spec that wants its heaviest armor (Settings): nothing lighter for body slots
        if R.WantsHeavy() and maxArmor >= 3 then return subClassID == maxArmor end
        return true
    end
    return false
end

-- ------------------------------------------------------------------ scoring ---
local scoreCache = {}
function R.ItemScore(link)
    if not link then return 0 end
    local w = R.Weights()
    if not w then return nil end
    local key = link .. "@" .. (override and ("other:" .. tostring(override.Title)) or (weightKey or ""))
    if scoreCache[key] then return scoreCache[key] end
    local stats = GetStats(link)
    if not stats then return nil end                                -- not in the game's cache yet
    local s = 0
    for stat, v in pairs(stats) do
        local wt = w[stat]
        if type(wt) == "number" and type(v) == "number" then s = s + wt * v
        elseif wt == nil and type(v) == "number" and QuestRouteCharDB then
            -- stat names the weights don't know: kept so they can be checked later
            local u = QuestRouteCharDB.unweighted
            if not u then u = {} QuestRouteCharDB.unweighted = u end
            if not u[stat] then u[stat] = link end
        end
    end
    scoreCache[key] = s
    return s
end

local SLOTS = {
    INVTYPE_HEAD = { 1 }, INVTYPE_NECK = { 2 }, INVTYPE_SHOULDER = { 3 }, INVTYPE_CHEST = { 5 }, INVTYPE_ROBE = { 5 },
    INVTYPE_WAIST = { 6 }, INVTYPE_LEGS = { 7 }, INVTYPE_FEET = { 8 }, INVTYPE_WRIST = { 9 }, INVTYPE_HAND = { 10 },
    INVTYPE_FINGER = { 11, 12 }, INVTYPE_TRINKET = { 13, 14 }, INVTYPE_CLOAK = { 15 },
    INVTYPE_WEAPON = { 16 }, INVTYPE_WEAPONMAINHAND = { 16 }, INVTYPE_2HWEAPON = { 16 },
    INVTYPE_SHIELD = { 17 }, INVTYPE_WEAPONOFFHAND = { 17 }, INVTYPE_HOLDABLE = { 17 },
    INVTYPE_RANGED = { 18 }, INVTYPE_RANGEDRIGHT = { 18 }, INVTYPE_THROWN = { 18 }, INVTYPE_RELIC = { 18 },
}
local DUAL = { WARRIOR = true, ROGUE = true, HUNTER = true }

--- the item in a slot and its score: score is nil while the game hasn't loaded that item's stats yet
--- (right after login), so it can't be mistaken for an empty slot or a worthless item
local function worn(slot)
    local link = GetInventoryItemLink("player", slot)
    if not link then return nil, 0 end
    local s = R.ItemScore(link)
    if not s and C_Item and C_Item.RequestLoadItemDataByID then
        local id = tonumber(link:match("item:(%d+)"))
        if id then pcall(C_Item.RequestLoadItemDataByID, id) end
    end
    return link, s
end

--- how this item compares with what you wear: ratio (new / old; 10 for an empty slot), the slot, and why not.
--- nil, reason when it can't be judged (not cached yet, not wearable, no weights).
function R.CompareToWorn(link)
    local _, _, _, _, minLevel, _, _, _, equipLoc, _, _, classID, subClassID = GetInfo(link)
    if not equipLoc then return nil, "loading" end
    local slots = SLOTS[equipLoc]
    if not slots then return nil, "not gear" end
    if not R.CanUse(classID, subClassID, equipLoc) then return nil, "unusable" end
    local new = R.ItemScore(link)
    if not new then return nil, "loading" end
    local _, class = UnitClass("player")
    local list = slots
    if equipLoc == "INVTYPE_WEAPON" and DUAL[class] then list = { 16, 17 } end
    local bestRatio, bestSlot, bestGain, bestEmpty
    -- with a two-hander in your hands the off hand isn't empty, it's taken: a shield or off-hand item can't be told
    -- apart from a whole weapon swap here, so it is left out (never junk, never a buy)
    local mh = GetInventoryItemLink("player", 16)
    local mhLoc = mh and select(9, GetInfo(mh))
    for _, slot in ipairs(list) do
      if not (slot == 17 and mhLoc == "INVTYPE_2HWEAPON") then
        local wl, old = worn(slot)
        if equipLoc == "INVTYPE_2HWEAPON" then                       -- a two-hander replaces both hands
            local ohl, oh = worn(17)
            if ohl and not oh then return nil, "loading" end
            old = (old or 0) + (oh or 0)
        end
        if wl and not old then return nil, "loading" end              -- what you wear isn't loaded yet: ask again later
        old = old or 0
        local ratio = (not wl) and 10 or (old > 0 and new / old or (new > 0 and 10 or 1))
        if not bestRatio or ratio > bestRatio then bestRatio, bestSlot, bestGain, bestEmpty = ratio, slot, new - old, not wl end
      end
    end
    if not bestRatio then return nil, "two-hander" end
    -- gain: stat score added (what the budget plan maximizes); empty: nothing worn in that slot
    return bestRatio, bestSlot, minLevel, bestGain, bestEmpty
end

R.MySpec = function() return (mySpec()) end

local ev = CreateFrame("Frame")
ev:RegisterEvent("PLAYER_LEVEL_UP")
ev:RegisterEvent("CHARACTER_POINTS_CHANGED")
pcall(ev.RegisterEvent, ev, "PLAYER_TALENT_UPDATE")
ev:SetScript("OnEvent", function() weightKey = nil wipe(scoreCache) end)

-- ------------------------------------------------------------ whole-character view ---
--- your total gear score: every worn item's score added up (shirt and tabard left out)
local totalCache
function R.TotalScore()
    if totalCache then return totalCache end
    local t, complete = 0, true
    for slot = 1, 18 do
        if slot ~= 4 then
            local l, s = worn(slot)
            if l and not s then complete = false end
            t = t + (s or 0)
        end
    end
    if complete then totalCache = t end                  -- don't keep a total missing items still loading
    return t
end
local tev = CreateFrame("Frame")
tev:RegisterEvent("PLAYER_EQUIPMENT_CHANGED")
tev:RegisterEvent("PLAYER_LEVEL_UP")
tev:RegisterEvent("CHARACTER_POINTS_CHANGED")
tev:SetScript("OnEvent", function() totalCache = nil end)

--- what an item would replace and why it scores as it does:
--- returns the worn links (1 or 2 for a two-hander), and lines { name, change, points } sorted by points
function R.ScoreBreakdown(link, slot)
    local w = R.Weights()
    if not (w and link) then return nil end
    local _, _, _, _, _, _, _, _, equipLoc = GetInfo(link)
    local replaced = {}
    local old = {}
    local function addStats(l, sign)
        local st = l and GetStats(l)
        if not st then return end
        for k, v in pairs(st) do if type(v) == "number" then old[k] = (old[k] or 0) + sign * v end end
    end
    addStats(link, 1)
    if slot then
        local wl = GetInventoryItemLink("player", slot)
        if wl then replaced[#replaced + 1] = wl addStats(wl, -1) end
        if equipLoc == "INVTYPE_2HWEAPON" and slot ~= 17 then
            local oh = GetInventoryItemLink("player", 17)
            if oh then replaced[#replaced + 1] = oh addStats(oh, -1) end
        end
    end
    local lines = {}
    for k, diff in pairs(old) do
        local wt = type(w[k]) == "number" and w[k] or 0
        if math.abs(diff) > 0.001 then
            local name = _G[k]
            if type(name) ~= "string" or name:find("%%") then name = (k:gsub("^ITEM_MOD_", ""):gsub("_SHORT$", ""):gsub("_", " "):lower()) end
            if RATING[k] then name = "% " .. (k:find("CRIT") and "crit" or "hit") end
            if k == "QR_WEAPON_SPEED" then name = "DPS from weapon speed (Holy Strike, Seal of Command)" end
            if k == "QR_EXPERTISE" then name = "Less dodged and parried (%)" end
            -- the game can list one stat under two names (e.g. arcane resistance): show it once
            local dup = false
            for _, l in ipairs(lines) do
                if l[1]:lower() == name:lower() then dup = true if math.abs(diff * wt) > math.abs(l[3]) then l[3] = diff * wt end break end
            end
            if not dup then lines[#lines + 1] = { name, diff, diff * wt } end
        end
    end
    table.sort(lines, function(a, b) return math.abs(a[3]) > math.abs(b[3]) end)
    return replaced, lines
end
