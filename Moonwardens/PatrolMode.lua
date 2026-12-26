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
--   S|1|map|x|y|Name-Surname:CLASS:level,...
-- Each player is sent at most once a minute, and not while a guildie
-- reported them in the last 30 s. Kept 30 min, drawn for 15, fading with
-- age, one pin per spot. Recorded and shared whether or not the mode is on.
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
local ZONE_W, ZONE_H = 5766, 3843   -- Ashenvale in yards (fallback when MapMini can't say)

local MEDIA = "Interface\\AddOns\\Moonwardens\\media\\"
local CIRCLE = "Interface\\CHARACTERFRAME\\TempPortraitAlphaMaskSmall"
local QUEST_ICON = "Interface\\GossipFrame\\AvailableQuestIcon"
local MARK_SIZE, QUEST_SIZE, PIN_SIZE = 20, 18, 11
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
            if yards(g.x, g.y, r.x, r.y) <= GROUP then home = g; break end
        end
        if home then home.list[#home.list + 1] = r
        else groups[#groups + 1] = { x = r.x, y = r.y, at = r.at, list = { r } } end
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
    return name, cls, level
end

local flush

local function observe(unit)
    local map, x, y = ns.Position.ReadMine()
    if map ~= ASHENVALE or not (x and y) then return end
    local name, cls, level = PM.ReadEnemy(unit)
    if not name then return end
    local key = ns.key(name)
    if not key then return end
    local t = now()
    local r = seen[key] or { key = key }
    r.name, r.cls, r.level = name, cls or r.cls, level or r.level
    r.map, r.x, r.y, r.at, r.by = map, x, y, t, ns.meKey
    seen[key] = r
    changed()
    stats.seen = stats.seen + 1
    if ns.db.shareSightings == false then return end
    if sentAt[key] and t - sentAt[key] < RESEND then
        -- (a chase: send again once they're well away from where I last said)
        local far = r.sentX and yards(r.sentX, r.sentY, x, y) >= MOVED
        if not (far and t - sentAt[key] >= MOVED_EVERY) then return end
    end
    if heardAt[key] and t - heardAt[key] < HEARD then return end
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
        if r and not (heardAt[key] and t - heardAt[key] < HEARD) then
            local cls = r.cls and r.cls:match(CLASS_OK) and r.cls or ""
            entries[#entries + 1] = ("%s:%s:%s"):format(ns.address(r.name) or key, cls, r.level or "")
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
        local name, cls, level = item:match("^([^:]+):([A-Z]*):(%-?%d*)$")
        local key = ns.key(name)
        if key and key ~= ns.meKey and not ns.Roster.IsMember(key) then
            local r = seen[key] or { key = key }
            r.name = name:gsub("%-", " ")
            if cls ~= "" then r.cls = cls end
            if tonumber(level) then r.level = tonumber(level) end
            r.map, r.x, r.y, r.at, r.by = map, x, y, t, senderKey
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
local W = { marks = {}, quests = {}, pins = {}, shown = {}, areas = {} }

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

local function newPin(root)
    local f = ns.NewFrame("Frame", root)
    f:SetSize(PIN_SIZE, PIN_SIZE)
    f.outline = f:CreateTexture(nil, "ARTWORK", nil, 1)
    f.outline:SetTexture(CIRCLE); f.outline:SetAllPoints(); f.outline:SetVertexColor(0, 0, 0, 0.9)
    f.fill = f:CreateTexture(nil, "ARTWORK", nil, 2)
    f.fill:SetTexture(CIRCLE)
    f.fill:SetPoint("TOPLEFT", 1.5, -1.5); f.fill:SetPoint("BOTTOMRIGHT", -1.5, 1.5)
    f.fill:SetVertexColor(0.92, 0.12, 0.08, 1)
    f.count = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    f.count:SetPoint("LEFT", f, "RIGHT", 1, 0)
    f.count:SetTextColor(1, 0.35, 0.25)
    f.kind = "pin"
    return f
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
        f.count:SetText(#g.list > 1 and #g.list or "")
    end
    for i = #groups + 1, #W.pins do W.pins[i]:Hide(); W.pins[i].item = nil end
    W.shown = shown
    if W.hot then showArea(W.hot) end
end

-- After a zoom (MapWorld's root resized).
function PM.PlaceWorld(w, h)
    if not W.root or not (w and h) then return end
    W.w, W.h = w, h
    for _, f in ipairs(W.shown) do if f.fx then place(f) end end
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
