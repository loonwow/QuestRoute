-- Gear snapshots for ManaLog: the numbers the combat log doesn't hold (spell power, healing bonus, attack power).
-- Saved in the account-wide variable QuestRoute_Gear (format: QUESTROUTE_GEAR_SNAPSHOTS.md in the ManaLog folder).
-- A snapshot is taken at login/reload and at the start of each fight, and only saved when a number changed.
-- No timers, no polling: two events, a handful of reads each. The addon only writes its own saved variable.
local ADDON, R = ...
local format = string.format

local KEEP = 400
local last                                      -- the newest snapshot (to see what changed)

local function num(v)
    if type(v) ~= "number" then return nil end
    if issecretvalue and issecretvalue(v) then return nil end
    return v
end

local function read()
    local sp = num(GetSpellBonusDamage and GetSpellBonusDamage(2))
    local heal = num(GetSpellBonusHealing and GetSpellBonusHealing())
    local base, pos, neg
    if UnitAttackPower then base, pos, neg = UnitAttackPower("player") end
    base, pos, neg = num(base), num(pos), num(neg)
    if not (sp and heal and base) then return nil end
    return {
        t = time(),
        level = UnitLevel("player"),
        sp = math.floor(sp + 0.5),
        heal = heal,
        ap = base + (pos or 0) + (neg or 0),
        mh = GetInventoryItemID and GetInventoryItemID("player", 16) or nil,
    }
end

local function same(a, b)
    return a and b and a.level == b.level and a.sp == b.sp and a.heal == b.heal and a.ap == b.ap and a.mh == b.mh
end

