-- PatrolsUI: the Patrols tab on the guild window, the tracker by the
-- minimap while I'm out, "Still on patrol?", and sign-up reminders.
-- The record and the session are Patrols.lua; this only draws them.
--
-- The tab: a strip on top (Start Patrol, or the timer and End Patrol;
-- who's out now, hover for where; the auto-join box; this week in hours).
-- Under it, a week strip and the picked day's half hours: solid names
-- patrolled, a green dot is out now, dashed is signed up ahead, faded dashed
-- signed up and didn't come. "+ sign up" on a half hour to come (drag down
-- the rows for a longer one).
local _, ns = ...
local P = ns.Patrols
local PUI = {}
ns.PatrolsUI = PUI

local PAGE = 3                -- UI page index (Stats 1, Leaderboard 5, Settings 9)
local ROW_H = 24
local CHIP_H = 18
local GOLD = { 1, 0.82, 0 }
local GREEN = { 0.25, 1, 0.25 }
local AMBER = { 1, 0.65, 0.15 }
local GREY = { 0.6, 0.6, 0.6 }
local DIM = { 0.45, 0.45, 0.45 }

local page                    -- the page frame, once built
local state = { day = nil, scrollFor = nil }

---------------------------------------------------------------------------
-- Small helpers
---------------------------------------------------------------------------
local function font(fs, name, fallback)
    local obj = _G[name] or _G[fallback or "GameFontHighlight"]
    if obj then fs:SetFontObject(obj) end
    return fs
end

local function text(parent, fontName, color, justify, layer)
    local fs = parent:CreateFontString(nil, layer or "OVERLAY")
    font(fs, fontName or "GameFontHighlight")
    if color then fs:SetTextColor(color[1], color[2], color[3]) end
    fs:SetJustifyH(justify or "LEFT")
    return fs
end

local function bump(fs, n)
    local path, size, flags = fs:GetFont()
    if path and size then fs:SetFont(path, size + (n or 2), flags) end
    return fs
end

-- A card: a dark panel with the tooltip's border.
local function card(parent)
    local c = CreateFrame("Frame", nil, parent, "BackdropTemplate")
    if c.SetBackdrop then
        c:SetBackdrop({
            bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
            edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            tile = true, tileSize = 16, edgeSize = 14,
            insets = { left = 3, right = 3, top = 3, bottom = 3 },
        })
        c:SetBackdropColor(0.02, 0.02, 0.03, 0.72)
        c:SetBackdropBorderColor(0.55, 0.45, 0.25, 0.9)
    end
    return c
end

-- A heading: gold over a thin line, as the Badges tab's.
local function heading(parent, label, x, y)
    local h = bump(text(parent, "Game15Font_Shadow", GOLD))
    h:SetPoint("TOPLEFT", x or 12, y or -10)
    h:SetText(label)
    h.line = parent:CreateTexture(nil, "ARTWORK")
    h.line:SetColorTexture(0.55, 0.45, 0.2, 0.6)
    h.line:SetHeight(1)
    h.line:SetPoint("TOPLEFT", h, "BOTTOMLEFT", 0, -4)
    h.line:SetPoint("RIGHT", parent, "RIGHT", -12, 0)
    return h
end

-- The green "out now" dot.
local function dot(parent, size, color)
    local d = parent:CreateTexture(nil, "OVERLAY")
    d:SetSize(size or 8, size or 8)
    d:SetTexture("Interface\\COMMON\\Indicator-Green")
    if color then d:SetVertexColor(color[1], color[2], color[3]) end
    return d
end

-- A guildie as people read them: their RP name if that's on, else the
-- roster's; their colour likewise.
local function fullName(key)
    if not key then return "?" end
    if key == ns.meKey and ns.me then
        local rp = ns.RP and ns.RP.Name(key)
        return rp or (ns.me:gsub("%-", " "))
    end
    local rp = ns.RP and ns.RP.Name(key)
    if rp then return rp end
    local m = ns.Roster.Get(key)
    if m and m.name then return (m.name:gsub("%-", " ")) end
    return (key:gsub("(%a)([%w']*)", function(a, b) return a:upper() .. b end))
end
local function shortName(key) return (fullName(key):match("^(%S+)")) or "?" end
local function colorOf(key)
    local r, g, b
    if ns.RP then r, g, b = ns.RP.Color(key) end   -- (not `ns.RP and ...`: that keeps only r)
    if r then return r, g, b end
    local m = ns.Roster.Get(key)
    if key == ns.meKey and not m then return ns.classColor(select(2, ns.try(UnitClass, "player"))) end
    return ns.classColor(m and m.classFile)
end
PUI.FullName, PUI.ShortName, PUI.ColorOf = fullName, shortName, colorOf

-- The realm's clock (Central), as the player's clock settings show times.
local function military()
    local v = ns.try(GetCVar, "timeMgrUseMilitaryTime")
    return v == "1" or v == 1 or v == true
end
-- The tab's clock: the realm's (server time), or mine if Settings says so
-- (db.patrolLocalTime, Kira 12-27). Display only: the record and the
-- credit stay realm time. A local offset off the half hour (UTC+5:45) can't
-- line up with the half hours: server time then.
local function localOffset(t)
    t = t or time()
    local u, l = date("!*t", t), date("*t", t)
    if type(u) ~= "table" or type(l) ~= "table" then return nil end
    u.isdst = l.isdst
    local off = t - time(u)
    if off % 1800 ~= 0 then return nil end
    return off
end
local function usingLocal() return ns.db.patrolLocalTime == true and localOffset() ~= nil end
local function viewOff()
    if usingLocal() then return localOffset() end
    return P.Offset()
end
PUI.ViewOffset = viewOff

local function hm(t)
    local s = t + viewOff()
    if military() then return date("!%H:%M", s) end
    local out = date("!%I:%M %p", s):gsub("^0", "")
    return out
end
PUI.HM = hm
local function dayName(d, fmt) return (date("!" .. (fmt or "%A, %B %d"), d * 86400):gsub(" 0(%d)", " %1")) end

-- 1:05 for an hour and five minutes; 0:14 for fourteen minutes.
local function clock(secs)
    secs = math.max(0, math.floor(secs or 0))
    return ("%d:%02d"):format(math.floor(secs / 3600), math.floor(secs % 3600 / 60))
end
PUI.Clock = clock

local function plural(n, one, many) return ("%d %s"):format(n, n == 1 and one or (many or one .. "s")) end

local function tip(owner, lines, anchor)
    GameTooltip:SetOwner(owner, anchor or "ANCHOR_RIGHT")
    for i, l in ipairs(lines) do
        if type(l) == "table" then GameTooltip:AddLine(l[1], l[2] or 1, l[3] or 1, l[4] or 1, l[5])
        elseif i == 1 then GameTooltip:AddLine(l, 1, 0.82, 0)
        else GameTooltip:AddLine(l, 0.85, 0.85, 0.85, true) end
    end
    GameTooltip:Show()
end
local function untip() GameTooltip:Hide() end

local function autoJoinOn() return ns.db.patrolAutoJoin ~= false end

---------------------------------------------------------------------------
-- What a day's half hours hold: block -> list of { who, kind, sign, secs }.
-- kind: "out" (out now), "done" (counts), "part" (out, under 15 min),
-- "plan" (signed up, to come), "noshow" (signed up, never came).
---------------------------------------------------------------------------
local ORDER = { out = 1, done = 2, part = 3, plan = 4, noshow = 5 }

