-- Ashes 2 Access: in-match object scanner and building placement helper (GameView VM).
--
-- Scanner
--   Ctrl+Page Down / Ctrl+Page Up   next / previous category (its name and how many)
--   Page Down / Page Up             next / previous object in the category, nearest first; the list is
--                                   rebuilt from the game on every key (live)
--   Shift+End                       send the selected armies there (move order; regions: capture point)
--   Ctrl+Shift+End                  where distances are measured from
--   End                             move the camera to the current object and put the mouse on it
--   Ctrl+End                        select it (your buildings and armies)
-- Placement (after picking a building in the build menu)
--   Ctrl+Down / Ctrl+Up             next / previous recommended spot: camera and mouse go there, then
--                                   "can build here" or "blocked here"
--   Enter                           build at the mouse (the game's own placement command)
--   Escape                          cancel (the game's)
--
-- Distances are map units (one camera arrow press moves about 300) from the camera's look-at point;
-- north is up on the map (+Y).
--
-- Fog of war, following the game's rules (GameCore/FOW.zdata): gameplay units are shown only while
-- something has eyes on them; regions and neutral (NPC) factions stay shown once explored. Lua has no
-- visibility flag, so eyes-on is worked out here: anything in a region you or an ally owns, or within the
-- vision range (EyesOnRadius of the vision modules) of one of your or your allies' buildings or armies.
-- A region becomes explored when it is owned by you or an ally, borders one, or its centre is in sight;
-- explored regions are remembered for the match. Resources and relays are listed only in explored regions.

local S = {}
local Atan2 = math.atan2 or function(y, x) return math.atan(y, x) end
local okUIX, UIX = pcall(require, "UIX")
if not okUIX then UIX = nil end
local env            -- { Say, Queue, Log, Translate, Clean, Command, VirtualKey } from A2Access

local function Say(t) env.Say(t) end
local function Queue(t) env.Queue(t) end
local function Log(t) env.Log(t) end
local function Txt(key)
    if key == nil then return nil end
    local s = env.Translate(tostring(key)) or tostring(key)
    s = s:match("^([^|]*)") or s           -- "singular|plural"
    return env.Clean(s)
end

---------------------------------------------------------------- game data access (all guarded)
local function try(f, ...)
    local ok, a, b, c = pcall(f, ...)
    if ok then return a, b, c end
    return nil
end

-- The game's containers are engine maps or vectors: zit3 (index, key, value) on maps, zit2 on vectors.
-- The entries are read first (trying each way of walking the container), then fn runs on each one by itself:
-- an error in fn for one entry is logged and does not make the walk start over with another iterator (which
-- used to repeat the entries before it).
local eachErrors = 0
local function Each(tbl, fn)
    if tbl == nil then return end
    local keys, vals
    for _, walk in ipairs({
        function() for _, h, v in zit3(tbl) do keys[#keys + 1] = h vals[#vals + 1] = v end end,
        function() for h, v in zit2(tbl) do keys[#keys + 1] = h vals[#vals + 1] = v end end,
        function() for h, v in pairs(tbl) do keys[#keys + 1] = h vals[#vals + 1] = v end end,
    }) do
        keys, vals = {}, {}
        if pcall(walk) then break end
        keys, vals = {}, {}
    end
    for i = 1, #keys do
        local ok, err = pcall(fn, keys[i], vals[i])
        if not ok and eachErrors < 20 then
            eachErrors = eachErrors + 1
            pcall(function() env.Log("ERROR scanner entry " .. tostring(keys[i]) .. ": " .. tostring(err)) end)
        end
    end
end

local function LocalPlayer() return try(function() return App.GetLocalPlayer() end) end
local function MaxPlayers() return try(function() return zno.Players.PlayerSlots.MaxPlayers end) or 16 end
local function PlayerInfo(pid) return try(function() return GSC_Players.players[pid].info end) end

local function PlayerName(pid)
    local info = PlayerInfo(pid)
    if not info then return "player " .. tostring(pid) end
    local name = try(function() return UIX and UIX.SmalStrBufferToLuauStr(info.name) end)
    if not name or name == "" then name = try(function() return Txt(info.aiName) end) end
    if not name or name == "" then name = "player " .. tostring(pid) end
    return name
end

local function Team(pid)
    local info = PlayerInfo(pid)
    return info and info.team
end

-- "you", "ally", "enemy", "neutral"
local function Relation(pid)
    local me = LocalPlayer()
    if pid == nil or me == nil then return "neutral" end
    if pid >= MaxPlayers() then return "neutral" end
    if pid == me then return "you" end
    local info = PlayerInfo(pid)
    if not info then return "neutral" end
    if try(function() return bit32.band(info.playerType, zno.Players.playerType.NEU) ~= 0 end) then return "neutral" end
    if Team(pid) ~= nil and Team(pid) == Team(me) then return "ally" end
    return "enemy"
end
local function Friendly(pid) local r = Relation(pid) return r == "you" or r == "ally" end

local function OwnerText(pid)
    local r = Relation(pid)
    if r == "you" then return "yours" end
    if r == "neutral" then return "neutral" end
    return (r == "ally" and "allied, " or "enemy, ") .. PlayerName(pid)
end

local function RegionOwner(h) return try(function() return GSC_Regions.regions[h].uiPlayerID end) end

local function BuildingPos(b)
    return try(function() return b.podData.rootMatrix[13], b.podData.rootMatrix[14] end)
end

local function Templates(pid) return try(function() return GSC_Templates.perPlayerData[pid] end) end

local function BuildingTemplate(owner, templateID)
    return try(function() return GSC_Templates.perPlayerData[owner].m_Building[templateID] end)
        or try(function() return GSC_Templates.perPlayerData[LocalPlayer()].m_Building[templateID] end)
end

local function VecXY(v)
    if v == nil then return nil end
    local x = try(function() return v.x end)
    local y = try(function() return v.y end)
    if x and y then return x, y end
    local a, b = tostring(v):match("(-?[%d%.]+)%s*,%s*(-?[%d%.]+)")
    if a then return tonumber(a), tonumber(b) end
    return nil
end

local function RegionPos(h)
    local center = try(function() return GSC_MapUtils.CollatedRegionInfo[h].hCenterBuilding end)
    local b = center and try(function() return GSC_Buildings.buildings[center] end)
    if b then
        local x, y = BuildingPos(b)
        if x then return x, y end
    end
    return VecXY(try(function() return App.GetRegionSeedCellPosition(h) end))
end

local function ArmyPos(army)
    for _, f in ipairs({ "averagePosition", "stablePosition", "goalPosition" }) do
        local x, y = VecXY(try(function() return army.podData[f] end))
        if x and (x ~= 0 or y ~= 0) then return x, y end
    end
    return nil
end

local adjacencyCache = {}   -- region links never change during a match
local function Adjacent(h)
    if adjacencyCache[h] then return adjacencyCache[h] end
    local list = {}
    local n = try(function() return App.GetRegionAdjacencyCount(h) end) or 0
    for i = 0, n - 1 do
        local a = try(function() return App.GetRegionAdjacency(h, i) end)
        if a ~= nil then list[#list + 1] = a end
    end
    if #list > 0 then adjacencyCache[h] = list end
    return list
end

---------------------------------------------------------------- vision (fog of war)
local DEFAULT_UNIT_SIGHT = 600
local visionCache = {}

-- Largest EyesOnRadius among the vision modules of a module tree.
local function TreeVision(pid, tree)
    local best = 0
    local modules = try(function() return GSC_Templates.perPlayerData[pid].m_Module end)
    local visTag = try(function() return zno.Modules.DunionModuleTemplate.VisibilityModuleTemplate end)
    try(function()
        for _, node in zit2(tree.Modules) do
            local td = modules[node.Module] and modules[node.Module].templateData
            if td and td.TYPE_TAG == visTag and (td.EyesOnRadius or 0) > best then best = td.EyesOnRadius end
        end
    end)
    return best
end

local function BuildingVision(pid, templateID)
    local k = "b" .. tostring(pid) .. "|" .. tostring(templateID)
    if visionCache[k] == nil then
        local t = BuildingTemplate(pid, templateID)
        visionCache[k] = t and TreeVision(pid, t.ModuleTree) or 0
    end
    return visionCache[k]
end

local function UnitVision(pid, unitTemplate)
    local k = "u" .. tostring(pid) .. "|" .. tostring(unitTemplate)
    if visionCache[k] == nil then
        local best = 0
        local tpl = Templates(pid)
        try(function()
            for _, e in zit2(tpl.m_Unit[unitTemplate].elements) do
                local el = tpl.m_Element[e]
                local v = el and TreeVision(pid, el.ModuleTree) or 0
                if v > best then best = v end
            end
        end)
        visionCache[k] = best
    end
    return visionCache[k]
end

local function ArmyVision(army)
    local pid = try(function() return army.podData.player end)
    local best = 0
    try(function()
        for _, uh in zit2(army.unitHandles) do
            local u = GSC_Units.units[uh]
            local t = u and u.unit and u.unit.podData.templateHandle
            if t then
                local v = UnitVision(pid, t)
                if v > best then best = v end
            end
        end
    end)
    return best > 0 and best or DEFAULT_UNIT_SIGHT
end

-- What can see now: { x, y, r } for every friendly building and army, and the friendly regions.
local eyes, eyesTime = {}, -100
local friendlyRegions = {}
local clock = 0

local function Armies(fn)
    Each(GSC_Units and GSC_Units.armies, function(h, a)
        local army = a.army or a
        if army and army.podData then fn(h, army) end
    end)
end

local function RefreshEyes()
    if clock - eyesTime < 0.5 then return end
    eyesTime = clock
    eyes, friendlyRegions = {}, {}
    Each(GSC_Regions and GSC_Regions.regions, function(h, region)
        if Friendly(region.uiPlayerID) then friendlyRegions[h] = true end
    end)
    Each(GSC_Buildings and GSC_Buildings.buildings, function(h, b)
        local owner = b.podData.player
        if Friendly(owner) then
            local x, y = BuildingPos(b)
            local r = BuildingVision(owner, b.podData.templateID)
            if x and r > 0 then eyes[#eyes + 1] = { x, y, r } end
        end
    end)
    Armies(function(h, army)
        if Friendly(army.podData.player) then
            local x, y = ArmyPos(army)
            if x then eyes[#eyes + 1] = { x, y, ArmyVision(army) } end
        end
    end)
end

local function EyesOn(x, y, region)
    RefreshEyes()
    if region ~= nil and friendlyRegions[region] then return true end
    if x == nil then return false end
    for _, e in ipairs(eyes) do
        local dx, dy = e[1] - x, e[2] - y
        if dx * dx + dy * dy <= e[3] * e[3] then return true end
    end
    return false
end

-- Explored regions, remembered for the match.
local explored = {}
local exploredTime = -100
local seenNeutralArmies = {}

local function UpdateExplored()
    if clock - exploredTime < 1 then return end
    exploredTime = clock
    RefreshEyes()
    for h in pairs(friendlyRegions) do
        explored[h] = true
        for _, a in ipairs(Adjacent(h)) do explored[a] = true end
    end
    Each(GSC_Regions and GSC_Regions.regions, function(h)
        if not explored[h] then
            local x, y = RegionPos(h)
            if x and EyesOn(x, y, nil) then explored[h] = true end
        end
    end)
    Armies(function(h, army)
        if Relation(army.podData.player) == "neutral" and not seenNeutralArmies[h] then
            local x, y = ArmyPos(army)
            if x and EyesOn(x, y, nil) then seenNeutralArmies[h] = true end
        end
    end)
end

---------------------------------------------------------------- regions: power
local function RegionPower(h)
    local owner = RegionOwner(h)
    local powered = try(function() return GSC_MapUtils.poweredRegions[h] and GSC_MapUtils.poweredRegions[h].uiPlayer end)
    local gen = try(function() return App.GetRegionPowerGeneration(h, powered or owner) end) or 0
    local used, count = 0, 0
    local names, order = {}, {}
    local list = try(function() return GSC_Templates.perPlayerData[LocalPlayer()].m_Building end)
    local centerFlag = try(function() return zno.Buildings.BuildingFlags.regionCenter end) or 0
    local noSlotFlag = try(function() return zno.Buildings.BuildingFlags.ignoresSlotLimit end) or 0
    local slotsUsed = 0
    local powerFlag = try(function() return zno.Buildings.BuildingFlags.hasPower end)
    try(function()
        for _, bh in zit2(GSC_MapUtils.CollatedRegionInfo[h].Buildings) do
            local b = GSC_Buildings.buildings[bh]
            local t = b and list[b.podData.templateID]
            if t and bit32.band(t.Flags, centerFlag) == 0 then
                used = used + (t.powerConsumption or 0)
                count = count + 1
                if bit32.band(t.Flags, noSlotFlag) == 0 then slotsUsed = slotsUsed + 1 end
                local key = tostring(t.Name)
                local pct = b.podData.fBuildPct
                if pct and pct < 1 then key = key .. "#" .. math.floor(pct * 100) .. "#" .. tostring(bh)   -- unfinished: one entry each
                elseif powerFlag and bit32.band(b.podData.bitFlags or 0, powerFlag) == 0 then key = key .. "~nopower" end
                if not names[key] then names[key] = 0 order[#order + 1] = key end
                names[key] = names[key] + 1
            end
        end
    end)
    -- "Barracks, 2 Durantium Extractors, Motor Pool 40% built, Armory without power"
    local listText = {}
    for _, key in ipairs(order) do
        local noPower = key:match("~nopower$") ~= nil
        local nameKey, pct = key:match("^(.-)#(%d+)#")
        nameKey = nameKey or key:gsub("~nopower$", "")
        local n = names[key]
        local full = env.Translate(nameKey) or nameKey
        local singular, plural = full:match("^([^|]*)|([^|]*)")
        singular = env.Clean(singular or full) or nameKey
        plural = env.Clean(plural or "")
        if not plural or plural == "" then
            if singular:match("s$") then plural = singular
            elseif singular:match("[^aeiou]y$") then plural = singular:sub(1, -2) .. "ies"
            else plural = singular .. "s" end
        end
        listText[#listText + 1] = (n == 1 and singular or (n .. " " .. plural)) .. (pct and (" " .. pct .. "% built") or "")
            .. (noPower and " without power" or "")
    end
    return used, gen, count, table.concat(listText, ", "), slotsUsed
end

-- Build slots per region: the game's MapUtils rule MaxRegionSlots (7). The region centre and buildings flagged
-- ignoresSlotLimit (most defences, caches) do not take one.
local function MaxSlots()
    return try(function() return GCData.MapUtils.Data.MaxRegionSlots end)
        or try(function() return StaticData.MapUtils.Data.MaxRegionSlots end) or 7
end

---------------------------------------------------------------- categories
local NodeName, Nodes, Where, RegionName   -- defined below

-- What a region gives and holds, from the same data as the game's region panel (ASGV_BuildingSelect
-- CalcResourceOutput): the centre building's region-income module (App.GetRegionResourceIncome: Quanta per
-- second, Logistics), the power it generates for you (App.GetRegionPowerGeneration), Durantium / Elerite
-- income from extractors, and its map nodes (deposits, Turinium generator, caches, Nano Fabricator).
local function BuildingOutput(bh, h)
    local ore, gas, tech, logi = 0, 0, 0, 0
    try(function()
        local b = GSC_Buildings.buildings[bh]
        local mods = GSC_Templates.perPlayerData[LocalPlayer()].m_Module
        local R = zno.Players.Resource
        local tags = zno.Modules.DunionModuleTemplate
        for _, mh in zit2(b.Modules) do
            local m = GSC_Modules.modules[mh]
            local mt = m and mods[m.podData.moduleTemplateID]
            local td = mt and mt.templateData
            if td and td.TYPE_TAG == tags.ResourceModuleTemplate then
                ore = ore + (td.perSecond[R.Ore] or 0)
                gas = gas + (td.perSecond[R.Gas] or 0)
            elseif td and td.TYPE_TAG == tags.RegionResourceModuleTemplate then
                local tg, tp = App.GetRegionResourceIncome(h, R.Tech, m.podData.moduleTemplateID)
                local lg, lp = App.GetRegionResourceIncome(h, R.Logistics, m.podData.moduleTemplateID)
                tech = tech + math.floor((tg or 0) + (tp or 0))
                logi = logi + math.floor((lg or 0) + (lp or 0))
            end
        end
    end)
    return ore, gas, tech, logi
end

local function Plural(n, word)
    if n == 1 then return "1 " .. word end
    if word:match("[sx]$") then return n .. " " .. word .. "es" end
    if word:match("[^aeiou]y$") then return n .. " " .. word:sub(1, -2) .. "ies" end
    return n .. " " .. word .. "s"
end

-- "gives 60 power, 5 Quanta per second, 8 Logistics; has 2 Durantium Deposits (1 free), a Turinium Generator"
-- For your own regions power is already read as free power, and extractor income is added.
local function RegionRewards(h, own, showContents)
    local me = LocalPlayer()
    local gives = {}
    if not own then
        -- The game gives a region's power for its current owner (asked for anyone else it answers 1); the
        -- same amount comes with the region when captured.
        local p = try(function() return App.GetRegionPowerGeneration(h, RegionOwner(h)) end)
        if p and p > 0 then gives[#gives + 1] = math.floor(p) .. " power" end
    end
    local ore, gas, tech, logi = 0, 0, 0, 0
    try(function()
        for _, bh in zit2(GSC_MapUtils.CollatedRegionInfo[h].Buildings) do
            local o, g, tq, l = BuildingOutput(bh, h)
            ore, gas, tech, logi = ore + o, gas + g, tech + tq, logi + l
        end
    end)
    if tech > 0 then gives[#gives + 1] = tech .. " Quanta per second" end
    if logi > 0 then gives[#gives + 1] = logi .. " Logistics" end
    if own and ore > 0 then gives[#gives + 1] = math.floor(ore) .. " Durantium per second" end
    if own and gas > 0 then gives[#gives + 1] = math.floor(gas) .. " Elerite per second" end
    -- What is on the ground: deposits (and how many have no extractor yet), generator, caches, Nano Fabricator.
    local spots = {}
    Each(GSC_Buildings and GSC_Buildings.buildings, function(bh, b)
        local x, y = BuildingPos(b)
        if x then spots[#spots + 1] = { x, y } end
    end)
    local counts, free, order = {}, {}, {}
    if showContents ~= false then Nodes(function(nh, node)
        if node.regionHandle ~= h then return end
        local ty = tostring(node.type)
        if ty:match("Relay") or ty:match("StartLocation") then return end
        local name = NodeName(ty)
        if not counts[name] then counts[name] = 0 free[name] = 0 order[#order + 1] = name end
        counts[name] = counts[name] + 1
        if ty == "nrc_Ore" or ty == "nrc_Gas" then
            local x, y = VecXY(node.position)
            local taken = false
            if x then
                for _, s in ipairs(spots) do
                    if (s[1] - x) ^ 2 + (s[2] - y) ^ 2 < 60 * 60 then taken = true break end
                end
            end
            if not taken then free[name] = free[name] + 1 end
        else
            free[name] = nil
        end
    end) end
    local has = {}
    for _, name in ipairs(order) do
        local n = counts[name]
        local text = n == 1 and ((name:match("^[AEIOUaeiou]") and "an " or "a ") .. name) or Plural(n, name)
        if own and free[name] and free[name] < n then
            text = text .. " (" .. (free[name] == 0 and "all with extractors" or (free[name] .. " free")) .. ")"
        end
        has[#has + 1] = text
    end
    local out = {}
    if #gives > 0 then out[#out + 1] = "gives " .. table.concat(gives, ", ") end
    if #has > 0 then out[#out + 1] = "has " .. table.concat(has, ", ") end
    return table.concat(out, "; ")
end
local NODE_NAMES = {
    nrc_Ore = "Durantium deposit", nrc_Gas = "Elerite reserve", nrc_Cache = "Anomaly cache",
    nrc_ScenarioCache = "Anomaly cache", nrc_Score = "Turinium generator", nrc_ScenarioScore = "Turinium generator",
    nrc_NanoFab = "Nano Fabricator", nrc_StartLocation = "Start location",
}
NodeName = function(nodeType)
    local key = try(function() return GCData.MapNodes[nodeType].Name end)
    local name = key and Txt(key)
    if name and name ~= "" and not name:match("^TXT_") then return name end
    if NODE_NAMES[nodeType] then return NODE_NAMES[nodeType] end
    if tostring(nodeType):match("Relay") then return "Relay" end
    return (tostring(nodeType):gsub("^nrc_", ""))
end

local function NodeKind(nodeType)
    local t = tostring(nodeType)
    if t == "nrc_Ore" or t == "nrc_Gas" then return "resources" end
    -- Relays are the region centres: they are listed (and captured) in the Regions category.
    if t:match("Relay") then return nil end
    if t:match("Score") then return nil end      -- Turinium generators have their own category
    if t:match("Cache") or t:match("NanoFab") then return "special" end
    return nil
end

local function RegionPhrase(owner)
    local r = Relation(owner)
    if r == "you" then return "in your region" end
    if r == "neutral" then return "in a neutral region" end
    return "in " .. (r == "ally" and "an allied" or "an enemy") .. " region, " .. PlayerName(owner)
end

Nodes = function(fn)
    try(function()
        for h, node in zit2(GSC_MapNodes.mapNodes) do fn(h, node) end
    end)
end

local function NodeItems(kind)
    local items, hidden = {}, 0
    Nodes(function(h, node)
        if NodeKind(node.type) == kind then
            local x, y = VecXY(node.position)
            if x then
                if explored[node.regionHandle] then
                    items[#items + 1] = { x = x, y = y, z = try(function() return node.position.z end), id = "n" .. tostring(h), name = NodeName(node.type), detail = RegionPhrase(RegionOwner(node.regionHandle)) }
                else
                    hidden = hidden + 1
                end
            end
        end
    end)
    return items, hidden
end

-- Everything on the ground a new building or a group of units must keep clear of: buildings (their own
-- radius) and map nodes (deposits, relays, caches).
local function Obstacles()
    local me = LocalPlayer()
    local obstacles = {}
    Each(GSC_Buildings and GSC_Buildings.buildings, function(bh, b)
        local x, y = BuildingPos(b)
        if not x then return end
        local t = BuildingTemplate(me, try(function() return b.podData.templateID end))
        obstacles[#obstacles + 1] = { x = x, y = y, r = (t and tonumber(t.radius)) or 80 }
    end)
    Nodes(function(nh, node)
        local x, y = VecXY(node.position)
        if x then obstacles[#obstacles + 1] = { x = x, y = y, r = 90 } end
    end)
    return obstacles
end

local function Clear(obstacles, x, y, room)
    for _, o in ipairs(obstacles) do
        local need = o.r + room
        if (o.x - x) ^ 2 + (o.y - y) ^ 2 < need * need then return false end
    end
    return true
end

-- Where to send units to capture a region: open ground beside the region centre (the game captures within
-- 700 of it, GameCore/Modules.zdata captureDistance), on the side facing (fx, fy), clear of the centre
-- building and everything else. The centre building itself cannot be ordered onto.
local CAPTURE_DISTANCE = 700
local function CaptureSpot(obstacles, cx, cy, fx, fy)
    local base = (fx and (fx - cx) ^ 2 + (fy - cy) ^ 2 > 100) and Atan2(fy - cy, fx - cx) or -math.pi / 2
    for _, d in ipairs({ 250, 330, 410, 500 }) do
        for _, off in ipairs({ 0, 0.5, -0.5, 1.0, -1.0, 1.6, -1.6, 2.2, -2.2, math.pi }) do
            local x, y = cx + math.cos(base + off) * d, cy + math.sin(base + off) * d
            if Clear(obstacles, x, y, 90) then return x, y end
        end
    end
    return cx + math.cos(base) * 250, cy + math.sin(base) * 250
end

local function HQPos()
    local hq = try(function() return GSC_Players.players[LocalPlayer()].HQID end)
    local b = hq and try(function() return GSC_Buildings.buildings[hq] end)
    if b then return BuildingPos(b) end
    return nil
end

-- Your regions, and which of them are connected to your base. The game's own answer is
-- GSC_MapUtils.poweredRegions[h]: a region is on your network when it is powered for your team (the
-- minimap marks owned regions without it "NoPower", and score only counts powered regions; power is
-- team-wide, MapUtils.cpp compares uiTeam). As a fallback (and a cross-check written to the log) the mod's
-- own model: your regions reachable from the HQ's region through your own regions.
-- Returns mine, connected (yours and powered), hqAlive, net (every region powered for your team, the
-- network a captured region joins by bordering it), model (the mod's own connected set), gameKnows.
local function Territory()
    local me = LocalPlayer()
    local team = try(function() return GSC_Players.players[me].info.team end)
    local maxPlayers = try(function() return zno.Players.PlayerSlots.MaxPlayers end) or 16
    local mine = {}
    Each(GSC_Regions and GSC_Regions.regions, function(h, region)
        if region.uiPlayerID == me then mine[h] = true end
    end)
    local hqRegion = try(function()
        return GSC_Buildings.buildings[GSC_Players.players[me].HQID].podData.regionHandle
    end)
    local model, queue = {}, {}
    if hqRegion and mine[hqRegion] then model[hqRegion] = true queue[1] = hqRegion end
    local qi = 1
    while qi <= #queue do
        local h = queue[qi]
        qi = qi + 1
        for _, a in ipairs(Adjacent(h)) do
            if mine[a] and not model[a] then model[a] = true queue[#queue + 1] = a end
        end
    end
    -- The game's power: powered by you, or by a player on your team.
    local net, gameKnows = {}, false
    Each(GSC_Regions and GSC_Regions.regions, function(h)
        local p = try(function() return GSC_MapUtils.poweredRegions[h].uiPlayer end)
        if p ~= nil then gameKnows = true end
        if p ~= nil and p < maxPlayers then
            if p == me then net[h] = true
            elseif team ~= nil and try(function() return GSC_Players.players[p].info.team end) == team then net[h] = true end
        end
    end)
    local connected = {}
    if gameKnows then
        for h in pairs(mine) do if net[h] then connected[h] = true end end
    else
        connected, net = model, model
    end
    return mine, connected, hqRegion ~= nil, net, model, gameKnows
end

-- Regions that would be on your network if captured: those bordering a region powered for your team.
local function WouldConnect(net)
    local yes = {}
    for h in pairs(net) do
        for _, a in ipairs(Adjacent(h)) do yes[a] = true end
    end
    return yes
end
-- The capture plan: for every region, the fewest captures that link it to your team's powered network,
-- along the game's region links. Entering a region you already own costs nothing; entering any other
-- costs one capture (a hair more for an enemy one, so neutral routes win ties). Enemy HQ regions cannot be
-- captured and unpowered allied regions cannot be taken, so routes do not go through them.
-- cost[h]: captures needed (1 = capturing h alone connects it); parent[h]: the region before h on that route.
local function IsHQRegion(h)
    local cb = try(function() return GSC_Buildings.buildings[GSC_MapUtils.CollatedRegionInfo[h].hCenterBuilding] end)
    local tmpl = cb and BuildingTemplate(cb.podData.player, cb.podData.templateID)
    local flag = try(function() return zno.Buildings.BuildingFlags.isHQ end) or 0
    return tmpl ~= nil and bit32.band(tonumber(tmpl.Flags) or 0, flag) ~= 0
end

local function CapturePlan(mine, net)
    local all, blocked = {}, {}
    Each(GSC_Regions and GSC_Regions.regions, function(h, region)
        all[#all + 1] = h
        local owner = region.uiPlayerID
        local rel = Relation(owner)
        if not mine[h] and not net[h] then
            if rel == "ally" then blocked[h] = true
            elseif rel ~= "neutral" and IsHQRegion(h) then blocked[h] = true end
        end
    end)
    local cost, parent, done = {}, {}, {}
    for h in pairs(net) do cost[h] = 0 end
    for _ = 1, #all do
        local best, bestC
        for _, h in ipairs(all) do
            local c = cost[h]
            if c and not done[h] and (not bestC or c < bestC) then best, bestC = h, c end
        end
        if not best then break end
        done[best] = true
        for _, a in ipairs(Adjacent(best)) do
            if not done[a] and not blocked[a] then
                local w = 0
                if not mine[a] then w = (Relation(RegionOwner(a)) == "neutral") and 1 or 1.01 end
                local c = bestC + w
                if cost[a] == nil or c < cost[a] - 1e-9 then cost[a], parent[a] = c, best end
            end
        end
    end
    local captures = {}
    for h, c in pairs(cost) do captures[h] = math.floor(c + 0.5) end
    return captures, parent, blocked
end

-- The first region to capture on the route to h (the one next to your network), or nil.
local function FirstStep(h, captures, parent, mine, net)
    local route = {}
    local cur = h
    while cur ~= nil and not net[cur] do
        route[#route + 1] = cur
        cur = parent[cur]
    end
    for i = #route, 1, -1 do
        local r = route[i]
        if r ~= h and not mine[r] then return r end
    end
    return nil
end

local function RegionItems(kind)
    local items, hidden = {}, 0
    -- Territory has to connect back to your base: the game's power network (Territory). Then how many regions
    -- away every other region is from that network (1 = borders it, so capturing it connects it).
    local mine, connected, _, net = Territory()
    local captures, parent, blocked = CapturePlan(mine, net)
    local baseX, baseY = HQPos()
    local obstacles = Obstacles()
    -- How many of your unpowered regions would link back to the base if region h were captured (and so powered):
    -- those reachable through your own unpowered regions from h's neighbours.
    local function Reconnects(h)
        local seenR, q = {}, {}
        for _, a in ipairs(Adjacent(h)) do
            if mine[a] and not connected[a] and not seenR[a] then seenR[a] = true q[#q + 1] = a end
        end
        local i = 1
        while i <= #q do
            for _, a in ipairs(Adjacent(q[i])) do
                if mine[a] and not connected[a] and not seenR[a] then seenR[a] = true q[#q + 1] = a end
            end
            i = i + 1
        end
        return #q
    end
    -- Who holds a region, as far as you can know: unexplored regions that are not yours or an ally's are just
    -- "unexplored" (the minimap shows every region centre and HQ through the fog, not who holds the rest).
    local function Holder(h, owner)
        local rel = Relation(owner)
        if explored[h] or rel == "you" or rel == "ally" then return OwnerText(owner), rel end
        if IsHQRegion(h) and rel ~= "neutral" then return OwnerText(owner), rel end
        return "unexplored", "unknown"
    end
    -- "the Power Relay region 1900 north east" (from where the camera looks), with its holder when known.
    local function Describe(h)
        local owner = RegionOwner(h)
        local holder, rel = Holder(h, owner)
        local x, y = RegionPos(h)
        local who = (rel == "neutral" and "neutral ") or (rel == "enemy" and "enemy ") or ""
        return "the " .. who .. RegionName(h, owner) .. (x and (" " .. (Where(x, y))) or "")
    end
    local function CaptureText(h)
        local c = captures[h]
        if c == nil then return ", cannot be connected from your territory" end
        local back = Reconnects(h)
        local reconnect = back > 0 and (", would reconnect " .. (back == 1 and "1 of your regions" or (back .. " of your regions"))) or ""
        if c <= 1 then return ", can capture, would be connected to your base" .. reconnect end
        local first = FirstStep(h, captures, parent, mine, net)
        return ", would not be connected to your base yet: capture " .. ((c - 1) == 1 and "1 region" or ((c - 1) .. " regions"))
            .. " first" .. (first and (", starting with " .. Describe(first)) or "")
    end

    -- A region's holder and connection. Order: your regions (connected first), regions you can capture now
    -- (neutral, then enemy), allied regions, then the rest by how many captures they need.
    local function Status(h, owner)
        local detail, rel = Holder(h, owner)
        local rank
        if mine[h] then
            if connected[h] then rank = 0 detail = detail .. ", connected to your base"
            else
                rank = 1
                local c = captures[h]
                local first = FirstStep(h, captures, parent, mine, net)
                detail = detail .. ", not connected to your base"
                    .. ((c and c > 0) and (": capture " .. (c == 1 and "1 region" or (c .. " regions")) .. " to reconnect it"
                        .. (first and (", starting with " .. Describe(first)) or "")) or "")
            end
        elseif rel == "ally" then rank = 4
        elseif blocked[h] then rank = 1000 detail = detail .. ", an HQ, cannot be captured"
        else
            local c = captures[h]
            rank = (c == nil and 999) or (c <= 1 and ((rel == "neutral") and 2 or 3)) or (3 + c)
            detail = detail .. CaptureText(h)
        end
        return rank, detail
    end
    -- Turinium generators: score only comes from a generator whose region is held and powered (the game's
    -- IsRegionOwnedAndPowered, team-wide). End goes to the capture point of its region when it is not yours.
    if kind == "generators" then
        local maxPlayers = MaxPlayers()
        Nodes(function(nh, node)
            local ty = tostring(node.type)
            if not ty:match("Score") then return end
            local h = node.regionHandle
            local x, y = VecXY(node.position)
            if not x then return end
            -- Generators are map objectives: the game shows them (and who holds them, in its score panel) through
            -- the fog from the start, so they are always listed.
            local owner = RegionOwner(h)
            local rel = Relation(owner)
            local rank, detail = Status(h, owner)
            if not explored[h] then hidden = hidden + 1 end
            -- The score panel shows who holds every generator, so its holder is said even in the fog.
            detail = detail:gsub("^unexplored", function() return OwnerText(owner) end)
            if rel == "you" or rel == "ally" then
                detail = OwnerText(owner) .. ", " .. (net[h] and "producing" or "not producing, its region has no power")
            elseif rel ~= "neutral" then
                local p = try(function() return GSC_MapUtils.poweredRegions[h].uiPlayer end)
                detail = detail .. ((p and p < maxPlayers) and ", producing for them" or ", not producing")
            end
            local item = { x = x, y = y, z = try(function() return node.position.z end), id = "n" .. tostring(nh),
                name = NodeName(ty), detail = detail, rank = rank,
                order = baseX and math.sqrt((x - baseX) ^ 2 + (y - baseY) ^ 2) or 0 }
            if rel ~= "you" then
                local cx, cy = RegionPos(h)
                if cx then
                    item.goX, item.goY = CaptureSpot(obstacles, cx, cy, baseX, baseY)
                    item.goWhat = "capture point of its region"
                end
            end
            items[#items + 1] = item
        end)
        return items, hidden, true
    end

    Each(GSC_Regions and GSC_Regions.regions, function(h, region)
        local x, y = RegionPos(h)
        if not x then return end
        -- Every region is listed (the minimap shows them all); unexplored ones are counted and hide what is in them.
        if not explored[h] then hidden = hidden + 1 end
        local owner = region.uiPlayerID
        local rank, detail = Status(h, owner)

        local rewards = RegionRewards(h, Friendly(owner), explored[h] or Friendly(owner))
        if rewards ~= "" then detail = detail .. ". " .. rewards:gsub("^%l", string.upper) end
        if Friendly(owner) then
            local used, gen, count, list, slotsUsed = RegionPower(h)
            local max = MaxSlots()
            local freeSlots = math.max(0, max - slotsUsed)
            local freePower = math.max(0, gen - used)
            detail = detail .. ". " .. (freeSlots == 0 and "No build slots free" or (freeSlots .. " of " .. max .. " build slots free"))
                -- Same numbers as the game's region panel (used / generated, ASGV_BuildingSelect GetRegionPowerInfo):
                -- "90 of 100 power free".
                .. ((mine[h] and not connected[h] and gen <= 0) and ", no power until connected"
                    or freePower == 0 and (", no power left, all " .. math.floor(gen) .. " used")
                    or (", " .. math.floor(freePower) .. " of " .. math.floor(gen) .. " power free"))
                .. (count > 0 and (": " .. list) or "")
        end
        local center = try(function() return GSC_MapUtils.CollatedRegionInfo[h].hCenterBuilding end)
        local cb = center and try(function() return GSC_Buildings.buildings[center] end)
        local tmpl = cb and BuildingTemplate(owner, cb.podData.templateID)
        local name = tmpl and Txt(tmpl.Name)
        local order = baseX and math.sqrt((x - baseX) ^ 2 + (y - baseY) ^ 2) or 0
        items[#items + 1] = { x = x, y = y, name = name and (name .. " region") or "Region",
            detail = detail, building = center, rank = rank, order = order, id = "r" .. tostring(h) }
        -- End goes to open ground beside the centre (where units can be ordered to capture), not onto it.
        local it = items[#items]
        it.goX, it.goY = CaptureSpot(obstacles, x, y, baseX, baseY)
        it.goWhat = "capture point"
        it.z = cb and try(function() return cb.podData.rootMatrix[15] end)
    end)
    return items, hidden, true
end

-- The game's own test (ASGV_Utils IsBuildingPowered): a building works only while its bitFlags carry
-- BuildingFlags.hasPower. nil when that cannot be read.
local function HasPower(b)
    local flag = try(function() return zno.Buildings.BuildingFlags.hasPower end)
    if not flag then return nil end
    return bit32.band(try(function() return b.podData.bitFlags end) or 0, flag) ~= 0
end
local function IsCentre(tmpl)
    local flag = try(function() return zno.Buildings.BuildingFlags.regionCenter end) or 0
    return tmpl ~= nil and bit32.band(tonumber(tmpl.Flags) or 0, flag) ~= 0
end

local function BuildingItems(which)
    local items = {}
    local dead = try(function() return zno.Buildings.BuildingFlags.markedForDeath end) or 0
    Each(GSC_Buildings and GSC_Buildings.buildings, function(h, b)
        local owner = b.podData.player
        if Relation(owner) ~= which then return end
        if bit32.band(b.podData.bitFlags or 0, dead) ~= 0 then return end
        local x, y = BuildingPos(b)
        if not x then return end
        local region = b.podData.regionHandle
        if which == "enemy" and not EyesOn(x, y, region) then return end
        if which == "neutral" and not (explored[region] or EyesOn(x, y, region)) then return end
        local tmpl = BuildingTemplate(owner, b.podData.templateID)
        if which == "neutral" and IsCentre(tmpl) then return end   -- neutral relays are listed as Regions
        local name = (tmpl and Txt(tmpl.Name)) or tostring(b.podData.templateID)
        local parts = {}
        if which == "ally" or which == "enemy" then parts[#parts + 1] = OwnerText(owner) end
        local pct = b.podData.fBuildPct
        if pct and pct < 1 then parts[#parts + 1] = math.floor(pct * 100) .. "% built" end
        -- Power: the game sets hasPower only once a building is finished, so unfinished ones say "% built" only.
        if (which == "you" or which == "ally") and not IsCentre(tmpl) and not (pct and pct < 1) then
            local hp = HasPower(b)
            if hp ~= nil then parts[#parts + 1] = hp and "powered" or "no power" end
        end
        items[#items + 1] = { x = x, y = y, z = try(function() return b.podData.rootMatrix[15] end), id = "b" .. tostring(h), name = name, detail = table.concat(parts, ", "), building = h }
    end)
    return items
end

local function ArmyItems(which)
    local items = {}
    Armies(function(h, army)
        local owner = army.podData.player
        if Relation(owner) ~= which then return end
        local count = try(function() local n = 0 for _ in zit2(army.unitHandles) do n = n + 1 end return n end)
        if count == 0 then return end
        local x, y = ArmyPos(army)
        if not x then return end
        if which == "enemy" and not EyesOn(x, y, nil) then return end
        if which == "neutral" and not (seenNeutralArmies[h] or EyesOn(x, y, nil)) then return end
        local num = try(function() return army.podData.visID end)
        local parts = {}
        if which == "ally" or which == "enemy" then parts[#parts + 1] = OwnerText(owner) end
        if count then parts[#parts + 1] = count .. (count == 1 and " unit" or " units") end
        items[#items + 1] = { x = x, y = y, name = (which == "neutral" and "Guardians" or ("Army" .. (num and (" " .. tostring(num)) or ""))),
            detail = table.concat(parts, ", "), army = army.podData.handle or h, id = "a" .. tostring(h) }
    end)
    return items
end

local CATEGORIES = {
    { name = "Resources: Durantium and Elerite", build = function() return NodeItems("resources") end },
    { name = "Regions", build = function() return RegionItems("regions") end },
    { name = "Turinium generators", build = function() return RegionItems("generators") end },
    { name = "Caches and Nano Fabricators", build = function() return NodeItems("special") end },
    { name = "Your buildings", build = function() return BuildingItems("you") end },
    { name = "Your armies", build = function() return ArmyItems("you") end },
    { name = "Enemy buildings", build = function() return BuildingItems("enemy") end },
    { name = "Enemy armies", build = function() return ArmyItems("enemy") end },
    { name = "Allied buildings", build = function() return BuildingItems("ally") end },
    { name = "Allied armies", build = function() return ArmyItems("ally") end },
    { name = "Neutral buildings", build = function() return BuildingItems("neutral") end },
    { name = "Neutral guardians", build = function() return ArmyItems("neutral") end },
}

---------------------------------------------------------------- reference point, directions
local jumpedX, jumpedY

local function CameraPos()
    local obs = try(function() return App.GetTutorialObservation() end)
    local x, y = VecXY(obs and try(function() return obs.cameraAnchor end))
    if x and (x ~= 0 or y ~= 0) then return x, y end
    return nil
end

local function Reference()
    local x, y = CameraPos()
    if x then return x, y, "camera" end
    if jumpedX then return jumpedX, jumpedY, "last jump" end
    x, y = HQPos()
    if x then return x, y, "your HQ" end
    return 0, 0, "map centre"
end

local DIRS = { "east", "north east", "north", "north west", "west", "south west", "south", "south east" }
local function Direction(dx, dy)
    local a = Atan2(dy, dx)
    return DIRS[math.floor((a / (2 * math.pi)) * 8 + 0.5) % 8 + 1]
end

Where = function(x, y)
    local rx, ry = Reference()
    local dx, dy = x - rx, y - ry
    local d = math.sqrt(dx * dx + dy * dy)
    if d < 30 then return "here", d end
    return (math.floor(d / 10 + 0.5) * 10) .. " " .. Direction(dx, dy), d
end

---------------------------------------------------------------- camera and mouse
local pendingCenter          -- { x, y, t, after = function } waiting for the camera to arrive

local function GoTo(x, y, after)
    local ok, err = pcall(function() App.SwingCameraToPosition(vector.create(x, y, 0, 1)) end)
    if not ok then Log("CAMERA move to " .. math.floor(x) .. "," .. math.floor(y) .. " FAILED: " .. tostring(err)) end
    jumpedX, jumpedY = x, y
    pendingCenter = { x = x, y = y, t = clock, after = after }
    return ok
end

-- Called every frame: once the camera has arrived, put the mouse exactly at the screen centre (the DLL
-- does it), which is the camera's look-at point.
local function WatchCamera()
    local p = pendingCenter
    if not p then return end
    local cx, cy = CameraPos()
    local arrived = cx and math.abs(cx - p.x) < 15 and math.abs(cy - p.y) < 15
    if arrived or clock - p.t > 3 then
        if p.centeredAt == nil then
            if arrived then Log("CAMERA arrived at " .. math.floor(cx) .. "," .. math.floor(cy) .. " after " .. string.format("%.1f", clock - p.t) .. " s")
            else Log("CAMERA did not arrive in 3 s FAILED: at " .. tostring(cx and math.floor(cx)) .. "," .. tostring(cy and math.floor(cy))
                .. ", wanted " .. math.floor(p.x) .. "," .. math.floor(p.y)) end
            env.Command("C", "center")
            p.centeredAt = clock
        elseif clock - p.centeredAt > 0.25 then
            pendingCenter = nil
            if p.after then pcall(p.after) end
        end
    end
end

---------------------------------------------------------------- scanner state and keys
local catIndex = 1
local list, listIndex, listHidden = nil, 0, 0
local listHiddenIncluded = false   -- the category lists unexplored ones too (regions, generators)
local lastKeyTime = -1000

-- The list is rebuilt from the game on every key, so owners, power, distances, new and lost objects are
-- always current. Its order (nearest first) keeps the reference point it had when the category was opened
-- (renewed after 20 seconds without scanner keys), so moving the camera with End does not reshuffle it;
-- the object you are on is followed by its id.
local sortX, sortY
local currentId, currentName

local function Build(keepOrder)
    UpdateExplored()
    local cat = CATEGORIES[catIndex]
    local ok, items, hidden, included = pcall(cat.build)
    if not ok then Log("ERROR scanner " .. cat.name .. ": " .. tostring(items)) items, hidden = {}, 0 end
    listHiddenIncluded = included and true or false
    if not keepOrder or not sortX then sortX, sortY = Reference() end
    for _, it in ipairs(items) do
        local dx, dy = it.x - sortX, it.y - sortY
        it.dist = math.sqrt(dx * dx + dy * dy)
    end
    table.sort(items, function(a, b)
        if a.rank and b.rank and a.rank ~= b.rank then return a.rank < b.rank end
        if a.order and b.order and a.order ~= b.order then return a.order < b.order end
        if a.dist ~= b.dist then return a.dist < b.dist end
        return tostring(a.id) < tostring(b.id)
    end)
    list, listHidden = items, hidden or 0
    -- Where the current object is now (nil when it is gone).
    listIndex = 0
    if currentId then
        for i, it in ipairs(items) do if it.id == currentId then listIndex = i break end end
    end
    return listIndex > 0
end

local function ItemText(it)
    local parts = { it.name }
    if it.detail and it.detail ~= "" then parts[#parts + 1] = it.detail end
    return table.concat(parts, ", ") .. ". " .. listIndex .. " of " .. #list .. ", " .. (Where(it.x, it.y))
end

local function Step(delta)
    local fresh = not list or clock - lastKeyTime > 20
    lastKeyTime = clock
    local prevIndex, prevName = listIndex, currentName
    if fresh then currentId, currentName = nil, nil end
    local found = Build(not fresh)
    local gone
    if not found and currentId then
        -- The object you were on is gone (destroyed, out of sight): carry on from where it was.
        gone = prevName
        listIndex = math.max(0, prevIndex - (delta > 0 and 1 or 0))
    end
    if #list == 0 then
        currentId, currentName = nil, nil
        Say((gone and (gone .. " is gone. ") or "") .. "No " .. CATEGORIES[catIndex].name:lower() .. " in sight")
        return
    end
    local n = listIndex + delta
    local edge
    if n < 1 then n = 1 edge = "First" elseif n > #list then n = #list edge = "Last" end
    listIndex = n
    currentId, currentName = list[n].id, list[n].name
    local text = ItemText(list[n])
    if gone then text = gone .. " is gone. " .. text end
    if edge then Say(edge .. ", " .. text) else Queue(text) end
end

local function ChangeCategory(delta)
    catIndex = (catIndex - 1 + delta) % #CATEGORIES + 1
    currentId, currentName = nil, nil
    Build(false)
    lastKeyTime = clock
    local text = CATEGORIES[catIndex].name .. ", " .. #list
    if listHidden > 0 then text = text .. ", " .. listHidden .. (listHiddenIncluded and " of them unexplored" or " more unexplored") end
    Say(text)
end

-- The current object as it is now (End, Ctrl+End and Shift+End act on its live position).
local function Current()
    if not list or not currentId then Say("Nothing chosen") return nil end
    lastKeyTime = clock
    if not Build(true) then
        Say((currentName or "That") .. " is no longer there")
        currentId, currentName = nil, nil
        return nil
    end
    return list[listIndex]
end
local function GoToCurrent()
    local it = Current()
    if not it then return end
    local x, y = it.goX or it.x, it.goY or it.y
    Log("END " .. it.name .. ": camera to " .. math.floor(x) .. "," .. math.floor(y)
        .. (it.goX and (" (" .. it.goWhat .. ", " .. math.floor(math.sqrt((x - it.x) ^ 2 + (y - it.y) ^ 2)) .. " from the centre at "
            .. math.floor(it.x) .. "," .. math.floor(it.y) .. ")") or ""))
    if GoTo(x, y) then Say(it.name .. (it.goWhat and (", " .. it.goWhat) or "")) else Say("Cannot move the camera") end
end

-- What the player has selected, from the game's own selection listener: { { uiType, uiID }, ... }.
local selection = {}
local lastSelectionText
local function WatchSelection()
    if type(SelectionListener) ~= "table" or type(SelectionListener.SelectionChanged) ~= "function" then
        Log("SelectionListener not found: Shift+End cannot order armies")
        return
    end
    local orig = SelectionListener.SelectionChanged
    SelectionListener.SelectionChanged = function(fn, ...)
        local wrappedFn = function(count, ...)
            pcall(function(...)
                local list = ({ ... })[1]
                local new = {}
                for i = 1, count or 0 do
                    local s = list and list[i]
                    if s then new[#new + 1] = { uiType = s.uiType, uiID = s.uiID } end
                end
                local parts = {}
                for _, s in ipairs(new) do parts[#parts + 1] = tostring(s.uiType) .. ":" .. tostring(s.uiID) end
                local text = #new .. (#new > 0 and (" (type:handle " .. table.concat(parts, ", ") .. ")") or "")
                if text ~= lastSelectionText then Log("SELECTION " .. text) end   -- every listener gets each change
                lastSelectionText = text
                selection = new
            end, ...)
            return fn(count, ...)
        end
        return orig(wrappedFn, ...)
    end
end

-- Shift+End: send the selected armies to the scanner item (for a region, its capture point) with the game's
-- own move order, the one the army panel's Move button gives.
local function OrderToCurrent()
    local it = Current()
    if not it then return end
    local x, y = it.goX or it.x, it.goY or it.y
    local me = LocalPlayer()
    local armyType = try(function() return zno.Selection.SelectionTypes.eArmy end)
    local unitType = try(function() return zno.Selection.SelectionTypes.eUnit end)
    local move = try(function() return zno.Units.OrderType.Move end)
    local sent, failed = 0, 0
    for _, s in ipairs(selection) do
        if s.uiType == armyType or s.uiType == unitType then
            local ok, err = pcall(function()
                local pos = vector.create(x, y, tonumber(it.z) or 0)
                local fn = s.uiType == armyType and UnitsPlayerActions.OrderArmy or UnitsPlayerActions.OrderUnit
                fn(me, s.uiID, pos, pos, 0xffffffff, vector.create(0, 0), move, 0)
            end)
            if ok then sent = sent + 1 else failed = failed + 1 Log("ORDER FAILED " .. tostring(err)) end
        end
    end
    Log("ORDER move " .. sent .. " sent, " .. failed .. " failed, to " .. math.floor(x) .. "," .. math.floor(y) .. " (" .. it.name .. ")")
    if sent == 0 and failed == 0 then Say("No army selected. Select one with Ctrl+End in Your armies")
    elseif sent == 0 then Say("Order failed")
    else Say((sent == 1 and "Army" or (sent .. " armies")) .. " moving to " .. it.name .. (it.goWhat and (", " .. it.goWhat) or "")) end
end

local function SelectCurrent()
    local it = Current()
    if not it then return end
    if it.army and try(function() App.SelectArmy(it.army) App.CommitUserSelection() return true end) then Say("Selected " .. it.name) return end
    if it.building and try(function() App.SelectBuilding(it.building) return true end) then Say("Selected " .. it.name) return end
    Say("Cannot select this")
end

---------------------------------------------------------------- building placement spots
local placingHash               -- template hash being placed (from BuildingsMsgs.BuildingPlacement)
local spots, spotIndex = nil, 0
local noSpotReason                 -- why there are no spots ("slots" / "power" / nil)
local hashToTemplate = {}

local function TemplateForHash(hash)
    if hashToTemplate[hash] then return hashToTemplate[hash], BuildingTemplate(LocalPlayer(), hashToTemplate[hash]) end
    local found
    Each(try(function() return GSC_Templates.perPlayerData[LocalPlayer()].m_Building end), function(id, t)
        if not found and try(function() return UI.GetHash(id) end) == hash then found = id end
    end)
    if found then hashToTemplate[hash] = found end
    return found, found and BuildingTemplate(LocalPlayer(), found)
end


-- The region a point is in: the one whose centre is nearest (regions are laid out around their centres).
local function RegionAt(x, y)
    local best, bestD
    Each(GSC_Regions and GSC_Regions.regions, function(h)
        local cx, cy = RegionPos(h)
        if cx then
            local d = (cx - x) ^ 2 + (cy - y) ^ 2
            if not bestD or d < bestD then best, bestD = h, d end
        end
    end)
    return best
end

RegionName = function(h, owner)
    local center = try(function() return GSC_MapUtils.CollatedRegionInfo[h].hCenterBuilding end)
    local cb = center and try(function() return GSC_Buildings.buildings[center] end)
    local ct = cb and BuildingTemplate(owner or LocalPlayer(), cb.podData.templateID)
    local n = ct and Txt(ct.Name)
    return n and (n .. " region") or ("region " .. tostring(h))
end

-- Order for recommended spots: the region the camera is in first (if it is yours and has room), then your
-- other regions nearest your base (HQ) first; defences put regions bordering someone else ahead of the rest.
local function BuildSpots()
    spots, spotIndex, noSpotReason = {}, 0, nil
    local id, tmpl = TemplateForHash(placingHash)
    if not tmpl then return nil end
    local me = LocalPlayer()
    local usesSlot = try(function() return bit32.band(tmpl.Flags, zno.Buildings.BuildingFlags.ignoresSlotLimit) == 0 end) ~= false
    local maxSlots = MaxSlots()
    local slotsFree = {}           -- region handle -> free build slots (cached for this list)
    local function FreeSlots(h)
        if slotsFree[h] == nil then
            local _, _, _, _, slotsUsed = RegionPower(h)
            slotsFree[h] = math.max(0, maxSlots - (slotsUsed or 0))
        end
        return slotsFree[h]
    end
    local mine, fullSlots, fullPower, fullSpace = 0, 0, 0, 0
    local myR = tonumber(tmpl.radius) or 80
    -- Everything already on the ground that a new building must keep clear of: buildings (their own radius)
    -- and map nodes (deposits, relays, caches), so a deposit is never covered.
    local obstacles = Obstacles()

    -- Open ground in region h: rings around the centre, inside the region, clear of everything, and spread out.
    local function OpenSpots(h, cx, cy, r, want)
        local found = {}
        for _, ring in ipairs({ 300, 420, 540, 660, 780 }) do
            for k = 0, 15 do
                local a = k * math.pi / 8 + (ring / 420) * 0.2
                local x, y = cx + math.cos(a) * ring, cy + math.sin(a) * ring
                local ok = RegionAt(x, y) == h
                if ok then
                    for _, o in ipairs(obstacles) do
                        local need = r + o.r + 40
                        if (o.x - x) ^ 2 + (o.y - y) ^ 2 < need * need then ok = false break end
                    end
                end
                if ok then
                    for _, f in ipairs(found) do
                        local need = 2 * r + 60
                        if (f.x - x) ^ 2 + (f.y - y) ^ 2 < need * need then ok = false break end
                    end
                end
                if ok then
                    found[#found + 1] = { x = x, y = y, dir = Direction(x - cx, y - cy) .. " of centre" }
                    if #found >= want then return found end
                end
            end
        end
        return found
    end
    local camX, camY = Reference()
    local current = RegionAt(camX, camY)
    local baseX, baseY = HQPos()
    if not baseX then baseX, baseY = camX, camY end
    local function baseDist(x, y) return math.sqrt((x - baseX) ^ 2 + (y - baseY) ^ 2) end
    local target = tmpl.mapNodeTarget
    if target and target ~= "" then
        -- Extractors: the matching deposits in your regions with nothing built on them yet.
        local taken = {}
        Each(GSC_Buildings and GSC_Buildings.buildings, function(h, b)
            local x, y = BuildingPos(b)
            if x then taken[#taken + 1] = { x, y } end
        end)
        Nodes(function(h, node)
            local region = node.regionHandle
            if node.type == target and RegionOwner(region) == me then
                local x, y = VecXY(node.position)
                if x and usesSlot and FreeSlots(region) == 0 then fullSlots = fullSlots + 1 x = nil end
                if x then
                    local used, gen = RegionPower(region)
                    local cost = tmpl.powerConsumption or 0
                    if cost > 0 and gen - used < cost then fullPower = fullPower + 1 x = nil end
                end
                if x then
                    local free = true
                    for _, t in ipairs(taken) do
                        if (t[1] - x) ^ 2 + (t[2] - y) ^ 2 < 60 * 60 then free = false break end
                    end
                    if free then
                        local here = region == current
                        local slots = usesSlot and FreeSlots(region) or nil
                        spots[#spots + 1] = { x = x, y = y, rank = here and 0 or 1, order = baseDist(x, y),
                            name = NodeName(node.type) .. ", " .. (here and "this region" or RegionName(region, me))
                                .. (slots and (", " .. slots .. (slots == 1 and " build slot" or " build slots") .. " free") or "") }
                    end
                end
            end
        end)
    else
        -- Everything else: your regions with a free build slot and enough power; open ground around the centre.
        local cost = tmpl.powerConsumption or 0
        local defense = try(function() return bit32.band(tmpl.Flags, zno.Buildings.BuildingFlags.isDefense) ~= 0 end)
        Each(GSC_Regions and GSC_Regions.regions, function(h, region)
            if region.uiPlayerID ~= me then return end
            mine = mine + 1
            local used, gen = RegionPower(h)
            local free = gen - used
            local slots = usesSlot and FreeSlots(h) or nil
            Log("SPOTS region " .. tostring(h) .. " slots free " .. tostring(slots) .. " power " .. tostring(used) .. "/" .. tostring(gen) .. " cost " .. tostring(cost))
            if slots == 0 then fullSlots = fullSlots + 1 return end
            if free < cost or free <= 0 and cost > 0 then fullPower = fullPower + 1 return end
            local cx, cy = RegionPos(h)
            if not cx then return end
            local border = false
            for _, a in ipairs(Adjacent(h)) do
                if not Friendly(RegionOwner(a)) then border = true end
            end
            local here = h == current
            local powerRoom = cost > 0 and math.floor(free / cost) or nil
            -- "room for 3 more" = whichever runs out first, build slots or power. Slot-free buildings
            -- (most defences) are limited only by power and space.
            local roomText
            if slots then
                local room = powerRoom and math.min(powerRoom, slots) or slots
                roomText = "room for " .. room .. " more"
            elseif powerRoom then
                roomText = "no build slot needed, power for " .. powerRoom .. " more"
            end
            local label = here and "This region" or RegionName(h, me)
            local rank = here and 0 or (defense and not border and 2 or 1)
            local picked = 0
            for _, c in ipairs(OpenSpots(h, cx, cy, myR, here and 8 or 5)) do
                picked = picked + 1
                spots[#spots + 1] = { x = c.x, y = c.y, rank = rank, order = baseDist(cx, cy) + picked * 0.001,
                    name = label .. ", " .. c.dir .. (roomText and (", " .. roomText) or "")
                        .. ((defense and border) and ", border" or "") }
            end
            if picked == 0 then fullSpace = fullSpace + 1 end
        end)
    end
    table.sort(spots, function(a, b) if a.rank ~= b.rank then return a.rank < b.rank end return a.order < b.order end)
    if #spots == 0 then
        if fullSlots > 0 and fullPower == 0 then noSpotReason = "slots"
        elseif fullPower > 0 and fullSlots == 0 then noSpotReason = "power"
        elseif fullSlots > 0 then noSpotReason = "both"
        elseif fullSpace > 0 then noSpotReason = "space" end
    end
    return Txt(tmpl.Name)
end
local StepSpot
StepSpot = function(delta)
    if not spots then
        local name = BuildSpots()
        if not name then Say("No building being placed") return end
        if #spots == 0 then
            local why = noSpotReason == "slots" and "no free build slots in your regions"
                or noSpotReason == "power" and "not enough power in your regions"
                or noSpotReason == "both" and "no free build slots or power in your regions"
                or noSpotReason == "space" and "no open ground left in your regions"
                or "nowhere to build in your regions"
            Say("Cannot place " .. name .. ", " .. why)
            spots = nil
            return
        end
    end
    if #spots == 0 then Say("No open spots left") return end
    local n = spotIndex + delta
    if n < 1 or n > #spots then
        n = math.max(1, math.min(#spots, n))
        Say(delta > 0 and "Last spot" or "First spot")
        if n == spotIndex then return end
    end
    spotIndex = n
    local s = spots[n]
    -- The camera goes there first; the spot is read only once the game says a building fits. Spots the game
    -- rejects (terrain, water, cliffs) are dropped and the next one in the same direction is tried.
    GoTo(s.x, s.y, function()
        if spots == nil or spots[spotIndex] ~= s then return end
        local valid = try(function() return App.IsPlacementValid() end)
        if valid == false then
            Log("SPOTS blocked: " .. s.name)
            table.remove(spots, spotIndex)
            if delta > 0 then spotIndex = spotIndex - 1 end
            if #spots == 0 then Say("No open spots left") return end
            if spotIndex + delta < 1 or spotIndex + delta > #spots then
                spotIndex = math.max(1, math.min(#spots, spotIndex))
                Say((delta > 0 and "No more open spots" or "No earlier open spots") .. ", back to " .. spots[spotIndex].name)
                GoTo(spots[spotIndex].x, spots[spotIndex].y)
                return
            end
            StepSpot(delta)
            return
        end
        Say(s.name .. ", " .. spotIndex .. " of " .. #spots)
    end)
end

local placeCheckAt, placeName
-- Why the game refused a building where the camera looks (the mouse is put there by End and Ctrl+Up/Down):
-- the region's owner, its connection and power, its build slots, else the ground itself.
local function PlaceProblem()
    local _, tmpl = TemplateForHash(placingHash)
    local x, y = Reference()
    local h = RegionAt(x, y)
    if not h then return "no region here" end
    local me = LocalPlayer()
    local owner = RegionOwner(h)
    local allied = tmpl and try(function() return bit32.band(tmpl.Flags, zno.Buildings.BuildingFlags.allowBuildInAlliedRegions) ~= 0 end)
    if owner ~= me and not (allied and Friendly(owner)) then
        local rel = Relation(owner)
        return rel == "neutral" and "this region is neutral, capture it first"
            or rel == "ally" and "this is an allied region"
            or "this is an enemy region"
    end
    local _, connected = Territory()
    if not connected[h] then return "this region has no power, it is not connected to your base" end
    local used, gen, _, _, slotsUsed = RegionPower(h)
    local cost = tmpl and tmpl.powerConsumption or 0
    local ignorePower = tmpl and try(function() return bit32.band(tmpl.Flags, zno.Buildings.BuildingFlags.ignoreRegionPower) ~= 0 end)
    if not ignorePower and cost > 0 and gen - used < cost then
        return "not enough power in this region, " .. math.max(0, gen - used) .. " free, needs " .. cost
    end
    local usesSlot = tmpl and try(function() return bit32.band(tmpl.Flags, zno.Buildings.BuildingFlags.ignoresSlotLimit) == 0 end)
    if usesSlot ~= false and (slotsUsed or 0) >= MaxSlots() then return "no free build slots in this region" end
    local target = tmpl and tmpl.mapNodeTarget
    if target and target ~= "" then return "extractors go on a free " .. NodeName(target) .. ", Ctrl+Down finds one" end
    return "the ground is blocked here, Ctrl+Down finds open ground"
end
local function PlaceHere()
    local _, tmpl = TemplateForHash(placingHash)
    placeName = tmpl and Txt(tmpl.Name) or "building"
    local ok = env.VirtualKey("GV_BuildingSelect", "vkPlace")
    if not ok then Say("Cannot place") return end
    placeCheckAt = clock + 0.4
end

local targeting = false          -- the game is waiting for a map position (TargetingMsgs.SetMode)
local function Placing() return try(function() return UI.IsModeInStack("vmPlaceBuild") end) == true end

---------------------------------------------------------------- F2: resources
-- The same numbers the resource bar shows (ASGV_HUD_Resources.lua): player.amount / player.delta (per
-- second) per resource; Logistics is a capacity (free of total); Quanta's net income is the reserve rate
-- when part of it goes to research.
local function Rate(v)
    v = v or 0
    local n = math.floor(math.abs(v) + 0.5)
    if n == 0 then return "no income" end
    return (v < 0 and "minus " or "plus ") .. n .. " per second"
end

local function ReadResources()
    local me = LocalPlayer()
    local p = try(function() return GSC_Players.players[me] end)
    local R = try(function() return zno.Players.Resource end)
    if not p or not R then Say("Resources unavailable") return end
    local parts = {}
    local function amount(i) return try(function() return p.amount[i] end) or 0 end
    local function delta(i) return try(function() return p.delta[i] end) or 0 end
    for _, e in ipairs({ { R.Ore, "TXT_RESOURCE_DURANTIUM", "Durantium" }, { R.Gas, "TXT_RESOURCE_ELERITE", "Elerite" } }) do
        local name = Txt(e[2]) or e[3]
        if name:match("^TXT_") then name = e[3] end
        parts[#parts + 1] = name .. " " .. math.floor(amount(e[1])) .. ", " .. Rate(delta(e[1]))
    end
    do
        local name = Txt("TXT_RESOURCE_QUANTA") or "Quanta"
        if name:match("^TXT_") then name = "Quanta" end
        local research, reserves = try(function()
            if App.UsesBuildingTechUnlocks and App.UsesBuildingTechUnlocks(me) and App.ResearchRateDisplay and App.QuantaReserveRateDisplay then
                return App.ResearchRateDisplay(me), App.QuantaReserveRateDisplay(me)
            end
            return nil
        end)
        local text = name .. " " .. math.floor(amount(R.Tech)) .. ", "
        if research ~= nil and reserves ~= nil then
            text = text .. Rate(reserves) .. " to reserves, research " .. Rate(research)
        else
            text = text .. Rate(delta(R.Tech))
        end
        parts[#parts + 1] = text
    end
    do
        local name = Txt("TXT_RESOURCE_LOGISTICS") or "Logistics"
        if name:match("^TXT_") then name = "Logistics" end
        local cap = try(function() return p.capacity[R.Logistics] end) or 0
        local used = math.floor(amount(R.Logistics))
        parts[#parts + 1] = name .. " " .. math.max(0, math.floor(cap) - used) .. " free of " .. math.floor(cap)
    end
    local scoreMode = try(function() return App.GetScoreVictoryMode() end)
    if R.Score ~= nil and (amount(R.Score) ~= 0 or delta(R.Score) ~= 0 or (scoreMode ~= nil and scoreMode ~= 0)) then
        local name = Txt("TXT_RESOURCE_TURINIUM") or "Turinium"
        if name:match("^TXT_") then name = "Turinium" end
        parts[#parts + 1] = name .. " " .. math.floor(amount(R.Score)) .. ", " .. Rate(delta(R.Score))
    end
    Say(table.concat(parts, ". "))
end

---------------------------------------------------------------- raw keys on the GameView screen
local keyNames = {}
pcall(function() for k, v in pairs(zno.VirtualKeys.Key) do keyNames[v] = k end end)
local evDown, evUp
pcall(function() evDown = zno.Luau_UIBindingStructs.InputEvent.eKeyDown evUp = zno.Luau_UIBindingStructs.InputEvent.eKeyUp end)
local ctrlDown, shiftDown = false, false
local keyName                    -- the key being handled (for the log)

local function OnKey(inputEvent, hardwareKey)
    local handled = false
    local ok, err = pcall(function()
        local name = keyNames[hardwareKey] or tostring(hardwareKey)
        local isCtrl = name:match("CONTROL") or name:match("CTRL")
        if inputEvent == evUp then
            if isCtrl then ctrlDown = false end
            if name:match("SHIFT") then shiftDown = false end
            return
        end
        if inputEvent ~= evDown then return end
        if isCtrl then ctrlDown = true return end
        keyName = name
        if name:match("SHIFT") then shiftDown = true return end
        local pgdn = name:match("PAGE_?DOWN") or name:match("PG_?DN") or name == "KEY_NEXT"
        local pgup = name:match("PAGE_?UP") or name:match("PG_?UP") or name == "KEY_PRIOR"
        if pgdn or pgup then
            local d = pgdn and 1 or -1
            if ctrlDown then ChangeCategory(d) else Step(d) end
            handled = true
        elseif name == "KEY_F4" then
            if env.Details then env.Details() end
            handled = true
        elseif name == "KEY_F2" or name == "KEY_F11" then   -- the DLL hands F2 on as F11
            ReadResources()
            handled = true
        elseif name == "KEY_END" then
            if ctrlDown and shiftDown then
                local x, y, from = Reference()
                Say("Measuring from " .. from .. ", " .. math.floor(x) .. ", " .. math.floor(y))
            elseif ctrlDown then SelectCurrent()
            elseif shiftDown then OrderToCurrent()
            else GoToCurrent() end
            handled = true
        elseif Placing() and ctrlDown and (name == "KEY_DOWN" or name == "KEY_UP") then
            StepSpot(name == "KEY_DOWN" and 1 or -1)
            handled = true
        elseif targeting and not Placing() and (name == "KEY_ENTER" or name == "KEY_RETURN") then
            env.Command("C", "click")
            handled = true
        elseif Placing() and (name == "KEY_ENTER" or name == "KEY_RETURN") then
            PlaceHere()
            handled = true
        end
    end)
    if not ok then Log("ERROR scanner key: " .. tostring(err)) end
    if keyName then
        -- "GAMEKEY Ctrl+KEY_END used by the mod" / "... left to the game": which keys the mod acted on.
        Log("GAMEKEY " .. (ctrlDown and "Ctrl+" or "") .. (shiftDown and "Shift+" or "") .. keyName
            .. (handled and " used by the mod" or " left to the game"))
        keyName = nil
    end
    return handled
end

---------------------------------------------------------------- per frame
local installed = false

local function Install()
    local okLoaded, loaded = pcall(UI.IsContextLoaded, "GameView")
    if not okLoaded or not loaded then return end
    installed = true
    local ok, err = pcall(UI.SetInputCallback, "GameView", OnKey)
    Log("scanner keys: " .. (ok and "on" or tostring(err)))
    -- The game asking for a map position (placing a new army, and other targeting): Enter clicks where the
    -- camera looks.
    pcall(function()
        local orig = TargetingMsgs.SetMode
        TargetingMsgs.SetMode = function(mode, hint, multi, ...)
            pcall(function()
                local invalid = zno.Targeting.Mode.INVALID
                local was = targeting
                targeting = mode ~= invalid
                if targeting and not was then
                    local h = hint and Txt(hint)
                    Say((h and h ~= "" and not h:match("^TXT_") and (h .. ". ") or "Choose a position. ")
                        .. "End moves the camera to the scanner item, Enter picks where the camera looks, Escape cancels.")
                end
            end)
            return orig(mode, hint, multi, ...)
        end
    end)
    -- Which building is being placed: the build menu tells the game with BuildingPlacement(template, region);
    -- 0xffffffff ends placement.
    pcall(function()
        local orig = BuildingsMsgs.BuildingPlacement
        BuildingsMsgs.BuildingPlacement = function(hash, region, ...)
            pcall(function()
                if hash == 0xffffffff then placingHash = nil else placingHash = hash end
                spots, spotIndex = nil, 0
            end)
            return orig(hash, region, ...)
        end
    end)
end

local wasPlacing = false

-- Territory changes, checked once a second: "Power Relay region captured, connected to your base",
-- "... captured, not connected to your base", "... lost", "... cut off from your base", "... reconnected".
local lastMine, lastLinked, territoryAt = nil, nil, 0
local pendingCaptures = {}       -- [region] = { due = clock, predicted = bool }: announced once the game has
                                 -- had time to update its power network
local lastPrediction = {}        -- [region] = would be connected if captured, from the last check
local lastModelDiff, diffSeen, diffCandidate = "", 0, ""
local lastUnpowered               -- [building] = name of your finished buildings without power
local function WatchTerritory()
    if clock < territoryAt then return end
    territoryAt = clock + 1
    local mine, connected, hqAlive, net, model, gameKnows = Territory()
    if next(mine) == nil and lastMine == nil then return end    -- match not set up yet
    if lastMine == nil then
        lastMine, lastLinked, lastPrediction = mine, connected, WouldConnect(net)
        Log("TERRITORY start: " .. (gameKnows and "connection from the game's power network" or "game power data missing, using the mod's model"))
        -- One look at the map's region connections, so a map with odd data shows up in the log.
        pcall(function()
            local all, links, oneWay, lonely = {}, 0, 0, 0
            Each(GSC_Regions and GSC_Regions.regions, function(h) all[#all + 1] = h end)
            local adj = {}
            for _, h in ipairs(all) do
                adj[h] = {}
                for _, a in ipairs(Adjacent(h)) do adj[h][a] = true links = links + 1 end
                if next(adj[h]) == nil then lonely = lonely + 1 end
            end
            for h, set in pairs(adj) do
                for a in pairs(set) do if not (adj[a] and adj[a][h]) then oneWay = oneWay + 1 end end
            end
            local hq = try(function() return GSC_Buildings.buildings[GSC_Players.players[LocalPlayer()].HQID].podData.regionHandle end)
            local reach, q = {}, {}
            if hq then reach[hq] = true q[1] = hq end
            local i = 1
            while i <= #q do
                for a in pairs(adj[q[i]] or {}) do if not reach[a] then reach[a] = true q[#q + 1] = a end end
                i = i + 1
            end
            local poweredCount = 0
            for h in pairs(net) do poweredCount = poweredCount + 1 end
            Log("MAP check: " .. #all .. " regions, " .. links .. " connections, " .. oneWay .. " one-way, " .. lonely
                .. " with no neighbours, " .. #q .. " reachable from your HQ region; HQ region "
                .. (hq and (connected[hq] and "powered" or "NOT powered") or "not found") .. ", " .. poweredCount
                .. " regions powered for your team; mod model " .. ((hq and model[hq]) and "agrees on the HQ" or "has no HQ"))
        end)
        -- The capture plan for every region: how many captures each needs, and self-checks (a region said to
        -- connect on its own must border the network; every first step must border it too).
        pcall(function()
            local mineNow, _, _, netNow = Territory()
            local caps, par, blk = CapturePlan(mineNow, netNow)
            local byCount, unreachable, blockedN, bad = {}, 0, 0, 0
            local touches = WouldConnect(netNow)
            Each(GSC_Regions and GSC_Regions.regions, function(h)
                if netNow[h] or mineNow[h] then return end
                if blk[h] then blockedN = blockedN + 1 return end
                local c = caps[h]
                if c == nil then unreachable = unreachable + 1 return end
                byCount[c] = (byCount[c] or 0) + 1
                if (c <= 1) ~= (touches[h] and true or false) then bad = bad + 1 Log("PLAN mismatch: region " .. tostring(h) .. " captures " .. c) end
                if c >= 2 then
                    local first = FirstStep(h, caps, par, mineNow, netNow)
                    if not first or caps[first] ~= 1 or not touches[first] then bad = bad + 1 Log("PLAN bad first step for region " .. tostring(h)) end
                end
            end)
            local parts = {}
            for c = 1, 40 do if byCount[c] then parts[#parts + 1] = byCount[c] .. " need " .. c end end
            Log("PLAN check: " .. table.concat(parts, ", ") .. "; " .. blockedN .. " enemy HQs; " .. unreachable .. " unreachable; "
                .. (bad == 0 and "all routes consistent" or (bad .. " PROBLEMS")))
        end)
        -- Every scanner category built once: how many it holds, and any error, so a map with odd data shows.
        pcall(function()
            UpdateExplored()
            local out = {}
            for _, cat in ipairs(CATEGORIES) do
                local ok, items, hidden = pcall(cat.build)
                if ok then
                    local bad = 0
                    for _, it in ipairs(items or {}) do
                        if type(it.x) ~= "number" or type(it.y) ~= "number" or not it.id or not it.name then bad = bad + 1 end
                    end
                    out[#out + 1] = cat.name .. " " .. #(items or {}) .. ((hidden or 0) > 0 and ("+" .. hidden .. " unexplored") or "")
                        .. (bad > 0 and (" (" .. bad .. " BAD items)") or "")
                else
                    out[#out + 1] = cat.name .. " ERROR " .. tostring(items)
                end
            end
            Log("SCAN check: " .. table.concat(out, "; "))
        end)
        return
    end
    local function names(hs)
        if #hs == 1 then return RegionName(hs[1]) end
        local out = {}
        for _, h in ipairs(hs) do out[#out + 1] = RegionName(h) end
        return #hs .. " regions: " .. table.concat(out, ", ")
    end
    local capOn, capOff, lost, cut, back = {}, {}, {}, {}, {}
    for h in pairs(mine) do
        if not lastMine[h] then
            pendingCaptures[h] = { due = clock + 2, predicted = lastPrediction[h] and true or false }
        elseif not pendingCaptures[h] then
            if lastLinked[h] and not connected[h] then cut[#cut + 1] = h
            elseif not lastLinked[h] and connected[h] then back[#back + 1] = h end
        end
    end
    for h in pairs(lastMine) do
        if not mine[h] then lost[#lost + 1] = h pendingCaptures[h] = nil end
    end
    -- Captures: said two seconds later, with the game's verdict; the prediction the scanner gave is checked.
    for h, p in pairs(pendingCaptures) do
        if clock >= p.due then
            pendingCaptures[h] = nil
            if mine[h] then
                if connected[h] then capOn[#capOn + 1] = h else capOff[#capOff + 1] = h end
                Log("POWER prediction for " .. RegionName(h) .. " (" .. tostring(h) .. "): scanner said "
                    .. (p.predicted and "would be connected" or "would not be connected") .. ", game says "
                    .. (connected[h] and "connected" or "not connected")
                    .. ((p.predicted == (connected[h] and true or false)) and ", OK" or ", WRONG"))
            end
        end
    end
    local msgs = {}
    -- Your finished buildings without power (the game's hasPower flag): say when one loses or regains it.
    local unpowered, nameOf = {}, {}
    Each(GSC_Buildings and GSC_Buildings.buildings, function(bh, b)
        if try(function() return b.podData.player end) ~= LocalPlayer() then return end
        local pct = try(function() return b.podData.fBuildPct end)
        if pct and pct < 1 then return end
        local tmpl = BuildingTemplate(LocalPlayer(), try(function() return b.podData.templateID end))
        if IsCentre(tmpl) then return end
        if HasPower(b) == false then
            unpowered[bh] = true
            nameOf[bh] = (tmpl and Txt(tmpl.Name)) or "building"
        end
    end)
    if lastUnpowered then
        local off, on = {}, {}
        for bh in pairs(unpowered) do if not lastUnpowered[bh] then off[#off + 1] = nameOf[bh] end end
        for bh, name in pairs(lastUnpowered) do
            if not unpowered[bh] and try(function() return GSC_Buildings.buildings[bh] ~= nil end) then on[#on + 1] = name end
        end
        table.sort(off) table.sort(on)
        if #off > 0 then msgs[#msgs + 1] = table.concat(off, ", ") .. (#off == 1 and " has no power" or " have no power") end
        if #on > 0 then msgs[#msgs + 1] = table.concat(on, ", ") .. (#on == 1 and " has power again" or " have power again") end
    end
    lastUnpowered = {}
    for bh in pairs(unpowered) do lastUnpowered[bh] = nameOf[bh] end
    if #lost > 0 then msgs[#msgs + 1] = names(lost) .. " lost" end
    if not hqAlive and #cut > 0 then msgs[#msgs + 1] = "Your HQ is gone, no connection to your base" end
    if #cut > 0 then msgs[#msgs + 1] = names(cut) .. " cut off from your base" end
    if #capOn > 0 then msgs[#msgs + 1] = names(capOn) .. " captured, connected to your base" end
    if #capOff > 0 then msgs[#msgs + 1] = names(capOff) .. " captured, not connected to your base" end
    if #back > 0 then msgs[#msgs + 1] = names(back) .. " reconnected to your base" end
    -- Keep "linked" for regions still waiting to be announced as they were, so the announcement after the
    -- wait is not also reported as "reconnected".
    local linked = {}
    for h in pairs(connected) do linked[h] = true end
    lastMine, lastLinked, lastPrediction = mine, linked, WouldConnect(net)
    -- Cross-check: where the mod's own model and the game's power disagree (logged when it changes).
    if gameKnows then
        local diff = {}
        for h in pairs(mine) do
            if (model[h] and true or false) ~= (connected[h] and true or false) then
                diff[#diff + 1] = RegionName(h) .. " (" .. tostring(h) .. ") game " .. (connected[h] and "connected" or "not connected")
            end
        end
        table.sort(diff)
        local text = table.concat(diff, "; ")
        -- Only a difference that lasts 3 checks: right after a capture the game takes a moment to update.
        if text == diffCandidate then diffSeen = diffSeen + 1 else diffCandidate, diffSeen = text, 1 end
        if diffSeen == 3 and text ~= lastModelDiff then
            lastModelDiff = text
            Log("POWER model check: " .. (text == "" and "the game and the mod's model agree" or ("differ: " .. text)))
        end
    end
    if #msgs > 0 then
        local text = table.concat(msgs, ". ")
        Log("TERRITORY " .. text)
        Queue(text)
    end
end
S.Tick = function(dt)
    clock = clock + (dt or (1 / 60))
    if not installed then Install() end
    pcall(UpdateExplored)
    pcall(WatchCamera)
    local okT, errT = pcall(WatchTerritory)
    if not okT then Log("ERROR territory: " .. tostring(errT)) territoryAt = clock + 30 end
    local placing = Placing()
    if placeCheckAt and clock >= placeCheckAt then
        placeCheckAt = nil
        if placing then
            local why = PlaceProblem()
            Log("PLACE refused by the game: " .. why)
            Say("Cannot build here, " .. why)
        else Say("Building " .. (placeName or "building")) end
    end
    if placing and not wasPlacing then
        local _, tmpl = TemplateForHash(placingHash)
        Say("Placing " .. (tmpl and Txt(tmpl.Name) or "building") .. ". Ctrl+Down for recommended spots, Enter builds at the mouse, Escape cancels.")
    elseif not placing and wasPlacing then
        spots, spotIndex = nil, 0
    end
    wasPlacing = placing
end

S.Init = function(e)
    env = e
    local ok, err = pcall(WatchSelection)
    if not ok then Log("ERROR selection watch: " .. tostring(err)) end
end

return S