local function snap()
    if type(QuestRoute_Gear) ~= "table" then QuestRoute_Gear = {} end
    local g = QuestRoute_Gear
    g.formatVersion = 1
    if type(g.snaps) ~= "table" then g.snaps = {} end
    local ok, s = pcall(read)
    if not (ok and s) then return end
    last = last or g.snaps[#g.snaps]
    if same(s, last) then return end
    g.snaps[#g.snaps + 1] = s
    last = s
    while #g.snaps > KEEP do table.remove(g.snaps, 1) end
end
R.GearSnapshot = snap

local ev = CreateFrame("Frame")
ev:RegisterEvent("PLAYER_ENTERING_WORLD")
ev:RegisterEvent("PLAYER_REGEN_DISABLED")
ev:SetScript("OnEvent", function(_, event)
    if event == "PLAYER_ENTERING_WORLD" then
        C_Timer.After(3, snap)                  -- once stats and gear have settled after loading in
    else
        snap()
    end
end)

-- ------------------------------------------------------------- inspected players ---
-- When you (or another addon, like Details!) inspect a player, their class, level, talents and equipped items are
-- saved in QuestRoute_Gear.inspected[name] = { t, class, level, gear = { [slot] = "item:..." }, talents = { { treeID,
-- nodeID, "Talent name", rank, maxRank } } (only talents with points), loadout = "<talent export string>" }.
-- (On a client with the classic talent functions: tabs = { { name, points } } and talents use tab/index instead.)
-- This client keeps an inspected player's talents as "traits" (what its View Talents window shows), read once the
-- inspect is done. It never starts an inspect itself: it only reads what the game already sent. Kept to the 200
-- most recent players; all of it stays on this computer.
local INSPECT_KEEP = 200
local auto = { pending = nil, unit = nil, at = 0 }   -- the auto-inspect we asked for (below)
local function unitForGUID(guid)
    local list = { "target", "mouseover", "focus" }
    if auto.pending == guid and auto.unit then table.insert(list, 1, auto.unit) end
    for i = 1, 4 do list[#list + 1] = "party" .. i end
    for i = 1, 40 do list[#list + 1] = "raid" .. i end
    for i = 1, 40 do list[#list + 1] = "nameplate" .. i end
    for _, u in ipairs(list) do
        local g = UnitGUID(u)
        if g and not (issecretvalue and issecretvalue(g)) and g == guid then return u end
    end
end
local function note(why) if R.Journal then pcall(R.Journal, "inspect", { why }) end end
local function readInspect(guid)
    if not guid then return note("no player id from the game") end
    if issecretvalue and issecretvalue(guid) then return note("player id hidden by the game") end
    local u = unitForGUID(guid)
    if not u then
        -- (another addon's inspect, or a player who moved off: noted at most once a minute)
        R.inspectMissAt = R.inspectMissAt or 0
        if GetTime() - R.inspectMissAt > 60 then R.inspectMissAt = GetTime() note("inspected player not found as target, mouseover, focus, group member or nameplate") end
        return
    end
    if not UnitIsPlayer(u) or UnitIsUnit(u, "player") then return end
    local name, realm = UnitName(u)
    if not name or (issecretvalue and issecretvalue(name)) then return note("name hidden by the game") end
    if realm and realm ~= "" then name = name .. "-" .. realm end
    local _, class = UnitClass(u)
    local e = { t = time(), class = class, level = UnitLevel(u), tabs = {}, talents = {}, gear = {} }
    local nTabs = GetNumTalentTabs and GetNumTalentTabs(true) or 0
    e.dbg = nTabs > 0 and "classic talents" or "traits"
    -- the newest talent system (talent trees as "traits"): what the View Talents window itself reads. The
    -- inspected player's talents sit under a special config id; each node with points gives its spell's name.
    if nTabs == 0 and type(C_Traits) == "table" then
        local cfg = (Constants and Constants.TraitConsts and Constants.TraitConsts.INSPECT_TRAIT_CONFIG_ID) or -1
        if C_Traits.GenerateInspectImportString then
            local okS, str = pcall(C_Traits.GenerateInspectImportString, u)
            if okS and type(str) == "string" and str ~= "" then e.loadout = str end
            e.dbg = e.dbg .. " loadout=" .. (okS and (type(str) == "string" and (#str .. " chars") or tostring(str)) or "error")
        end
        local okC, ci = pcall(C_Traits.GetConfigInfo, cfg)
        local trees = okC and type(ci) == "table" and ci.treeIDs or nil
        e.dbg = e.dbg .. " config=" .. (okC and (trees and (#trees .. " trees") or tostring(ci)) or "error")
        local nNodes = 0
        for _, treeID in ipairs(trees or {}) do
            local okN, nodes = pcall(C_Traits.GetTreeNodes, treeID)
            for _, nodeID in ipairs(okN and nodes or {}) do
                nNodes = nNodes + 1
                local okI, info = pcall(C_Traits.GetNodeInfo, cfg, nodeID)
                local rank = okI and type(info) == "table" and (info.activeRank or info.currentRank) or 0
                if type(rank) == "number" and rank > 0 then
                    local entryID = (info.activeEntry and info.activeEntry.entryID) or (info.entryIDs and info.entryIDs[1])
                    local tname
                    if entryID then
                        local okE, ent = pcall(C_Traits.GetEntryInfo, cfg, entryID)
                        local defID = okE and type(ent) == "table" and ent.definitionID
                        local okD, def = pcall(C_Traits.GetDefinitionInfo, defID)
                        local spellID = okD and type(def) == "table" and (def.overriddenSpellID or def.spellID)
                        if spellID then
                            tname = (C_Spell and C_Spell.GetSpellName and C_Spell.GetSpellName(spellID))
                                    or (GetSpellInfo and GetSpellInfo(spellID)) or ("spell " .. spellID)
                        end
                    end
                    e.talents[#e.talents + 1] = { treeID, nodeID, tname, rank, info.maxRanks }
                end
            end
        end
        e.dbg = e.dbg .. " nodes=" .. nNodes .. " ranked=" .. #e.talents
        e.tabs = nil                       -- (one talent tree here: no per-tree points)
        -- the spec the game itself says they're in (what the inspect window shows), when it tells addons
        local CS = C_SpecializationInfo
        local okP, specID = pcall(CS and CS.GetInspectSpecialization or GetInspectSpecialization, u)
        if okP and type(specID) == "number" and specID > 0 then
            e.specID = specID
            local getInfo = GetSpecializationInfoByID or (CS and CS.GetSpecializationInfoByID)
            local okN, _, specName = pcall(getInfo, specID)
            if okN and type(specName) == "string" then e.spec = specName end
        end
        e.dbg = e.dbg .. " spec=" .. tostring(e.spec or e.specID or "none")
    end
    for tab = 1, nTabs do
        -- the tab's name and points (the order of what this returns differs between clients: take the first
        -- string as the name and the largest small number as the points)
        local r = GetTalentTabInfo and { GetTalentTabInfo(tab, true) } or {}
        local tname, pts
        for _, v in ipairs(r) do
            if type(v) == "string" and not tname and not v:find("\\") then tname = v end
            if type(v) == "number" and v >= 0 and v <= 61 and v % 1 == 0 then pts = math.max(pts or 0, v) end
        end
        e.tabs[tab] = { tname, pts }
        for i = 1, (GetNumTalents and GetNumTalents(tab, true) or 0) do
            local tn, _, _, _, rank, maxRank
            if GetTalentInfo then tn, _, _, _, rank, maxRank = GetTalentInfo(tab, i, true) end
            if type(rank) == "number" and rank > 0 then e.talents[#e.talents + 1] = { tab, i, tn, rank, maxRank } end
        end
    end
    for slot = 1, 18 do
        local l = GetInventoryItemLink(u, slot)
        if l and not (issecretvalue and issecretvalue(l)) then e.gear[slot] = l:match("item:[%-%d:]+") end
    end
    if not next(e.gear) and #e.talents == 0 then return note(format("nothing came back for %s | %s", name, (e.dbg or "") .. (e.dbgTalent and (" talent1=" .. e.dbgTalent) or ""))) end
    if type(QuestRoute_Gear) ~= "table" then QuestRoute_Gear = {} end
    local store = QuestRoute_Gear.inspected
    if type(store) ~= "table" then store = {} QuestRoute_Gear.inspected = store end
    store[name] = e
    local n, oldest, oldT = 0, nil, math.huge
    for k, v in pairs(store) do n = n + 1 if (v.t or 0) < oldT then oldest, oldT = k, v.t or 0 end end
    if n > INSPECT_KEEP and oldest then store[oldest] = nil end
    local pts = {}
    for _, t in ipairs(e.tabs or {}) do pts[#pts + 1] = tostring(t[2] or "?") end
    local ng = 0
    for _ in pairs(e.gear) do ng = ng + 1 end
    -- one line per player per half minute (the inspect window asks the game again and again)
    local sig = name .. #e.talents .. ng
    R.inspectNoted = R.inspectNoted or {}
    if R.inspectNoted[sig] and GetTime() - R.inspectNoted[sig] < 30 then return end
    R.inspectNoted[sig] = GetTime()
    note(format("saved %s (%s %s): talents %s, %d talents with points, %d items | %s", name, tostring(e.class), tostring(e.level),
        table.concat(pts, "/"), #e.talents, ng, e.dbg or ""))
end
local iev = CreateFrame("Frame")
iev:RegisterEvent("INSPECT_READY")
pcall(iev.RegisterEvent, iev, "INSPECT_TALENT_READY")      -- some clients send the talents a moment later
local lastGuid
iev:SetScript("OnEvent", function(_, ev, guid)
    if ev == "INSPECT_READY" then
        lastGuid = guid
        pcall(readInspect, guid)
        -- read again a second later: the talents can arrive after the gear
        if C_Timer and C_Timer.After then
            C_Timer.After(1, function()
                pcall(readInspect, guid)
                -- our own request: let go of it, unless you've opened the inspect window yourself meanwhile
                if auto.pending == guid then
                    auto.pending, auto.unit = nil, nil
                    if not (InspectFrame and InspectFrame:IsShown()) and ClearInspectPlayer then pcall(ClearInspectPlayer) end
                end
            end)
        end
    else
        pcall(readInspect, guid or lastGuid)
    end
end)

-- ----------------------------------------------------------------- auto-inspect ---
-- Inspects players near you on its own, so their gear, talents and spec get saved without you doing it: the same
-- request the game's Inspect makes (addons like Details! do this in groups). Light by design:
--   * at most one request every R.AUTO_INSPECT_GAP seconds, checked once a second (a few unit lookups);
--   * in or out of combat (it opens nothing), but never while your own inspect window is open, not on a taxi;
--   * only players the game shows you: group members, your target, mouseover and nameplates (the game itself
--     decides the range; this client reaches well past old Classic's 28 yards);
--   * each player at most once every R.AUTO_INSPECT_AGAIN seconds (and not again after a recent record).
-- It reads and saves only; nothing is clicked or changed. /qroute autoinspect turns it off or on.
R.AUTO_INSPECT_GAP = 2            -- seconds between requests (the server drops requests sent much faster)
R.AUTO_INSPECT_WAIT = 4           -- seconds to wait for an answer before moving on
R.AUTO_INSPECT_AGAIN = 3 * 86400
local tried = {}                      -- guid -> when we last asked (this session)
local function recent(name)
    local st = QuestRoute_Gear and QuestRoute_Gear.inspected
    local e = st and name and st[name]
    return e and e.t and (time() - e.t) < R.AUTO_INSPECT_AGAIN and e.talents and #e.talents > 0
end
local function candidate(u)
    if not UnitExists(u) or not UnitIsPlayer(u) or UnitIsUnit(u, "player") then return false end   -- players only, no NPCs
    if UnitIsFriend and not UnitIsFriend("player", u) then return false end                       -- your own faction only
    local g = UnitGUID(u)
    if not g or (issecretvalue and issecretvalue(g)) then return false end
    if tried[g] and GetTime() - tried[g] < R.AUTO_INSPECT_AGAIN then return false end
    local name, realm = UnitName(u)
    if not name or (issecretvalue and issecretvalue(name)) then return false end
    if realm and realm ~= "" then name = name .. "-" .. realm end
    if recent(name) then tried[g] = GetTime() return false end
    local okC, can = pcall(CanInspect, u, false)
    if not (okC and can) then return false end
    -- no range check of our own: this client inspects much farther than old Classic's 28 yards. Players the game
    -- shows (in view) are asked; one that never answers is skipped after R.AUTO_INSPECT_WAIT seconds.
    if UnitIsVisible and not UnitIsVisible(u) then return false end
    return true, g
end
-- on when you've switched it on, or by default for ManaLog users (it collects gear and talents for ManaLog;
-- without ManaLog nothing reads them, so it stays off)
local function autoInspectOn()
    local v = QuestRouteDB and QuestRouteDB.autoInspect
    if v == nil then return type(QuestRoute_ManaLog) == "table" end
    return v
end
local function autoTick()
    if not autoInspectOn() then return end
    if not (NotifyInspect and CanInspect) then return end
    if InspectFrame and InspectFrame:IsShown() then return end       -- your own inspect window: leave it alone
    if UnitOnTaxi and UnitOnTaxi("player") then return end
    local now = GetTime()
    if now - auto.at < R.AUTO_INSPECT_GAP then return end
    if auto.pending and now - auto.at < R.AUTO_INSPECT_WAIT then return end   -- still waiting for the last answer
    local list = {}
    for i = 1, 4 do list[#list + 1] = "party" .. i end
    if IsInRaid and IsInRaid() then for i = 1, 40 do list[#list + 1] = "raid" .. i end end
    list[#list + 1] = "target"
    list[#list + 1] = "mouseover"
    for i = 1, 40 do list[#list + 1] = "nameplate" .. i end
    for _, u in ipairs(list) do
        local ok, g = candidate(u)
        if ok then
            tried[g] = now
            auto.pending, auto.unit, auto.at = g, u, now
            pcall(NotifyInspect, u)
            return
        end
    end
end
do
    local f, acc = CreateFrame("Frame"), 0
    f:SetScript("OnUpdate", function(_, dt)
        acc = acc + dt
        if acc < 1 then return end
        acc = 0
        pcall(autoTick)
    end)
end
function R.ToggleAutoInspect()
    QuestRouteDB = QuestRouteDB or {}
    QuestRouteDB.autoInspect = not autoInspectOn()
    print("|cffffd100QuestRoute:|r auto-inspect " .. (QuestRouteDB.autoInspect and "on" or "off"))
end

-- ---------------------------------------------------------------- talent probe ---
-- /qroute talentprobe: finds out how this client shows another player's talents ("View Talents" is its own menu
-- option here). For 20 seconds it notes the names of the events the game sends, then lists the game functions and
-- open windows with "Talent" in their name. Only names and counts are kept (QuestRouteDB.talentProbe); nothing about
-- other players. Run it, then right-click a player > View Talents, wait 20 seconds, /reload.
function R.TalentProbe()
    local seen, order = {}, {}
    local f = CreateFrame("Frame")
    f:RegisterAllEvents()
    f:SetScript("OnEvent", function(_, ev)
        if not seen[ev] then seen[ev] = 0 order[#order + 1] = ev end
        seen[ev] = seen[ev] + 1
    end)
    print("|cffffd100QuestRoute:|r talent probe on for 20 s: right-click a player > View Talents now.")
    C_Timer.After(20, function()
        f:UnregisterAllEvents()
        f:SetScript("OnEvent", nil)
        local skip = { COMBAT_LOG_EVENT_UNFILTERED = true, UNIT_AURA = true, UNIT_POWER_FREQUENT = true,
            UNIT_POWER_UPDATE = true, UNIT_HEALTH = true, NAME_PLATE_UNIT_ADDED = true, NAME_PLATE_UNIT_REMOVED = true,
            CURSOR_CHANGED = true, UPDATE_MOUSEOVER_UNIT = true, MODIFIER_STATE_CHANGED = true, ACTIONBAR_UPDATE_COOLDOWN = true,
            SPELL_UPDATE_COOLDOWN = true, UNIT_THREAT_LIST_UPDATE = true, UNIT_COMBAT = true, CHAT_MSG_CHANNEL = true }
        local evs = {}
        for _, ev in ipairs(order) do if not skip[ev] then evs[#evs + 1] = ev .. "x" .. seen[ev] end end
        local api, frames = {}, {}
        for k, v in pairs(_G) do
            if type(k) == "string" and k:find("[Tt]alent") then
                local t = type(v)
                if t == "function" then api[#api + 1] = k
                elseif t == "table" then
                    if type(v.IsShown) == "function" then
                        local ok, shown = pcall(v.IsShown, v)
                        if ok and shown then frames[#frames + 1] = k end
                    elseif not v.GetObjectType then
                        local fns = {}
                        for k2, v2 in pairs(v) do if type(v2) == "function" then fns[#fns + 1] = k2 end end
                        if #fns > 0 and #fns < 60 then table.sort(fns) api[#api + 1] = k .. "{" .. table.concat(fns, ",") .. "}" end
                    end
                end
            end
        end
        table.sort(api) table.sort(frames)
        QuestRouteDB = QuestRouteDB or {}
        QuestRouteDB.talentProbe = { t = time(), events = evs, api = api, frames = frames }
        print(format("|cffffd100QuestRoute:|r talent probe done: %d events, %d talent functions, %d talent windows open. /reload to save it.",
            #evs, #api, #frames))
    end)
end