function PUI.DayBlocks(d)
    local off = viewOff()
    local from = P.DayStart(d, off)
    local to = from + 86400
    local t = P.Now()
    local nowBlock = P.BlockOf(t, off)
    local cov = P.Coverage(from, to, off)
    local outNow = {}
    for _, s in ipairs(P.OutNow()) do outNow[s.who] = s end
    local blocks = {}
    local function put(b, who, kind, extra)
        blocks[b] = blocks[b] or {}
        local list = blocks[b]
        for _, x in ipairs(list) do
            if x.who == who then
                if ORDER[kind] < ORDER[x.kind] then x.kind = kind end
                if extra and extra.sign then x.sign = extra.sign end
                return
            end
        end
        local e = { who = who, kind = kind, secs = cov[who] and cov[who][b] or 0 }
        if extra then for k, v in pairs(extra) do e[k] = v end end
        list[#list + 1] = e
    end
    for who, bl in pairs(cov) do
        for b, secs in pairs(bl) do
            if secs >= P.COUNTS then put(b, who, "done")
            elseif secs > 0 then put(b, who, "part") end
        end
    end
    if P.DayOf(t, off) == d then
        for who in pairs(outNow) do put(nowBlock, who, "out") end
    end
    for _, s in ipairs(P.Signs(from, to)) do
        local b = P.BlockOf(math.max(s.from, from), off)
        local last = P.BlockOf(math.min(s.to, to) - 1, off)
        while b <= last do
            local has = cov[s.who] and (cov[s.who][b] or 0) > 0
            if b >= nowBlock then put(b, s.who, "plan", { sign = s })
            elseif not has then put(b, s.who, "noshow", { sign = s }) end
            b = b + 1
        end
    end
    for _, list in pairs(blocks) do
        table.sort(list, function(a, b)
            if ORDER[a.kind] ~= ORDER[b.kind] then return ORDER[a.kind] < ORDER[b.kind] end
            return shortName(a.who) < shortName(b.who)
        end)
    end
    return blocks, P.BlockOf(from, off), nowBlock
end

-- Per hour of a day, how many guildies patrolled (the busier half hour).
local function dayHours(d, cov, off)
    local first = P.BlockOf(P.DayStart(d, off), off)
    local hours = {}
    for h = 0, 23 do
        local best = 0
        for k = 0, 1 do
            local n = 0
            for _, bl in pairs(cov) do if (bl[first + h * 2 + k] or 0) >= P.COUNTS then n = n + 1 end end
            if n > best then best = n end
        end
        hours[h] = best
    end
    return hours
end

---------------------------------------------------------------------------
-- Chips: a name in a pill. Solid, dashed, or faded dashed.
---------------------------------------------------------------------------
local DASH, GAP = 4, 3

local function newChip(parent)
    local c = CreateFrame("Button", nil, parent)
    c:SetHeight(CHIP_H)
    c:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    c.bg = c:CreateTexture(nil, "BACKGROUND")
    c.bg:SetPoint("TOPLEFT", 1, -1); c.bg:SetPoint("BOTTOMRIGHT", -1, 1)
    c.edges = {}
    for i, p in ipairs({ { "TOPLEFT", "TOPRIGHT" }, { "BOTTOMLEFT", "BOTTOMRIGHT" } }) do
        local e = c:CreateTexture(nil, "BORDER")
        e:SetHeight(1); e:SetPoint(p[1]); e:SetPoint(p[2])
        c.edges[i] = e
    end
    for i, p in ipairs({ { "TOPLEFT", "BOTTOMLEFT" }, { "TOPRIGHT", "BOTTOMRIGHT" } }) do
        local e = c:CreateTexture(nil, "BORDER")
        e:SetWidth(1); e:SetPoint(p[1]); e:SetPoint(p[2])
        c.edges[2 + i] = e
    end
    c.dashes = {}
    c.dot = dot(c, 7)
    c.dot:SetPoint("LEFT", 6, 0)
    c.label = text(c, "GameFontHighlightSmall")
    c.hl = c:CreateTexture(nil, "HIGHLIGHT")
    c.hl:SetAllPoints(c.bg)
    c.hl:SetColorTexture(1, 1, 1, 0.08)
    c:SetScript("OnLeave", untip)
    return c
end

local function dashesFor(c, w, r, g, b, a)
    local n = 0
    local function piece(x, y, dw, dh)
        n = n + 1
        local t = c.dashes[n]
        if not t then t = c:CreateTexture(nil, "BORDER"); c.dashes[n] = t end
        t:ClearAllPoints()
        t:SetPoint("TOPLEFT", x, -y)
        t:SetSize(dw, dh)
        t:SetColorTexture(r, g, b, a)
        t:Show()
    end
    local x = 2
    while x < w - 2 do
        local len = math.min(DASH, w - 2 - x)
        piece(x, 0, len, 1); piece(x, CHIP_H - 1, len, 1)
        x = x + DASH + GAP
    end
    local y = 3
    while y < CHIP_H - 3 do
        local len = math.min(DASH, CHIP_H - 3 - y)
        piece(0, y, 1, len); piece(w - 1, y, 1, len)
        y = y + DASH + GAP
    end
    for i = n + 1, #c.dashes do c.dashes[i]:Hide() end
end

-- Fill a chip for entry `e` ({ who, kind }); returns its width.
local function fillChip(c, e, label)
    local r, g, b = colorOf(e.who)
    c.entry = e
    c.label:SetText(label or shortName(e.who))
    local italic = e.kind == "plan" or e.kind == "noshow"
    font(c.label, italic and "GameFontNormalSmall" or "GameFontHighlightSmall")
    local pad = e.kind == "out" and 17 or 7
    c.label:ClearAllPoints()
    c.label:SetPoint("LEFT", pad, 0)
    c.dot:SetShown(e.kind == "out")
    local w = math.floor((c.label:GetStringWidth() or 40) + pad + 8)
    c:SetWidth(w)
    local solid = e.kind == "out" or e.kind == "done" or e.kind == "part"
    for _, edge in ipairs(c.edges) do edge:SetShown(solid) end
    if solid then
        local br, bg_, bb, ba = 0.42, 0.38, 0.3, 0.9
        if e.kind == "out" then br, bg_, bb, ba = 0.2, 0.75, 0.2, 1 end
        if e.who == ns.meKey then br, bg_, bb, ba = 0.95, 0.78, 0.2, 1 end
        for _, edge in ipairs(c.edges) do edge:SetColorTexture(br, bg_, bb, ba) end
        c.bg:SetColorTexture(0.1, 0.09, 0.07, e.kind == "part" and 0.5 or 0.9)
        c.label:SetTextColor(r, g, b)
        c:SetAlpha(e.kind == "part" and 0.7 or 1)
        for _, t in ipairs(c.dashes) do t:Hide() end
    elseif e.kind == "plan" then
        c.bg:SetColorTexture(0, 0, 0, 0)
        dashesFor(c, w, 0.85, 0.7, 0.3, 0.9)
        c.label:SetTextColor(r, g, b)
        c:SetAlpha(1)
    else -- noshow
        c.bg:SetColorTexture(0, 0, 0, 0)
        dashesFor(c, w, 0.5, 0.5, 0.5, 0.8)
        c.label:SetTextColor(0.55, 0.55, 0.55)
        c:SetAlpha(0.6)
    end
    c:Show()
    return w
end

---------------------------------------------------------------------------
-- Chip actions: tooltips, cancelling my sign-up, an officer's strike.
---------------------------------------------------------------------------
local function chipTooltip(c)
    local e, row = c.entry, c.row
    if not e then return end
    if e.more then
        local lines = { "Also here" }
        for _, x in ipairs(e.more) do lines[#lines + 1] = { fullName(x.who), colorOf(x.who) } end
        tip(c, lines)
        return
    end
    local from = row.blockStart
    local lines = { { fullName(e.who), colorOf(e.who) } }
    local span = ("%s - %s"):format(hm(from), hm(from + P.BLOCK))
    if e.kind == "out" then
        lines[#lines + 1] = { "Out on patrol now", GREEN[1], GREEN[2], GREEN[3] }
        local w = P.Where(e.who)
        if w then lines[#lines + 1] = { w, 0.85, 0.85, 0.85 } end
    elseif e.kind == "done" then
        lines[#lines + 1] = { ("Patrolled %s (%d min)"):format(span, math.floor(math.min(e.secs, P.BLOCK) / 60)), 0.85, 0.85, 0.85 }
    elseif e.kind == "part" then
        lines[#lines + 1] = { ("Out %d min of %s"):format(math.floor(e.secs / 60), span), 0.85, 0.85, 0.85 }
        lines[#lines + 1] = { "A half hour counts at 15 minutes.", 0.6, 0.6, 0.6, true }
    elseif e.kind == "plan" then
        local s = e.sign
        lines[#lines + 1] = { ("Signed up for %s - %s"):format(hm(s.from), hm(s.to)), 0.85, 0.85, 0.85 }
        if e.who == ns.meKey then lines[#lines + 1] = { "Click to cancel your sign-up.", 0.6, 0.6, 0.6 } end
    elseif e.kind == "noshow" then
        local s = e.sign
        lines[#lines + 1] = { ("Signed up for %s - %s, and wasn't out."):format(hm(s.from), hm(s.to)), 0.6, 0.6, 0.6, true }
    end
    for _, sp in ipairs(P.Spans(e.who, from, from + P.BLOCK)) do
        if sp.officer then lines[#lines + 1] = { "Added by an officer.", 0.6, 0.6, 0.6 } break end
    end
    if P.IsOfficer(ns.meKey) and e.kind ~= "out" and e.kind ~= "plan" then
        lines[#lines + 1] = { "Officers: right-click to strike.", 0.5, 0.5, 0.5 }
    end
    tip(c, lines)
end

local function askCancel(sign)
    ns.Dialog.Show({
        title = "Cancel this sign-up?",
        text = ("%s, %s - %s"):format(dayName(P.DayOf(sign.from, viewOff()), "%A %b %d"), hm(sign.from), hm(sign.to)),
        accept = "Cancel sign-up", cancel = "Keep it", noEscape = false, width = 320,
        anchor = page and page:IsVisible() and page or nil,
        onAccept = function()
            local ok, why = P.Cancel(sign.id)
            if not ok then return false, why end
        end,
    })
end

local function askStrike(e, from)
    local ids = {}
    if e.kind == "noshow" and e.sign then ids[1] = e.sign.id
    else for _, sp in ipairs(P.Spans(e.who, from, from + P.BLOCK)) do ids[#ids + 1] = sp.id end end
    if #ids == 0 then return end
    local what = e.kind == "noshow" and "sign-up" or "patrol time"
    ns.Dialog.Show({
        title = "Strike a patrol",
        text = ("%s's %s at %s stops counting. It stays on the record, with your note.\n\nWhy?"):format(fullName(e.who), what, hm(from))
            .. (e.kind ~= "noshow" and "\n|cff9d9d9d(a stretch running into the next half hour is struck whole)|r" or ""),
        accept = "Strike", edit = true, maxLetters = 80,
        onAccept = function(note)
            for _, id in ipairs(ids) do
                local ok, why = P.Strike(id, note)
                if not ok then return false, why end
            end
        end,
    })
end

local function chipClick(c, button)
    local e, row = c.entry, c.row
    if not e or e.more then return end
    if button == "RightButton" then
        if P.IsOfficer(ns.meKey) and e.kind ~= "out" and e.kind ~= "plan" then askStrike(e, row.blockStart) end
        return
    end
    if e.kind == "plan" and e.who == ns.meKey and e.sign then askCancel(e.sign) end
end

---------------------------------------------------------------------------
-- The strip on top: the button, who's out, this week
---------------------------------------------------------------------------
local TOP_H = 52

-- 3 half hours -> "1.5 h"; 4 -> "2 h".
local function hours(n)
    if n % 2 == 0 then return ("%d h"):format(n / 2) end
    return ("%.1f h"):format(n / 2)
end
PUI.Hours = hours

local function hex(key)
    local r, g, b = colorOf(key)
    return ("|cff%02x%02x%02x"):format(math.floor((r or 1) * 255), math.floor((g or 1) * 255), math.floor((b or 1) * 255))
end

local function buildTop(f)
    local c = card(f)
    c:SetPoint("TOPLEFT", 0, 0)
    c:SetPoint("TOPRIGHT", 0, 0)
    c:SetHeight(TOP_H)
    f.top = c

    c.button = CreateFrame("Button", nil, c, "UIPanelButtonTemplate")
    c.button:SetSize(130, 30)
    c.button:SetPoint("LEFT", 10, 0)
    local fs = c.button.GetFontString and c.button:GetFontString()
    if type(fs) == "table" then font(fs, "GameFontNormalLarge"); fs:SetTextColor(1, 0.82, 0) end
    c.button:SetScript("OnClick", function()
        if P.Session() then
            P.End()
            PlaySound(SOUNDKIT and SOUNDKIT.IG_QUEST_LIST_CLOSE or 845)
        else
            local ok, why = P.Start()
            if not ok then ns.print(why) end
            PlaySound(SOUNDKIT and SOUNDKIT.IG_QUEST_LIST_OPEN or 844)
        end
    end)
    c.button:SetScript("OnEnter", function(self)
        if P.Session() then
            tip(self, { "End Patrol", ("Your patrol counts for %s, and each half hour you stay out. It pauses if you leave Ashenvale."):format(
                hm(P.BlockStart(P.BlockOf(P.Session().since)))) })
        else
            tip(self, { "Start Patrol", "Heading out? Start a patrol and you're on the board from now until you end it. Or sign up for later on the board below." })
        end
    end)
    c.button:SetScript("OnLeave", untip)

    -- This week, on the right.
    c.week = CreateFrame("Frame", nil, c)
    c.week:SetPoint("TOPRIGHT", -12, -8)
    c.week:SetPoint("BOTTOMRIGHT", -12, 8)
    c.week:SetWidth(170)
    c.week:EnableMouse(true)
    c.weekHead = text(c.week, "GameFontHighlightSmall", GREY, "RIGHT")
    c.weekHead:SetPoint("TOPRIGHT", 0, -1)
    c.weekHead:SetText("This week")
    c.weekLine = text(c.week, "GameFontHighlight", nil, "RIGHT")
    c.weekLine:SetPoint("BOTTOMRIGHT", 0, 1)
    c.week:SetScript("OnEnter", function(self)
        local from = P.WeekBounds()
        tip(self, { "This week", ("Time on patrol in Ashenvale, Monday %s to Sunday (realm time): yours, and the whole guild's with how many went out."):format(dayName(P.DayOf(from), "%b %d")),
            "A half hour counts when you're out for 15 minutes of it." }, "ANCHOR_BOTTOM")
    end)
    c.week:SetScript("OnLeave", untip)
    c.sep = c:CreateTexture(nil, "ARTWORK")
    c.sep:SetColorTexture(0.55, 0.45, 0.2, 0.6)
    c.sep:SetWidth(1)
    c.sep:SetPoint("TOPRIGHT", c.week, "TOPLEFT", -12, 0)
    c.sep:SetPoint("BOTTOMRIGHT", c.week, "BOTTOMLEFT", -12, 0)

    -- The middle: who's out (or my patrol), and the auto-join box.
    c.mid = CreateFrame("Frame", nil, c)
    c.mid:SetPoint("TOPLEFT", c.button, "TOPRIGHT", 12, 2)
    c.mid:SetPoint("RIGHT", c.sep, "LEFT", -12, 0)
    c.mid:SetHeight(18)
    c.mid:EnableMouse(true)
    c.dot = dot(c.mid, 8); c.dot:SetPoint("LEFT", 0, 0)
    c.line = text(c.mid, "GameFontHighlight")
    c.line:SetPoint("LEFT", 13, 0); c.line:SetPoint("RIGHT", 0, 0)
    c.line:SetWordWrap(false)
    c.mid:SetScript("OnEnter", function(self)
        local list = P.OutNow()
        if #list == 0 then return end
        local t = P.Now()
        local lines = { "Out on patrol now" }
        for i, sess in ipairs(list) do
            if i > 15 then lines[#lines + 1] = { ("and %d more"):format(#list - 15), 0.6, 0.6, 0.6 }; break end
            local w = P.Where(sess.who)
            local r, g, b = colorOf(sess.who)
            lines[#lines + 1] = { fullName(sess.who) .. "  |cffbbbbbb" .. (w and (w .. "  \194\183  ") or "") .. clock(t - sess.since) .. "|r", r, g, b }
        end
        lines[#lines + 1] = { "Where they are comes from the guild map.", 0.5, 0.5, 0.5 }
        tip(self, lines, "ANCHOR_BOTTOM")
    end)
    c.mid:SetScript("OnLeave", untip)

    c.auto = CreateFrame("CheckButton", nil, c, "UICheckButtonTemplate")
    c.auto:SetSize(20, 20)
    c.auto:SetPoint("TOPLEFT", c.mid, "BOTTOMLEFT", -3, -1)
    c.auto.label = text(c, "GameFontHighlightSmall", { 0.8, 0.8, 0.8 })
    c.auto.label:SetPoint("LEFT", c.auto, "RIGHT", 1, 0)
    c.auto.label:SetText("Join the patrol group")
    c.auto:SetScript("OnClick", function(self)
        ns.db.patrolAutoJoin = self:GetChecked() and true or false
        ns.fire("SETTINGS", "patrolAutoJoin")
    end)
    c.auto:SetScript("OnEnter", function(self)
        tip(self, { "Join the patrol group",
            "When you start a patrol, whoever leads the patrol group invites you, and your invite is accepted for you. If nobody on patrol is in a group, the first one out leads it.",
            { "Leaving the group never ends your patrol.", 0.6, 0.6, 0.6, true } })
    end)
    c.auto:SetScript("OnLeave", untip)
end

-- Up to `max` first names, in their colours.
local function names(list, max, skip)
    local out, n = {}, 0
    for _, sess in ipairs(list) do
        if sess.who ~= skip then
            n = n + 1
            if n <= max then out[#out + 1] = hex(sess.who) .. shortName(sess.who) .. "|r" end
        end
    end
    local s = table.concat(out, ", ")
    if n > max then s = s .. (" |cff9d9d9dand %d more|r"):format(n - max) end
    return s, n
end

local function refreshStatus(f)
    local c = f.top
    local s = P.Session()
    local list = P.OutNow()
    c.auto:SetChecked(autoJoinOn())
    if not s then
        c.button:SetText("Start Patrol")
        if c.SetBackdropBorderColor then c:SetBackdropBorderColor(0.55, 0.45, 0.25, 0.9) end
        if #list == 0 then
            c.dot:Hide()
            c.line:SetPoint("LEFT", 0, 0)
            c.line:SetText("|cff9d9d9dNobody's out in Ashenvale right now.|r")
        else
            c.dot:Show(); c.dot:SetVertexColor(1, 1, 1)
            c.line:SetPoint("LEFT", 13, 0)
            local who = names(list, 6)
            c.line:SetText(("|cffffd100%d out now:|r %s"):format(#list, who))
        end
        return
    end
    c.button:SetText("End Patrol")
    local n, paused = P.Elapsed()
    c.dot:Show()
    c.line:SetPoint("LEFT", 13, 0)
    local others, k = names(list, 4, ns.meKey)
    local with = k > 0 and ("  \194\183  |cffffd100%d others out:|r %s"):format(k, others) or ""
    if k == 1 then with = ("  \194\183  |cffffd100with|r %s"):format(others) end
    if paused then
        c.dot:SetVertexColor(1, 0.65, 0.15)
        if c.SetBackdropBorderColor then c:SetBackdropBorderColor(1, 0.65, 0.15, 0.9) end
        local afk = ns.try(UnitIsAFK, "player") == true
        c.line:SetText(("|cffffa526Patrol paused %s|r  |cff9d9d9d%s|r"):format(clock(n),
            afk and "you're away (AFK)" or "you're not in Ashenvale"))
    else
        c.dot:SetVertexColor(1, 1, 1)
        if c.SetBackdropBorderColor then c:SetBackdropBorderColor(0.25, 0.85, 0.25, 0.9) end
        c.line:SetText(("|cff40ff40On patrol %s|r |cff9d9d9dsince %s|r%s"):format(clock(n), hm(s.since), with))
    end
end

local function refreshOut(f) end   -- (who's out is on the strip's line: refreshStatus)

local function refreshWeek(f)
    local c = f.top
    local from, to = P.WeekBounds()
    local counts = P.Counts(from, to)
    local total, people = 0, 0
    for _, n in pairs(counts) do total, people = total + n, people + 1 end
    local mine = counts[ns.meKey] or 0
    c.weekLine:SetText(("you |cffffd100%s|r  \194\183  guild |cffffd100%s|r |cff9d9d9d(%d)|r"):format(hours(mine), hours(total), people))
end

---------------------------------------------------------------------------
-- The right column: day title, week strip, the day's half hours
---------------------------------------------------------------------------
local function today() return P.DayOf(P.Now(), viewOff()) end
local function weekOfDay(d) return P.WeekOf(d) end
local function lastDay() return P.WeekOf(today()) + 13 end   -- (the end of next week: the sign-up horizon)

local function earliestDay()
    local first
    for _, e in pairs(ns.db.patrols or {}) do
        local t = e.from or e.at
        if t and (not first or t < first) then first = t end
    end
    return first and P.DayOf(first, viewOff()) or today()
end

local function pickDay(d)
    d = math.max(math.min(d, lastDay()), math.min(earliestDay(), today()))
    if state.day ~= d then state.day = d; state.scrollFor = nil end
    PUI.Refresh()
end
PUI.PickDay = pickDay

local function newDayButton(parent)
    local b = CreateFrame("Button", nil, parent)
    b.bg = b:CreateTexture(nil, "BACKGROUND")
    b.bg:SetAllPoints()
    b.bg:SetColorTexture(0.06, 0.05, 0.04, 0.85)
    b.sel = {}
    for i, p in ipairs({ { "TOPLEFT", "TOPRIGHT", "h" }, { "BOTTOMLEFT", "BOTTOMRIGHT", "h" }, { "TOPLEFT", "BOTTOMLEFT", "v" }, { "TOPRIGHT", "BOTTOMRIGHT", "v" } }) do
        local e = b:CreateTexture(nil, "BORDER")
        if p[3] == "h" then e:SetHeight(1) else e:SetWidth(1) end
        e:SetPoint(p[1]); e:SetPoint(p[2])
        b.sel[i] = e
    end
    b.label = text(b, "GameFontHighlightSmall", nil, "CENTER")
    b.label:SetPoint("TOP", 0, -4)
    b.ticks = {}
    for h = 0, 23 do
        local t = b:CreateTexture(nil, "ARTWORK")
        t:SetWidth(1)
        b.ticks[h] = t
    end
    b.hl = b:CreateTexture(nil, "HIGHLIGHT")
    b.hl:SetAllPoints()
    b.hl:SetColorTexture(1, 0.82, 0, 0.08)
    b:SetScript("OnClick", function(self)
        PlaySound(SOUNDKIT and SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON or 856)
        pickDay(self.day)
    end)
    b:SetScript("OnEnter", function(self)
        local lines = { dayName(self.day) }
        lines[#lines + 1] = self.count > 0 and plural(self.count, "half hour") .. " patrolled" or "No patrols."
        if self.day > lastDay() then lines[#lines + 1] = { "Sign-ups open a week ahead.", 0.6, 0.6, 0.6 } end
        tip(self, lines, "ANCHOR_BOTTOM")
    end)
    b:SetScript("OnLeave", untip)
    return b
end

local function layoutTicks(b, w, h)
    local tw = math.max(1, math.floor((w - 10) / 24) - 1)
    local step = (w - 10) / 24
    for hr = 0, 23 do
        local t = b.ticks[hr]
        t:ClearAllPoints()
        t:SetWidth(tw)
        t:SetPoint("BOTTOMLEFT", 5 + math.floor(hr * step), 5)
    end
end

local function newRow(parent)
    local r = CreateFrame("Frame", nil, parent)
    r:EnableMouse(true)
    r.bg = r:CreateTexture(nil, "BACKGROUND")
    r.bg:SetAllPoints()
    r.line = r:CreateTexture(nil, "BORDER")
    r.line:SetHeight(1)
    r.line:SetPoint("BOTTOMLEFT"); r.line:SetPoint("BOTTOMRIGHT")
    r.line:SetColorTexture(0.5, 0.42, 0.25, 0.18)
    r.time = text(r, "GameFontNormalSmall", GREY)
    r.time:SetPoint("TOPLEFT", 4, -6)
    r.right = text(r, "GameFontHighlightSmall", GREEN, "RIGHT")
    r.right:SetPoint("TOPRIGHT", -6, -6)
    r.sign = CreateFrame("Button", nil, r)
    r.sign:SetSize(64, ROW_H)
    r.sign:SetPoint("TOPRIGHT", 0, 0)
    r.sign.label = text(r.sign, "GameFontNormalSmall", nil, "RIGHT")
    r.sign.label:SetPoint("RIGHT", -6, 0)
    r.sign.label:SetText("+ sign up")
    r.sign.label:SetTextColor(0.6, 0.75, 0.45)
    r.chips = {}
    return r
end

-- Dragging "+ sign up" down (or up) the rows: a longer sign-up.
local drag = nil              -- { from = row } while the button's held

local function rowsBetween(a, b)
    local lo, hi = math.min(a.block, b.block), math.max(a.block, b.block)
    return lo, hi
end

local function markDrag()
    if not page then return end
    for _, r in ipairs(page.rows) do
        local inRange = false
        if drag and drag.over and r:IsShown() then
            local lo, hi = rowsBetween(drag.from, drag.over)
            inRange = r.block >= lo and r.block <= hi and r.future
        end
        r.dragMark = inRange
        if inRange then r.bg:SetColorTexture(0.85, 0.7, 0.3, 0.16) else PUI.RowBg(r) end
    end
end

local function signFromDrag()
    local d = drag
    drag = nil
    markDrag()
    if not (d and d.over) then return end
    local lo, hi = rowsBetween(d.from, d.over)
    local off = viewOff()
    local s, why = P.SignUp(P.BlockStart(lo, off), P.BlockStart(hi + 1, off))
    if s then
        PlaySound(SOUNDKIT and SOUNDKIT.IG_QUEST_LIST_OPEN or 844)
        PUI.Say(("Signed up for %s - %s."):format(hm(s.from), hm(s.to)), 0.6, 0.85, 0.45)
    else
        PUI.Say(why or "", 1, 0.35, 0.3)
    end
end

-- (while the button's held, the game sends no OnEnter to the other rows:
-- which row the cursor's over is looked up each frame instead)
local dragger = CreateFrame("Frame")
dragger:Hide()
dragger:SetScript("OnUpdate", function(self)
    if not (drag and page) then self:Hide(); return end
    for _, r in ipairs(page.rows) do
        if r.future and r:IsMouseOver() and drag.over ~= r then drag.over = r; markDrag() end
    end
end)

local function hookSign(r)
    r.sign:SetScript("OnMouseDown", function()
        if not r.future then return end
        drag = { from = r, over = r }
        markDrag()
        dragger:Show()
    end)
    r.sign:SetScript("OnMouseUp", function() signFromDrag() end)
    local function enter(self)
        if self == r.sign and not drag and r.future then
            r.sign.label:SetTextColor(0.85, 1, 0.6)
            tip(r.sign, { "Sign up", ("Patrol %s - %s on %s."):format(hm(r.blockStart), hm(r.blockStart + P.BLOCK), dayName(P.DayOf(r.blockStart, viewOff()), "%A")),
                { "Hold and drag down the rows for longer.", 0.6, 0.6, 0.6 } })
        end
    end
    r.sign:SetScript("OnEnter", enter)
    r.sign:SetScript("OnLeave", function() r.sign.label:SetTextColor(0.6, 0.75, 0.45); untip() end)
end

function PUI.RowBg(r)
    if r.isNow then r.bg:SetColorTexture(0.15, 0.45, 0.12, 0.28)
    elseif r.idx % 2 == 0 then r.bg:SetColorTexture(1, 1, 1, 0.025)
    else r.bg:SetColorTexture(0, 0, 0, 0) end
end

local function buildRight(f, x, w, h, y)
    local R = CreateFrame("Frame", nil, f)
    R:SetPoint("TOPLEFT", x, y or 0)
    R:SetSize(w, h)
    f.right = R
    f.title = bump(text(R, "Game15Font_Shadow", GOLD), 3)
    f.title:SetPoint("TOPLEFT", 0, -2)
    f.clock = text(R, "GameFontHighlightSmall", GREY, "RIGHT")
    f.clock:SetPoint("TOPRIGHT", 0, -6)
    -- (click the clock: server time <-> my time; the same setting as Settings')
    local cb = CreateFrame("Button", nil, R)
    cb:SetPoint("TOPRIGHT", f.clock, "TOPRIGHT", 4, 4)
    cb:SetPoint("BOTTOMLEFT", f.clock, "BOTTOMLEFT", -4, -4)
    cb:SetScript("OnClick", function()
        ns.db.patrolLocalTime = not (ns.db.patrolLocalTime == true)
        ns.fire("SETTINGS", "patrolLocalTime")
        PUI.TimeChanged()
        PlaySound(SOUNDKIT and SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON or 856)
    end)
    cb:SetScript("OnEnter", function(self)
        if ns.db.patrolLocalTime == true and not usingLocal() then
            tip(self, { "Server time", "Your clock is off the half hour from the server's, so the board stays in server time." }, "ANCHOR_BOTTOM")
        else
            tip(self, { usingLocal() and "Your time" or "Server time",
                usingLocal() and "Times on this board are in your computer's time. Click for server time."
                    or "Times on this board are server time. Click for your own time." }, "ANCHOR_BOTTOM")
        end
    end)
    cb:SetScript("OnLeave", untip)
    f.clockButton = cb

    -- The week strip: Mon .. Sun, with arrows to the weeks either side.
    local stripY = -26
    f.prev = CreateFrame("Button", nil, R)
    f.prev:SetSize(22, 22)
    f.prev:SetPoint("TOPLEFT", 0, stripY - 6)
    f.prev:SetNormalTexture("Interface\\Buttons\\UI-SpellbookIcon-PrevPage-Up")
    f.prev:SetPushedTexture("Interface\\Buttons\\UI-SpellbookIcon-PrevPage-Down")
    f.prev:SetDisabledTexture("Interface\\Buttons\\UI-SpellbookIcon-PrevPage-Disabled")
    f.prev:SetHighlightTexture("Interface\\Buttons\\UI-Common-MouseHilight", "ADD")
    f.prev:SetScript("OnClick", function() pickDay(state.day - 7) end)
    f.next = CreateFrame("Button", nil, R)
    f.next:SetSize(22, 22)
    f.next:SetPoint("TOPRIGHT", 0, stripY - 6)
    f.next:SetNormalTexture("Interface\\Buttons\\UI-SpellbookIcon-NextPage-Up")
    f.next:SetPushedTexture("Interface\\Buttons\\UI-SpellbookIcon-NextPage-Down")
    f.next:SetDisabledTexture("Interface\\Buttons\\UI-SpellbookIcon-NextPage-Disabled")
    f.next:SetHighlightTexture("Interface\\Buttons\\UI-Common-MouseHilight", "ADD")
    f.next:SetScript("OnClick", function() pickDay(state.day + 7) end)
    f.days = {}
    local bw = math.floor((w - 52 - 6 * 4) / 7)
    for i = 1, 7 do
        local b = newDayButton(R)
        b:SetSize(bw, 34)
        b:SetPoint("TOPLEFT", 26 + (i - 1) * (bw + 4), stripY)
        layoutTicks(b, bw, 34)
        f.days[i] = b
    end

    -- The day's half hours.
    local listTop = stripY - 42
    f.scroll = ns.BadgesUI.Kit.newScroll(R)
    f.scroll:SetPoint("TOPLEFT", 0, listTop)
    f.scroll:SetPoint("BOTTOMRIGHT", -14, 22)
    f.scroll.child:SetWidth(w - 14)
    f.listW = w - 14
    f.rows = {}
    for i = 1, 48 do
        local r = newRow(f.scroll.child)
        r.idx = i
        r:SetPoint("LEFT", 0, 0); r:SetWidth(f.listW)
        hookSign(r)
        f.rows[i] = r
    end
    -- (the button let go off its row: the drag ends anyway)
    f.scroll:SetScript("OnHide", function() drag = nil end)

    -- The legend, and a line for what a sign-up said.
    f.legend = CreateFrame("Frame", nil, R)
    f.legend:SetPoint("BOTTOMLEFT", 0, 0)
    f.legend:SetSize(w, 18)
    local lx = 0
    for _, it in ipairs({ { "done", "name", "patrolled" }, { "out", "name", "out now" }, { "plan", "name", "signed up" }, { "noshow", "name", "didn't come" } }) do
        local c = newChip(f.legend)
        c:EnableMouse(false)
        c.row = {}
        local cw = fillChip(c, { who = "", kind = it[1] }, it[2])
        c.label:SetTextColor(0.8, 0.8, 0.8)
        c:SetPoint("LEFT", lx, 0)
        local l = text(f.legend, "GameFontHighlightSmall", GREY)
        l:SetPoint("LEFT", c, "RIGHT", 4, 0)
        l:SetText(it[3])
        lx = lx + cw + 4 + (l:GetStringWidth() or 50) + 14
    end
    -- (in the legend's place for a few seconds: it filled the same line)
    f.msg = text(R, "GameFontHighlightSmall", nil, "LEFT")
    f.msg:SetPoint("BOTTOMLEFT", 4, 3)
end

local sayToken = 0
function PUI.Page() return page end

-- Settings flipped server/local time: the same moment, so the same day stays picked.
function PUI.TimeChanged()
    state.day = today()
    state.scrollFor = nil
    PUI.Refresh()
end   -- (tests)
function PUI.Say(msg, r, g, b)
    if not page then return end
    sayToken = sayToken + 1
    local mine = sayToken
    page.msg:SetTextColor(r or 1, g or 1, b or 1)
    page.msg:SetText(msg)
    page.legend:SetShown(msg == "")
    if msg ~= "" then
        ns.after(6, function()
            if sayToken ~= mine or not page then return end
            page.msg:SetText("")
            page.legend:Show()
        end, "patrols message")
    end
end

local function refreshStrip(f)
    local off = viewOff()
    local mon = weekOfDay(state.day)
    local from = P.DayStart(mon, off)
    local cov = P.Coverage(from, from + 7 * 86400, off)
    local td = today()
    for i, b in ipairs(f.days) do
        local d = mon + i - 1
        b.day = d
        b.label:SetText(dayName(d, "%a %d"))
        local selected, isToday = d == state.day, d == td
        for _, e in ipairs(b.sel) do
            e:SetColorTexture(1, 0.82, 0, selected and 1 or 0.18)
        end
        b.bg:SetColorTexture(selected and 0.22 or 0.06, selected and 0.17 or 0.05, selected and 0.05 or 0.04, 0.88)
        if isToday then b.label:SetTextColor(1, 0.82, 0) else b.label:SetTextColor(0.85, 0.85, 0.85) end
        local hours = dayHours(d, cov, off)
        local count = 0
        local first = P.BlockOf(P.DayStart(d, off), off)
        for _, bl in pairs(cov) do
            for k = 0, 47 do if (bl[first + k] or 0) >= P.COUNTS then count = count + 1 end end
        end
        b.count = count
        for hr = 0, 23 do
            local n = hours[hr]
            local t = b.ticks[hr]
            if n > 0 then
                t:SetHeight(3 + math.min(n, 4) * 2)
                t:SetColorTexture(0.35, 0.9, 0.3, 0.55 + math.min(n, 4) * 0.1)
            else
                t:SetHeight(2)
                t:SetColorTexture(0.6, 0.55, 0.45, 0.3)
            end
        end
        b:SetEnabled(d <= lastDay())
        b:SetAlpha(d <= lastDay() and 1 or 0.45)
    end
    f.prev:SetEnabled(mon > weekOfDay(math.min(earliestDay(), td)))
    f.next:SetEnabled(mon + 7 <= lastDay())
end

local function refreshRows(f)
    local blocks, first, nowBlock = PUI.DayBlocks(state.day)
    local off = viewOff()
    local y = 0
    local nowY
    local firstBusyY
    local maxW = f.listW - 58 - 70
    for i, r in ipairs(f.rows) do
        local b = first + i - 1
        r.block = b
        r.blockStart = P.BlockStart(b, off)
        r.isNow = b == nowBlock
        r.future = b > nowBlock and state.day <= lastDay()
        r.time:SetText(hm(r.blockStart))
        if r.isNow then r.time:SetTextColor(GREEN[1], GREEN[2], GREEN[3]) else r.time:SetTextColor(GREY[1], GREY[2], GREY[3]) end
        local list = blocks[b] or {}
        -- Chips, left to right, wrapping (three lines at most, then "+N").
        local x, line, n = 58, 0, 0
        local shown = 0
        for _, e in ipairs(list) do
            n = n + 1
            local c = r.chips[n] or newChip(r)
            r.chips[n] = c
            c.row = r
            c:SetScript("OnEnter", chipTooltip)
            c:SetScript("OnClick", chipClick)
            local cw = fillChip(c, e)
            if x + cw > 58 + maxW and x > 58 then
                if line == 2 then
                    c:Hide(); n = n - 1
                    break
                end
                line, x = line + 1, 58
            end
            c:ClearAllPoints()
            c:SetPoint("TOPLEFT", x, -3 - line * (CHIP_H + 4))
            x = x + cw + 5
            shown = shown + 1
        end
        if shown < #list then
            n = n + 1
            local c = r.chips[n] or newChip(r)
            r.chips[n] = c
            c.row = r
            c:SetScript("OnEnter", chipTooltip)
            c:SetScript("OnClick", chipClick)
            local rest = {}
            for k = shown + 1, #list do rest[#rest + 1] = list[k] end
            fillChip(c, { who = "", kind = "done" }, ("+%d"):format(#rest))
            c.entry = { more = rest }
            c.label:SetTextColor(0.85, 0.85, 0.85)
            c:ClearAllPoints()
            c:SetPoint("TOPLEFT", x, -3 - line * (CHIP_H + 4))
        end
        for k = n + 1, #r.chips do r.chips[k]:Hide() end
        local h = ROW_H + line * (CHIP_H + 4)
        r:SetHeight(h)
        r:ClearAllPoints()
        r:SetPoint("TOPLEFT", 0, -y)
        r:SetWidth(f.listW)
        if r.isNow then
            nowY = y
            local outN = 0
            for _, e in ipairs(list) do if e.kind == "out" then outN = outN + 1 end end
            r.right:SetText(outN > 0 and ("now  \194\183  %d out"):format(outN) or "now")
        else
            r.right:SetText("")
        end
        if #list == 0 and not r.future and not r.isNow and b < nowBlock then
            r.time:SetTextColor(DIM[1], DIM[2], DIM[3])
        end
        r.sign:SetShown(r.future)
        if not firstBusyY and #list > 0 then firstBusyY = y end
        if not r.dragMark then PUI.RowBg(r) end
        y = y + h
    end
    f.scroll.child:SetHeight(y)
    f.scroll:Sync()
    -- Where to scroll, once per day picked: today, to a little before now;
    -- another day, to its first patrol, or the evening (when most patrol).
    if state.scrollFor ~= state.day then
        state.scrollFor = state.day
        local want = nowY and math.max(0, nowY - 2 * ROW_H) or firstBusyY or (34 * ROW_H)
        f.scroll:ScrollTo(want)
    end
end

local function refreshRight(f)
    if not state.day then state.day = today() end
    f.title:SetText("Patrols  \194\183  " .. dayName(state.day))
    f.clock:SetText((usingLocal() and "your time " or "server time ") .. hm(P.Now()))
    refreshStrip(f)
    refreshRows(f)
end

---------------------------------------------------------------------------
-- The page
---------------------------------------------------------------------------
local function build(f)
    page = f
    local W, H = f:GetWidth(), f:GetHeight()
    if not W or W < 400 then W, H = 810, 456 end
    buildTop(f)
    buildRight(f, 0, W, H - TOP_H - 18, -(TOP_H + 18))   -- (room between the strip and the title)
    -- While shown: the timers each second; everything every 15.
    local acc, full = 0, 0
    f:SetScript("OnUpdate", function(_, el)
        acc, full = acc + el, full + el
        if acc < 1 then return end
        acc = 0
        if full >= 15 then full = 0; PUI.Refresh(); return end
        ns.guard(refreshStatus, "patrol status")(f)
        f.clock:SetText((usingLocal() and "your time " or "server time ") .. hm(P.Now()))
    end)
    f:HookScript("OnShow", function() state.scrollFor = nil end)
    f:SetScript("OnHide", function() untip(); drag = nil end)
end

local function refresh(f)
    page = f
    refreshStatus(f)
    refreshOut(f)
    refreshWeek(f)
    refreshRight(f)
end

-- Redraw what's showing (at most twice a second: a catch-up brings hundreds).
local queued = false
function PUI.Refresh()
    if PUI.Tracker then PUI.Tracker.Update() end
    if queued then return end
    queued = true
    ns.after(0.3, function()
        queued = false
        if page and page:IsVisible() then refresh(page) end
    end, "patrols ui")
end

function PUI.Page() return page end

-- Settings flipped server/local time: the same moment, so the same day stays picked.
function PUI.TimeChanged()
    state.day = today()
    state.scrollFor = nil
    PUI.Refresh()
end

function P.Open()
    state.day = today()
    state.scrollFor = nil
    ns.ToggleWindow(PAGE)
end

ns.UI.AddPage(PAGE, "Patrols", build, refresh,
    { order = 3, icon = { "Ability_Hunter_EagleEye", "INV_Misc_Spyglass_02" }, tooltip = "Patrols", title = "Ashenvale Patrols",
      bgAtlas = "Legacy-Rewards-Tracker-background" })

---------------------------------------------------------------------------
-- The tracker by the minimap, while I'm out
---------------------------------------------------------------------------
local Tracker = {}
PUI.Tracker = Tracker
local tf

local function buildTracker()
    tf = CreateFrame("Button", "MoonwardensPatrolTracker", UIParent, "BackdropTemplate")
    tf:SetSize(212, 54)
    tf:SetFrameStrata("MEDIUM")
    tf:SetClampedToScreen(true)
    tf:SetMovable(true)
    tf:EnableMouse(true)
    tf:RegisterForDrag("LeftButton")
    tf:RegisterForClicks("LeftButtonUp")
    if tf.SetBackdrop then
        tf:SetBackdrop({
            bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
            edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            tile = true, tileSize = 16, edgeSize = 14,
            insets = { left = 3, right = 3, top = 3, bottom = 3 },
        })
        tf:SetBackdropColor(0.02, 0.02, 0.03, 0.85)
        tf:SetBackdropBorderColor(0.7, 0.58, 0.3, 1)
    end
    local pos = ns.db.patrolTrackerPos
    if type(pos) == "table" and pos[1] then
        tf:SetPoint(pos[1], UIParent, pos[2], pos[3], pos[4])
    else
        ns.UnderMinimap(tf)
    end
    tf:SetScript("OnDragStart", tf.StartMoving)
    tf:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        local p, _, rp, x, y = self:GetPoint()
        ns.db.patrolTrackerPos = { p, rp, x, y }
    end)
    tf:SetScript("OnClick", function() P.Open() end)
    tf:SetScript("OnEnter", function(self)
        tip(self, { "On patrol", "Time counts while you're in Ashenvale.",
            { "Click to open Patrols. Drag to move.", 0.6, 0.6, 0.6 },
            { "Hide it in /mw > Settings.", 0.6, 0.6, 0.6 } }, "ANCHOR_LEFT")
    end)
    tf:SetScript("OnLeave", untip)
    tf.dot = dot(tf, 9)
    tf.dot:SetPoint("TOPLEFT", 10, -11)
    tf.head = text(tf, "GameFontNormal", GREEN)
    tf.head:SetPoint("LEFT", tf.dot, "RIGHT", 5, 0)
    tf.timer = text(tf, "GameFontHighlight", nil, "RIGHT")
    tf.timer:SetPoint("TOPRIGHT", -10, -9)
    tf.sub = text(tf, "GameFontHighlightSmall", { 0.8, 0.8, 0.8 })
    tf.sub:SetPoint("BOTTOMLEFT", 10, 10)
    tf.sub:SetPoint("RIGHT", tf, "RIGHT", -60, 0)
    tf.sub:SetWordWrap(false)
    tf.done = CreateFrame("Button", nil, tf, "UIPanelButtonTemplate")
    tf.done:SetSize(48, 20)
    tf.done:SetPoint("BOTTOMRIGHT", -7, 7)
    tf.done:SetText("End")
    tf.done:SetScript("OnClick", function() P.End(); PlaySound(SOUNDKIT and SOUNDKIT.IG_QUEST_LIST_CLOSE or 845) end)
    tf.done:SetScript("OnEnter", function(self) tip(self, { "End Patrol" }, "ANCHOR_LEFT") end)
    tf.done:SetScript("OnLeave", untip)
    local acc = 0
    tf:SetScript("OnUpdate", function(_, el)
        acc = acc + el
        if acc < 1 then return end
        acc = 0
        Tracker.Update()
    end)
    tf:Hide()
end

function Tracker.Update()
    local s = P.Session()
    local want = s and ns.db.patrolTracker ~= false
    if not want then
        if tf then tf:Hide() end
        return
    end
    if not tf then buildTracker() end
    local n, paused = P.Elapsed()
    tf.timer:SetText(clock(n))
    if paused then
        tf.head:SetText("Patrol paused"); tf.head:SetTextColor(AMBER[1], AMBER[2], AMBER[3])
        tf.dot:SetVertexColor(1, 0.6, 0.1)
    else
        tf.head:SetText("On patrol"); tf.head:SetTextColor(GREEN[1], GREEN[2], GREEN[3])
        tf.dot:SetVertexColor(1, 1, 1)
    end
    local out = #P.OutNow()
    tf.sub:SetText(out <= 1 and "Just you out in Ashenvale" or ("%d Moonwardens out in Ashenvale"):format(out))
    if not tf:IsShown() then tf:Show() end
end
function Tracker.Frame() return tf end

---------------------------------------------------------------------------
-- "Still on patrol?" and the sign-up reminder: one box of our own (never
-- the game's StaticPopup), two buttons.
---------------------------------------------------------------------------
local ask
local function buildAsk()
    ask = CreateFrame("Frame", "MoonwardensPatrolAsk", UIParent, "BackdropTemplate")
    ask:SetFrameStrata("DIALOG")
    ask:SetToplevel(true)
    ask:SetClampedToScreen(true)
    ask:EnableMouse(true)
    ask:SetSize(380, 150)
    ask:SetPoint("TOP", UIParent, "TOP", 0, -210)
    if ask.SetBackdrop then
        ask:SetBackdrop({
            bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
            edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
            tile = true, tileSize = 32, edgeSize = 32,
            insets = { left = 11, right = 12, top = 12, bottom = 11 },
        })
    end
    ask.title = text(ask, "GameFontNormalLarge", nil, "CENTER")
    ask.title:SetPoint("TOP", 0, -20)
    ask.line = text(ask, "GameFontHighlight", nil, "CENTER")
    ask.line:SetPoint("TOP", ask.title, "BOTTOM", 0, -10)
    ask.line:SetWidth(330)
    ask.note = text(ask, "GameFontHighlightSmall", { 0.75, 0.75, 0.75 }, "CENTER")
    ask.note:SetPoint("TOP", ask.line, "BOTTOM", 0, -6)
    ask.note:SetWidth(330)
    ask.note:SetSpacing(2)
    ask.yes = CreateFrame("Button", nil, ask, "UIPanelButtonTemplate")
    ask.yes:SetSize(150, 24)
    ask.yes:SetPoint("BOTTOMRIGHT", ask, "BOTTOM", -5, 18)
    ask.no = CreateFrame("Button", nil, ask, "UIPanelButtonTemplate")
    ask.no:SetSize(150, 24)
    ask.no:SetPoint("BOTTOMLEFT", ask, "BOTTOM", 5, 18)
    ask:Hide()
    tinsert(UISpecialFrames, "MoonwardensPatrolAsk")
end

local function showAsk(kind, opts)
    if not ask then buildAsk() end
    ask.kind = kind
    ask.title:SetText(opts.title)
    ask.line:SetText(opts.line)
    ask.note:SetText(opts.note or "")
    ask.yes:SetText(opts.yes)
    ask.no:SetText(opts.no)
    ask.yes:SetScript("OnClick", function() ask:Hide(); opts.onYes() end)
    ask.no:SetScript("OnClick", function() ask:Hide(); if opts.onNo then opts.onNo() end end)
    local h = 20 + (ask.title:GetStringHeight() or 16) + 10 + (ask.line:GetStringHeight() or 14) + 6
        + (opts.note and (ask.note:GetStringHeight() or 28) or 0) + 18 + 24 + 22
    ask:SetHeight(math.max(130, h))
    ask:Show()
    ask:Raise()
    PlaySound(SOUNDKIT and SOUNDKIT.READY_CHECK or 8960)
    if FlashClientIcon then pcall(FlashClientIcon) end
end
function PUI.AskFrame() return ask end

function PUI.StillOnPatrol()
    local s = P.Session()
    if not (s and s.paused) then return end
    local mins = math.max(1, math.floor((P.Now() - s.paused) / 60 + 0.5))
    local afk = ns.try(UnitIsAFK, "player") == true
    showAsk("still", {
        title = "Still on patrol?",
        line = afk and ("You've been away (AFK) for %d minutes."):format(mins)
            or ("You left Ashenvale %d minutes ago."):format(mins),
        note = ("Your patrol is paused. If you don't answer, it ends at %s, when you %s."):format(hm(s.paused), afk and "went away" or "left"),
        yes = "I'm heading back", no = "End Patrol",
        onYes = function() P.KeepGoing() end,
        onNo = function() P.End(s.paused) end,
    })
end

---------------------------------------------------------------------------
-- Sign-up reminders: a chat line 10 minutes before; at the start, the box.
---------------------------------------------------------------------------
local function reminded()
    ns.db.char = ns.db.char or {}
    ns.db.char.patrolReminded = ns.db.char.patrolReminded or {}
    return ns.db.char.patrolReminded
end

function PUI.CheckReminders()
    local t = P.Now()
    local seen = reminded()
    for id, at in pairs(seen) do if type(at) ~= "number" or t - at > 3 * 86400 then seen[id] = nil end end
    for _, s in ipairs(P.MySigns()) do
        local key = s.id
        if s.from - t <= 600 and s.from > t and not seen[key .. ":chat"] then
            seen[key .. ":chat"] = t
            ns.print(("your patrol starts at %s (in %d minutes)."):format(hm(s.from), math.max(1, math.floor((s.from - t) / 60 + 0.5))))
        end
        if s.from <= t and t < s.to and not seen[key .. ":box"] then
            seen[key .. ":box"] = t
            if not P.Session() then
                showAsk("remind", {
                    title = "Your patrol starts now",
                    line = ("You signed up for %s - %s."):format(hm(s.from), hm(s.to)),
                    note = "Start Patrol and time counts while you're in Ashenvale.",
                    yes = "Start Patrol", no = "Not now",
                    onYes = function()
                        local ok, why = P.Start()
                        if not ok then ns.print(why) end
                    end,
                })
            end
        end
    end
end

---------------------------------------------------------------------------
-- Startup
---------------------------------------------------------------------------
ns.onLogin(function()
    if ns.db.patrolTracker == nil then ns.db.patrolTracker = true end
    if ns.db.patrolAutoJoin == nil then ns.db.patrolAutoJoin = true end
    ns.listen("PATROLS", PUI.Refresh)
    -- Patrol badges count from the record: whose changed, redrawn (batched:
    -- a catch-up brings hundreds of events).
    local changed, batch = {}, false
    ns.listen("PATROLS", function(e)
        if e and e.who then changed[e.who] = true end
        if batch then return end
        batch = true
        ns.after(2, function()
            batch = false
            local keys = changed
            changed = {}
            for key in pairs(keys) do ns.fire("BADGES", key) end
            if ns.BadgesUI and ns.BadgesUI.Refresh then ns.BadgesUI.Refresh() end
        end, "patrol badges")
    end)
    ns.listen("PATROL_WHERE", PUI.Refresh)
    ns.listen("ROSTER", PUI.Refresh)
    ns.listen("RP", PUI.Refresh)
    ns.listen("PATROL_STATE", function(k)
        if k == "ask" then PUI.StillOnPatrol()
        elseif (k == "resume" or k == "end" or k == "start") and ask and ask:IsShown() and ask.kind == "still" then ask:Hide() end
        if k == "start" and ask and ask:IsShown() and ask.kind == "remind" then ask:Hide() end
        PUI.Refresh()
    end)
    ns.listen("SETTINGS", function(k) if k == "patrolTracker" then Tracker.Update() end end)
    Tracker.Update()
    ns.every(15, PUI.CheckReminders, "patrol reminders")
end, "patrols ui")
