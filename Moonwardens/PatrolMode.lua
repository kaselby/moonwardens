-- PatrolMode: Ashenvale hotspots, Horde quest markers and Horde sightings on
-- the world map. A toggle (db.patrolMode), off by default, from the button
-- on the Ashenvale map, Settings, or /mw patrol mode.
--
-- Hotspots and quests are baked in HotspotData.lua (tools_make_hotspots.py,
-- from Questie's Classic DB). Tooltips carry game text only (Kira, 12-25):
-- place, NPC and quest names, quest objective text, and what guildies saw.
--
-- Sightings (from the 0.6 patrol branch): an enemy player's nameplate, target
-- or mouseover while I'm in Ashenvale. The position is MINE when I saw them
-- (the game gives no enemy positions), so a sighting means "within nameplate
-- range of here". Shared with the guild, a few names per message:
--   S|1|map|x|y|Name-Surname:CLASS:level[:D],...   (D: dead)
-- Each player is sent at most once a minute, and not while a guildie
-- reported them in the last 30 s. Kept 30 min, drawn for 15, fading with
-- age, one pin per spot. Recorded and shared whether or not the mode is on.
--
-- A pin is the class icon in a thin red ring (one player) or a red ring with
-- the count (a group). Each player keeps a trail: where they were seen (by me
-- or guildies), a point per TRAIL_STEP yards. Drawn as a fading red line with
-- an arrowhead past the pin, the way they were going (Kira, 12-26). Kept
-- readable when there's a lot of Horde: trails only for spots seen in the last
-- TRAIL_AGE, at most MAX_TRAILS of them, each cut to TRAIL_AGE / TRAIL_POINTS.
--
-- Dead (Kira, 12-26): a dead one (a target I just killed, or a guildie's
-- report) is a pin of its own with a skull, no trail; the corpse stays where
-- it fell. Seen alive again, they're alive. (0.9.1 clients drop ":D" entries:
-- the pattern there ends at the level.)
local _, ns = ...
local PM = {}
ns.PatrolMode = PM

local ASHENVALE = 1440
local KEEP = 1800          -- seconds a sighting is kept
local SHOW = 900           -- seconds a sighting is drawn
local RESEND = 60          -- seconds before I send the same player again
local MOVED = 60           -- ...unless they've moved this many yards since,
local MOVED_EVERY = 10     -- and then no more often than this
local HEARD = 30           -- a guildie's report this recent makes mine unneeded
local FLUSH = 2            -- seconds to gather sightings into one message
local GROUP = 60           -- yards: sightings this close share one pin
local MAX_STORE = 300
local MAX_ENTRIES = 12     -- per received message
local TRAIL_STEP = 20      -- yards between trail points
local TRAIL_AGE = 300      -- seconds: trail points kept, and spots that get a trail
local TRAIL_POINTS = 8
local MAX_TRAILS = 6
local ZONE_W, ZONE_H = 5766, 3843   -- Ashenvale in yards (fallback when MapMini can't say)

local MEDIA = "Interface\\AddOns\\Moonwardens\\media\\"
local CIRCLE = "Interface\\CHARACTERFRAME\\TempPortraitAlphaMaskSmall"
local QUEST_ICON = "Interface\\GossipFrame\\AvailableQuestIcon"
local CLASS_ICONS = "Interface\\GLUES\\CHARACTERCREATE\\UI-CHARACTERCREATE-CLASSES"
local SKULL = "Interface\\TargetingFrame\\UI-RaidTargetingIcon_8"
local MARK_SIZE, QUEST_SIZE, PIN_SIZE, ARROW_SIZE = 20, 18, 15, 10
local RED = { 1, 0.16, 0.06 }
local FILL_STRIPS = 40

local function now() return ns.now() end
local D = function() return ns.HotspotData or { spots = {}, quests = {} } end

---------------------------------------------------------------------------
-- Geometry
---------------------------------------------------------------------------
local function zoneSize()
    if ns.MapMini and ns.MapMini.ZoneSize then
        local w, h = ns.MapMini.ZoneSize(ASHENVALE)
        if w and h then return w, h end
    end
    return ZONE_W, ZONE_H
end

local function yards(x1, y1, x2, y2)
    local w, h = zoneSize()
    local dx, dy = (x1 - x2) * w, (y1 - y2) * h
    return math.sqrt(dx * dx + dy * dy)
end

-- Is (x, y) inside the polygon `a` (flat list x1, y1, x2, y2, ...)?
function PM.Inside(a, x, y)
    local n = #a / 2
    local inside = false
    local j = n
    for i = 1, n do
        local xi, yi, xj, yj = a[2 * i - 1], a[2 * i], a[2 * j - 1], a[2 * j]
        if (yi > y) ~= (yj > y) and x < (xj - xi) * (y - yi) / (yj - yi) + xi then inside = not inside end
        j = i
    end
    return inside
end

-- The hotspot whose area holds (x, y) on Ashenvale, or nil.
function PM.SpotAt(map, x, y)
    if map ~= ASHENVALE then return nil end
    for _, s in ipairs(D().spots) do
        if PM.Inside(s.area, x, y) then return s end
    end
end

function PM.Title(s)
    return s.name or table.concat(s.npcs, ", ")
end

---------------------------------------------------------------------------
-- The toggle
---------------------------------------------------------------------------
function PM.On() return ns.db and ns.db.patrolMode and true or false end

function PM.Set(on)
    ns.db.patrolMode = on and true or false
    ns.fire("SETTINGS", "patrolMode")
    if ns.MapWorld and ns.MapWorld.Refresh then ns.MapWorld.Refresh() end
    PM.UpdateButton()
end

---------------------------------------------------------------------------
-- Sightings: the record
---------------------------------------------------------------------------
local seen = {}            -- key -> { key, name, cls, level, map, x, y, at, by }
local sentAt, heardAt = {}, {}
local pending, flushing = {}, false
local stats = { seen = 0, sent = 0, recv = 0 }
local version = 0
local function changed() version = version + 1 end

local function prune()
    local t = now()
    local n = 0
    for k, r in pairs(seen) do
        if t - r.at > KEEP then seen[k] = nil else n = n + 1 end
    end
    if n > MAX_STORE then
        local list = {}
        for _, r in pairs(seen) do list[#list + 1] = r end
        table.sort(list, function(a, b) return a.at > b.at end)
        for i = MAX_STORE + 1, #list do seen[list[i].key] = nil end
    end
end

-- Sightings within `maxAge` (default KEEP), newest first.
function PM.Recent(maxAge, map)
    prune()
    local t = now()
    local list = {}
    for _, r in pairs(seen) do
        if t - r.at <= (maxAge or KEEP) and (not map or r.map == map) then list[#list + 1] = r end
    end
    table.sort(list, function(a, b) if a.at ~= b.at then return a.at > b.at end return a.key < b.key end)
    return list
end

-- Sightings drawn now, gathered into spots: { x, y, at (newest), list }.
-- Greedy, newest first: a sighting joins the first spot within GROUP yards.
function PM.Groups()
    local groups = {}
    for _, r in ipairs(PM.Recent(SHOW, ASHENVALE)) do
        local home
        for _, g in ipairs(groups) do
            if (g.dead or false) == (r.dead or false) and yards(g.x, g.y, r.x, r.y) <= GROUP then home = g; break end
        end
        if home then home.list[#home.list + 1] = r
        else groups[#groups + 1] = { x = r.x, y = r.y, at = r.at, list = { r }, dead = r.dead } end
    end
    -- each spot's trail: its member with the longest recent one
    local t = now()
    for _, g in ipairs(groups) do
        local best
        for _, r in ipairs(g.list) do
            local tr = r.trail
            if not r.dead and tr and #tr >= 2 and t - r.at <= TRAIL_AGE and (not best or #tr > #best) then best = tr end
        end
        g.trail = best
    end
    return groups
end

-- name, classFile, level of an enemy player unit, or nil.
function PM.ReadEnemy(unit)
    if ns.try(UnitIsPlayer, unit) ~= true then return end
    local fac, mine = ns.try(UnitFactionGroup, unit), ns.try(UnitFactionGroup, "player")
    if type(fac) ~= "string" or type(mine) ~= "string" or fac == mine then return end
    if fac ~= "Horde" and fac ~= "Alliance" then return end
    local first, last = ns.try(UnitName, unit)
    if type(first) ~= "string" or first == "" or first == UNKNOWNOBJECT or first == "Unknown" then return end
    if not ns.readable(first) then return end
    local name = first
    if type(last) == "string" and ns.readable(last) and last ~= "" then name = first .. " " .. last end
    local _, cls = ns.try(UnitClass, unit)
    local level = ns.try(UnitLevel, unit)
    if type(cls) ~= "string" or not ns.readable(cls) then cls = nil end
    if type(level) ~= "number" or not ns.readable(level) then level = nil end
    local dead = ns.try(UnitIsDeadOrGhost, unit) == true
    return name, cls, level, dead
end

-- Add (x, y) to r's trail: a new point once TRAIL_STEP yards from each of the
-- last three (two guildies watching from different spots don't zigzag it),
-- else the newest point is just refreshed. Old points go after TRAIL_AGE.
-- A jump no mount could make (beyond nameplate range plus epic-mount speed)
-- starts the trail over: two far-apart reports of one name aren't a path.
local function addPoint(r, map, x, y, t)
    if r.map ~= map then r.trail = nil end
    local lp = r.trail and r.trail[#r.trail]
    if lp and yards(lp.x, lp.y, x, y) > 60 + 20 * math.max(0, t - lp.at) then r.trail = nil end
    local tr = r.trail or {}
    r.trail = tr
    local near
    for i = #tr, math.max(1, #tr - 2), -1 do
        if yards(tr[i].x, tr[i].y, x, y) < TRAIL_STEP then near = tr[i]; break end
    end
    if near then near.at = t
    else tr[#tr + 1] = { x = x, y = y, at = t } end
    while #tr > TRAIL_POINTS or (#tr > 1 and t - tr[1].at > TRAIL_AGE) do table.remove(tr, 1) end
end
PM.AddPoint = addPoint

local flush

local function observe(unit)
    local map, x, y = ns.Position.ReadMine()
    if map ~= ASHENVALE or not (x and y) then return end
    local name, cls, level, dead = PM.ReadEnemy(unit)
    if not name then return end
    local key = ns.key(name)
    if not key then return end
    local t = now()
    local r = seen[key] or { key = key }
    if dead and r.dead and r.by == ns.meKey then return end   -- (a corpse I've reported stays where it fell)
    local flipped = (dead or false) ~= (r.dead or false)
    r.name, r.cls, r.level = name, cls or r.cls, level or r.level
    if dead then r.trail = nil else addPoint(r, map, x, y, t) end
    r.map, r.x, r.y, r.at, r.by, r.dead = map, x, y, t, ns.meKey, dead or nil
    seen[key] = r
    changed()
    stats.seen = stats.seen + 1
    if ns.db.shareSightings == false then return end
    if flipped then
        -- (dead now, or alive again: news, whatever was sent or heard)
    elseif sentAt[key] and t - sentAt[key] < RESEND then
        -- (a chase: send again once they're well away from where I last said)
        local far = r.sentX and yards(r.sentX, r.sentY, x, y) >= MOVED
        if not (far and t - sentAt[key] >= MOVED_EVERY) then return end
    end
    if not flipped and heardAt[key] and t - heardAt[key] < HEARD then return end
    pending[key] = true
    if not flushing then
        flushing = true
        ns.after(FLUSH, flush, "sightings send")
    end
end
PM.Observe = observe

-- Every few seconds: the nameplates, and my target and focus - a target held
-- through a chase fires no event, and enemy nameplates may be off.
local function scanPlates()
    local map = ns.Position.ReadMine()
    if map ~= ASHENVALE then return end
    observe("target")
    observe("focus")
    if not (C_NamePlate and C_NamePlate.GetNamePlates) then return end
    local plates = ns.try(C_NamePlate.GetNamePlates)
    if type(plates) ~= "table" then return end
    for _, plate in ipairs(plates) do
        local u = plate.namePlateUnitToken or (plate.UnitFrame and plate.UnitFrame.unit)
        if u then observe(u) end
    end
end

local CLASS_OK = "^[A-Z]+$"

flush = function()
    flushing = false
    local map, x, y = ns.Position.ReadMine()
    if not (map and x and y) then pending = {}; return end
    local entries = {}
    local t = now()
    for key in pairs(pending) do
        local r = seen[key]
        if r and (r.dead or not (heardAt[key] and t - heardAt[key] < HEARD)) then
            local cls = r.cls and r.cls:match(CLASS_OK) and r.cls or ""
            entries[#entries + 1] = ("%s:%s:%s%s"):format(ns.address(r.name) or key, cls, r.level or "", r.dead and ":D" or "")
            sentAt[key] = t
            r.sentX, r.sentY = x, y
        end
    end
    pending = {}
    table.sort(entries)
    local head = ("S|%d|%d|%.4f|%.4f|"):format(ns.Comm.PROTO, map, x, y)
    local cur, len = {}, #head
    local function send()
        if #cur == 0 then return end
        ns.Comm.Send({ "S", ns.Comm.PROTO, map, ("%.4f"):format(x), ("%.4f"):format(y), table.concat(cur, ",") }, "GUILD")
        stats.sent = stats.sent + 1
        cur, len = {}, #head
    end
    for _, e in ipairs(entries) do
        if #cur > 0 and (len + 1 + #e > 240 or #cur >= MAX_ENTRIES) then send() end
        cur[#cur + 1] = e
        len = len + #e + 1
    end
    send()
end

local function onS(f, sender, senderKey)
    local map, x, y = tonumber(f[3]), tonumber(f[4]), tonumber(f[5])
    if not (map and x and y and f[6]) or x < 0 or x > 1 or y < 0 or y > 1 then return end
    local t = now()
    local n = 0
    for item in f[6]:gmatch("[^,]+") do
        n = n + 1
        if n > MAX_ENTRIES then break end
        local name, cls, level, d = item:match("^([^:]+):([A-Z]*):(%-?%d*):?(D?)$")
        local key = ns.key(name)
        if key and key ~= ns.meKey and not ns.Roster.IsMember(key) then
            local r = seen[key] or { key = key }
            r.name = name:gsub("%-", " ")
            if cls ~= "" then r.cls = cls end
            if tonumber(level) then r.level = tonumber(level) end
            if d == "D" then r.trail = nil else addPoint(r, map, x, y, t) end
            r.map, r.x, r.y, r.at, r.by, r.dead = map, x, y, t, senderKey, d == "D" or nil
            seen[key] = r
            changed()
            heardAt[key] = t
            stats.recv = stats.recv + 1
        end
    end
end

---------------------------------------------------------------------------
-- Tooltips (game text: names, levels, class names, quest text)
---------------------------------------------------------------------------
local GREY = { 0.62, 0.62, 0.62 }

local function ago(secs)
    secs = math.max(0, math.floor(secs))
    if secs < 60 then return "<1 min" end
    return ("%d min"):format(math.floor(secs / 60))
end
PM.Ago = ago

local function className(cls)
    if not cls then return "" end
    return (LOCALIZED_CLASS_NAMES_MALE and LOCALIZED_CLASS_NAMES_MALE[cls]) or (cls:sub(1, 1) .. cls:sub(2):lower())
end

local function byName(key)
    if not key then return "?" end
    if key == ns.meKey then return ns.me or key end
    local m = ns.Roster.Get(key)
    return m and m.name or key
end

-- One line per Horde player: name (class colour), level and class, age.
local function sightingLines(tt, list, max)
    local t = now()
    max = max or 8
    for i, r in ipairs(list) do
        if i > max then tt:AddLine(("+%d"):format(#list - max), GREY[1], GREY[2], GREY[3]); break end
        local cr, cg, cb = ns.classColor(r.cls)
        local lvl = (r.level and r.level > 0) and (LEVEL and (LEVEL .. " ") or "") .. r.level or ""
        local left = r.name .. ((lvl ~= "" or r.cls) and ("  |cffbbbbbb" .. lvl .. (r.cls and (" " .. className(r.cls)) or "") .. "|r") or "")
        if r.dead then left = left .. "  |cff9d9d9d(" .. (DEAD or "Dead"):lower() .. ")|r" end
        tt:AddDoubleLine(left, ago(t - r.at), cr, cg, cb, GREY[1], GREY[2], GREY[3])
    end
end

-- Guildies (with the addon) whose position is inside a hotspot now.
local function guildiesIn(s)
    local names = {}
    for key, g in pairs(ns.Position.All()) do
        if key ~= ns.meKey and g.map == ASHENVALE and g.x and g.y and PM.Inside(s.area, g.x, g.y) then
            local m = ns.Roster.Get(key)
            names[#names + 1] = m and m.name or key
        end
    end
    local me = ns.Position.Me and ns.Position.Me()
    if me and me.map == ASHENVALE and me.x and me.y and PM.Inside(s.area, me.x, me.y) then
        names[#names + 1] = ns.me
    end
    table.sort(names)
    return names
end
PM.GuildiesIn = guildiesIn

function PM.SpotTooltip(tt, s)
    tt:AddLine(PM.Title(s), 1, 0.82, 0)
    if s.name then tt:AddLine(table.concat(s.npcs, ", "), GREY[1], GREY[2], GREY[3], true) end
    for _, q in ipairs(D().quests) do
        if PM.Inside(s.area, q.x, q.y) then tt:AddLine("! " .. q.name, RED[1], 0.35, 0.25) end
    end
    local names = guildiesIn(s)
    if #names > 0 then
        tt:AddLine(" ")
        tt:AddLine((ns.GUILD or "Moonwardens") .. ": " .. table.concat(names, ", "), 0.25, 1, 0.25, true)
    end
    local horde = {}
    for _, r in ipairs(PM.Recent(SHOW, ASHENVALE)) do
        if PM.Inside(s.area, r.x, r.y) then horde[#horde + 1] = r end
    end
    if #horde > 0 then
        tt:AddLine(" ")
        sightingLines(tt, horde, 6)
    end
end

function PM.QuestTooltip(tt, q)
    tt:AddDoubleLine("! " .. q.name, (LEVEL and (LEVEL .. " ") or "") .. q.level, RED[1], 0.35, 0.25, GREY[1], GREY[2], GREY[3])
    if q.sub then tt:AddLine(q.sub, 1, 0.82, 0) end
    tt:AddLine(q.text, 1, 1, 1, true)
end

function PM.GroupTooltip(tt, g)
    sightingLines(tt, g.list, 10)
    local by = {}
    for _, r in ipairs(g.list) do by[byName(r.by)] = true end
    local list = {}
    for n in pairs(by) do list[#list + 1] = n end
    table.sort(list)
    tt:AddLine(table.concat(list, ", "), GREY[1], GREY[2], GREY[3], true)
end

---------------------------------------------------------------------------
-- World map drawing (on MapWorld's root, like the guildie dots)
---------------------------------------------------------------------------
local W = { marks = {}, quests = {}, pins = {}, shown = {}, areas = {}, lines = {}, arrows = {}, segs = {}, arrowAt = {} }

local function newMark(root)
    local f = ns.NewFrame("Frame", root)
    f:SetSize(MARK_SIZE, MARK_SIZE)
    f.tex = f:CreateTexture(nil, "OVERLAY")
    f.tex:SetAllPoints()
    f.tex:SetTexture(MEDIA .. "hotspot")
    f.kind = "spot"
    return f
end

local function newQuest(root)
    local f = ns.NewFrame("Frame", root)
    f:SetSize(QUEST_SIZE, QUEST_SIZE)
    f.shadow = f:CreateTexture(nil, "ARTWORK", nil, 1)
    f.shadow:SetTexture(QUEST_ICON); f.shadow:SetPoint("TOPLEFT", 1, -1); f.shadow:SetPoint("BOTTOMRIGHT", 1, -1)
    f.shadow:SetVertexColor(0, 0, 0, 0.9)
    f.tex = f:CreateTexture(nil, "ARTWORK", nil, 2)
    f.tex:SetTexture(QUEST_ICON); f.tex:SetAllPoints()
    f.tex:SetVertexColor(RED[1], RED[2], RED[3], 1)      -- (the yellow "!" tinted red)
    f.kind = "quest"
    return f
end

-- A sighting pin: black outline, then a dark red disc (groups, unknown
-- class) or the class icon cut round, then the red ring, then the count.
local function newPin(root)
    local f = ns.NewFrame("Frame", root)
    f:SetSize(PIN_SIZE, PIN_SIZE)
    f.outline = f:CreateTexture(nil, "ARTWORK", nil, 1)
    f.outline:SetTexture(CIRCLE); f.outline:SetPoint("TOPLEFT", -1, 1); f.outline:SetPoint("BOTTOMRIGHT", 1, -1)
    f.outline:SetVertexColor(0, 0, 0, 0.9)
    f.fill = f:CreateTexture(nil, "ARTWORK", nil, 2)
    f.fill:SetTexture(CIRCLE); f.fill:SetAllPoints()
    f.fill:SetVertexColor(0.22, 0.02, 0.01, 0.95)
    f.icon = f:CreateTexture(nil, "ARTWORK", nil, 3)
    f.icon:SetTexture(CLASS_ICONS)
    f.icon:SetPoint("TOPLEFT", 1, -1); f.icon:SetPoint("BOTTOMRIGHT", -1, 1)
    pcall(function()
        local m = f:CreateMaskTexture()
        m:SetTexture(CIRCLE, "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
        m:SetAllPoints(f.icon)
        f.icon:AddMaskTexture(m)
    end)
    f.ring = f:CreateTexture(nil, "ARTWORK", nil, 4)
    f.ring:SetTexture(MEDIA .. "ring"); f.ring:SetAllPoints()
    f.ring:SetVertexColor(RED[1], RED[2], RED[3], 1)
    f.count = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    f.count:SetPoint("CENTER", 0, 0)
    f.count:SetTextColor(1, 0.85, 0.8)
    f.kind = "pin"
    return f
end

-- Show a spot on its pin: one player with a known class gets the icon.
local function setPin(f, g)
    local one = #g.list == 1 and g.list[1]
    local tc = one and one.cls and CLASS_ICON_TCOORDS and CLASS_ICON_TCOORDS[one.cls]
    if g.dead then
        f.icon:SetTexture(SKULL)
        f.icon:SetTexCoord(0, 1, 0, 1)
        f.icon:Show()
        f.count:SetText(#g.list > 1 and #g.list or "")
        f.count:ClearAllPoints(); f.count:SetPoint("BOTTOMRIGHT", 4, -3)   -- (the skull keeps the middle)
        return
    end
    f.icon:SetTexture(CLASS_ICONS)
    f.count:ClearAllPoints(); f.count:SetPoint("CENTER", 0, 0)
    if tc then
        local l, r, t, b = tc[1], tc[2], tc[3], tc[4]
        local ix, iy = (r - l) * 0.06, (b - t) * 0.06      -- (in from the icon's own rim)
        f.icon:SetTexCoord(l + ix, r - ix, t + iy, b - iy)
        f.icon:Show()
    else
        f.icon:Hide()
    end
    f.count:SetText(#g.list > 1 and #g.list or "")
end

-- Trails: a pool of segment pairs (black under red) and arrowheads, on one
-- frame under the pins. W.segs / W.arrowAt keep map fractions for re-zooms.
local function trailFrame(root)
    if not W.trails then
        W.trails = ns.NewFrame("Frame", root)
        W.trails:SetAllPoints(root)
    end
    if W.trails:GetParent() ~= root then W.trails:SetParent(root); W.trails:SetAllPoints(root) end
    W.trails:SetFrameLevel(root:GetFrameLevel() + 4)
    return W.trails
end

local function segment(i)
    local sg = W.lines[i]
    if sg then return sg end
    local fr = W.trails
    if not fr.CreateLine then return end
    local sh = fr:CreateLine(nil, "ARTWORK", nil, 1)
    local ln = fr:CreateLine(nil, "ARTWORK", nil, 2)
    if not (sh and ln) then return end
    sh:SetColorTexture(0, 0, 0, 1); sh:SetThickness(3.5)
    ln:SetColorTexture(RED[1], RED[2], RED[3], 1); ln:SetThickness(1.8)
    sg = { sh = sh, ln = ln }
    W.lines[i] = sg
    return sg
end

local function arrow(i)
    local a = W.arrows[i]
    if a then return a end
    a = W.trails:CreateTexture(nil, "ARTWORK", nil, 3)
    a:SetTexture(MEDIA .. "arrow")
    a:SetSize(ARROW_SIZE, ARROW_SIZE)
    a:SetVertexColor(RED[1], RED[2], RED[3], 1)
    W.arrows[i] = a
    return a
end

local atan2 = math.atan2 or math.atan

local function placeTrails()
    local w, h, root = W.w, W.h, W.root
    for _, sg in ipairs(W.segs) do
        local x1, y1, x2, y2 = sg.x1 * w, -sg.y1 * h, sg.x2 * w, -sg.y2 * h
        for _, ln in ipairs({ sg.l.sh, sg.l.ln }) do
            ln:SetStartPoint("TOPLEFT", root, x1, y1)
            ln:SetEndPoint("TOPLEFT", root, x2, y2)
        end
    end
    for _, at in ipairs(W.arrowAt) do
        local dx, dy = (at.x - at.px) * w, (at.y - at.py) * h      -- (screen pixels, y down)
        local d = math.sqrt(dx * dx + dy * dy)
        if d > 0 then
            local ux, uy = dx / d, dy / d
            local off = PIN_SIZE / 2 + ARROW_SIZE / 2
            at.tex:ClearAllPoints()
            at.tex:SetPoint("CENTER", root, "TOPLEFT", at.x * w + ux * off, -(at.y * h + uy * off))
            at.tex:SetRotation(atan2(-dy, dx))
            at.tex:Show()
        else
            at.tex:Hide()
        end
    end
end

-- The trails of the newest MAX_TRAILS spots seen within TRAIL_AGE. Each runs
-- through its points to the pin; older segments are fainter.
local function drawTrails(groups, root, t)
    trailFrame(root)
    W.segs, W.arrowAt = {}, {}
    local nl, na = 0, 0
    for _, g in ipairs(groups) do
        if na >= MAX_TRAILS then break end
        local tr = g.trail
        if tr and t - g.at <= TRAIL_AGE then
            local pts = {}
            for _, p in ipairs(tr) do pts[#pts + 1] = p end
            local last = pts[#pts]
            if yards(last.x, last.y, g.x, g.y) >= 1 then pts[#pts + 1] = { x = g.x, y = g.y, at = g.at } end
            if #pts >= 2 then
                local fade = math.max(0.2, 1 - 0.8 * (t - g.at) / SHOW)
                for i = 1, #pts - 1 do
                    local sg = segment(nl + 1)
                    if not sg then break end
                    nl = nl + 1
                    local f = 0.25 + 0.75 * i / (#pts - 1)
                    sg.sh:SetAlpha(0.5 * fade * f); sg.ln:SetAlpha(fade * f)
                    sg.sh:Show(); sg.ln:Show()
                    W.segs[#W.segs + 1] = { l = sg, x1 = pts[i].x, y1 = pts[i].y, x2 = pts[i + 1].x, y2 = pts[i + 1].y }
                end
                na = na + 1
                local a = arrow(na)
                a:SetAlpha(fade)
                local p = pts[#pts - 1]
                W.arrowAt[#W.arrowAt + 1] = { tex = a, x = g.x, y = g.y, px = p.x, py = p.y }
            end
        end
    end
    for i = nl + 1, #W.lines do W.lines[i].sh:Hide(); W.lines[i].ln:Hide() end
    for i = na + 1, #W.arrows do W.arrows[i]:Hide() end
    placeTrails()
end

local function hideTrails()
    for _, sg in ipairs(W.lines) do sg.sh:Hide(); sg.ln:Hide() end
    for _, a in ipairs(W.arrows) do a:Hide() end
    W.segs, W.arrowAt = {}, {}
end

-- The area of a hotspot, drawn on hover: a red outline over a black one (Line
-- objects) and a light red wash (horizontal strips, the polygon being convex).
local function buildArea(root, s)
    local a = { s = s, lines = {}, shadows = {}, strips = {} }
    a.frame = ns.NewFrame("Frame", root)
    a.frame:SetAllPoints(root)
    local n = #s.area / 2
    if a.frame.CreateLine then
        for i = 1, n do
            local sh = a.frame:CreateLine(nil, "ARTWORK", nil, 1)
            local ln = a.frame:CreateLine(nil, "ARTWORK", nil, 2)
            if not (sh and ln) then break end
            sh:SetColorTexture(0, 0, 0, 0.6); sh:SetThickness(4)
            ln:SetColorTexture(RED[1], RED[2], RED[3], 1); ln:SetThickness(2)
            a.shadows[i], a.lines[i] = sh, ln
        end
    end
    for i = 1, FILL_STRIPS do
        local t = a.frame:CreateTexture(nil, "BORDER")
        t:SetColorTexture(1, 0.12, 0.04, 0.2)
        a.strips[i] = t
    end
    a.frame:Hide()
    return a
end

-- The x range of a convex polygon at height y (map fractions), or nil.
local function span(p, y)
    local lo, hi
    local n = #p / 2
    for i = 1, n do
        local j = i % n + 1
        local x1, y1, x2, y2 = p[2 * i - 1], p[2 * i], p[2 * j - 1], p[2 * j]
        if (y1 <= y and y <= y2) or (y2 <= y and y <= y1) then
            local x = (y1 == y2) and x1 or (x1 + (y - y1) * (x2 - x1) / (y2 - y1))
            lo = lo and math.min(lo, x) or x
            hi = hi and math.max(hi, x) or x
        end
    end
    return lo, hi
end
PM.Span = span

local function placeArea(a, root, w, h)
    local p = a.s.area
    local n = #p / 2
    for i = 1, #a.lines do
        local j = i % n + 1
        local x1, y1, x2, y2 = p[2 * i - 1] * w, -p[2 * i] * h, p[2 * j - 1] * w, -p[2 * j] * h
        for _, ln in ipairs({ a.shadows[i], a.lines[i] }) do
            ln:SetStartPoint("TOPLEFT", root, x1, y1)
            ln:SetEndPoint("TOPLEFT", root, x2, y2)
        end
    end
    local top, bot = 1, 0
    for i = 2, #p, 2 do top = math.min(top, p[i]); bot = math.max(bot, p[i]) end
    local step = (bot - top) / FILL_STRIPS
    for i, t in ipairs(a.strips) do
        local y0 = top + (i - 1) * step
        local lo, hi = span(p, y0 + step / 2)
        t:ClearAllPoints()
        if lo and hi > lo then
            t:SetPoint("TOPLEFT", root, "TOPLEFT", lo * w, -y0 * h)
            t:SetSize(math.max(0.5, (hi - lo) * w), math.max(0.5, step * h))
            t:Show()
        else
            t:Hide()
        end
    end
end

local function showArea(s)
    for id, a in pairs(W.areas) do
        if id ~= (s and s.id) and a.frame:IsShown() then a.frame:Hide() end
    end
    if not s or not W.root then return end
    local a = W.areas[s.id]
    if not a then a = buildArea(W.root, s); W.areas[s.id] = a end
    if W.w then placeArea(a, W.root, W.w, W.h) end
    a.frame:Show()
end

local function place(f)
    f:ClearAllPoints()
    f:SetPoint("CENTER", W.root, "TOPLEFT", f.fx * W.w, -f.fy * W.h)
end

function PM.HideWorld()
    for _, list in ipairs({ W.marks, W.quests, W.pins }) do
        for _, f in ipairs(list) do f:Hide(); f.item = nil end
    end
    showArea(nil)
    hideTrails()
    W.shown, W.hot = {}, nil
    if W.tip and GameTooltip:GetOwner() == W.tip.owner then GameTooltip:Hide() end
    W.tip = nil
end

function PM.DrawWorld(root, map, w, h)
    if not (PM.On() and root and map == ASHENVALE and w and h) then PM.HideWorld(); return end
    W.root, W.w, W.h = root, w, h
    local shown = {}
    local function put(list, i, make, item, x, y, level)
        local f = list[i]
        if not f then f = make(root); list[i] = f end
        f:SetFrameLevel(root:GetFrameLevel() + level)
        f.item, f.fx, f.fy = item, x, y
        place(f)
        f:Show()
        shown[#shown + 1] = f
        return f
    end
    local data = D()
    for i, s in ipairs(data.spots) do
        local f = put(W.marks, i, newMark, s, s.x, s.y, 4)
        f.tex:SetTexture(MEDIA .. (W.hot == s and "hotspot_hot" or "hotspot"))
    end
    for i, q in ipairs(data.quests) do put(W.quests, i, newQuest, q, q.x, q.y, 3) end
    local groups = PM.Groups()
    local t = now()
    for i, g in ipairs(groups) do
        local f = put(W.pins, i, newPin, g, g.x, g.y, 5)
        f:SetAlpha(math.max(0.2, 1 - 0.8 * (t - g.at) / SHOW))
        setPin(f, g)
    end
    for i = #groups + 1, #W.pins do W.pins[i]:Hide(); W.pins[i].item = nil end
    drawTrails(groups, root, t)
    W.shown = shown
    if W.hot then showArea(W.hot) end
end

-- After a zoom (MapWorld's root resized).
function PM.PlaceWorld(w, h)
    if not W.root or not (w and h) then return end
    W.w, W.h = w, h
    for _, f in ipairs(W.shown) do if f.fx then place(f) end end
    placeTrails()
    for _, a in pairs(W.areas) do if a.frame:IsShown() then placeArea(a, W.root, w, h) end end
end

-- What's under the cursor among the shown frames: the nearest one.
local function underCursor()
    local cx, cy = GetCursorPosition()
    local best, bestD
    for _, f in ipairs(W.shown) do
        if f:IsShown() and f.item then
            local x, y = f:GetCenter()
            local sc = f:GetEffectiveScale()
            if x and y and sc and sc > 0 then
                local dx, dy = cx / sc - x, cy / sc - y
                local d = dx * dx + dy * dy
                local r = f:GetWidth() / 2 + 1
                if d <= r * r and (not bestD or d < bestD) then best, bestD = f, d end
            end
        end
    end
    return best
end

local function setHot(s)
    if W.hot == s then return end
    W.hot = s
    for _, f in ipairs(W.marks) do
        if f.item then f.tex:SetTexture(MEDIA .. (f.item == s and "hotspot_hot" or "hotspot")) end
    end
    showArea(s)
end

-- Hover on the world map, from MapWorld.Hover every frame. `active`: the
-- cursor is on the map and no guildie dot or game pin has the tooltip.
-- Returns true while it shows a tooltip.
function PM.WorldHover(active)
    local f = active and PM.On() and W.root and underCursor() or nil
    if not f then
        setHot(nil)
        if W.tip and GameTooltip:GetOwner() == W.tip.owner then GameTooltip:Hide() end
        W.tip = nil
        return false
    end
    setHot(f.kind == "spot" and f.item or nil)
    if W.tip and W.tip.item == f.item and W.tip.ver == version and GameTooltip:IsShown()
            and GameTooltip:GetOwner() == f then return true end
    GameTooltip:SetOwner(f, "ANCHOR_RIGHT")
    if f.kind == "spot" then PM.SpotTooltip(GameTooltip, f.item)
    elseif f.kind == "quest" then PM.QuestTooltip(GameTooltip, f.item)
    else PM.GroupTooltip(GameTooltip, f.item) end
    GameTooltip:Show()
    W.tip = { owner = f, item = f.item, ver = version }
    return true
end

---------------------------------------------------------------------------
-- The toggle button, on the world map while it shows Ashenvale
---------------------------------------------------------------------------
local button

function PM.UpdateButton(map)
    if not button then return end
    if map ~= nil then button.map = map end
    local show = button.map == ASHENVALE and not ns.db.mapKill
    button:SetShown(show)
    if not show then return end
    local on = PM.On()
    button.icon:SetTexture(MEDIA .. "hotspot")
    button.icon:SetDesaturated(not on)
    button.icon:SetAlpha(on and 1 or 0.75)
    button.label:SetText(on and "Patrol mode: on" or "Patrol mode")
    button.label:SetTextColor(on and 1 or 0.8, on and 0.82 or 0.8, on and 0 or 0.8)
end

function PM.BuildButton(parent)
    if button then
        if button:GetParent() ~= parent then button:SetParent(parent) end
        return button
    end
    button = ns.NewFrame("Button", parent)
    button:SetSize(130, 26)
    -- (top-right, left of Overlord's marker in the corner: the bottom-left
    -- has the coordinates and Overlord's button)
    button:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -56, -8)
    button.bg = button:CreateTexture(nil, "BACKGROUND")
    button.bg:SetAllPoints()
    button.bg:SetColorTexture(0, 0, 0, 0.6)
    button.icon = button:CreateTexture(nil, "ARTWORK")
    button.icon:SetSize(20, 20)
    button.icon:SetPoint("LEFT", 4, 0)
    button.label = button:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    button.label:SetPoint("LEFT", button.icon, "RIGHT", 4, 0)
    button:SetScript("OnClick", ns.guard(function() PM.Set(not PM.On()) end, "patrol mode button"))
    button:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:AddLine("Patrol mode", 1, 0.82, 0)
        GameTooltip:AddLine("Hotspots, Horde quests and Horde sightings in Ashenvale.", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    button:SetScript("OnLeave", function(self) if GameTooltip:GetOwner() == self then GameTooltip:Hide() end end)
    button.map = nil
    PM.UpdateButton()
    return button
end

---------------------------------------------------------------------------
-- Startup
---------------------------------------------------------------------------
ns.onLogin(function()
    ns.Comm.handlers.S = onS
    ns:On("NAME_PLATE_UNIT_ADDED", function(unit) observe(unit) end)
    ns:On("UPDATE_MOUSEOVER_UNIT", function() observe("mouseover") end)
    ns:On("PLAYER_TARGET_CHANGED", function() observe("target") end)
    ns.every(3, scanPlates, "sightings plates")
end, "patrol mode")

function PM.Stats() return stats end
function PM.Debug() return seen, W, sentAt, heardAt end
