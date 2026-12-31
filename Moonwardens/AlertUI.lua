-- AlertUI: what the calls look like (Alert.lua has what they are).
--  * The raise box: level, who's needed (level 1), a short note; where is my
--    position. Opened by the keybind, the alert button, the minimap
--    button's menu, /mw alert.
--  * By the minimap, a column (under the patrol tracker when it's up): an
--    officer's "Alert request" card, my own call (waiting / who's coming),
--    and a level 1 call's card (no sound, fades after 20 s, kept while the
--    mouse is on it; not in instances or battlegrounds).
--  * Level 2: an amber banner across the top that shrinks to a thin bar
--    after 30 s (or "Not now"); the bar stays until the call ends. In an
--    instance: the chat line only.
--  * Level 3: the banner in red, a red glow round the screen's edge (fades
--    in 10 s), shown in instances too; it shrinks only once I've answered
--    (Respond / Can't come).
local _, ns = ...
local AlertUI = {}
ns.AlertUI = AlertUI
local A = ns.Alert

local CARD_TIME = 20
local BANNER_TIME = 30
local GLOW_TIME = 10
local GOLD = { 1, 0.82, 0 }
local GREY = { 0.62, 0.62, 0.62 }

local view = {}             -- call id -> { cardAt, bannerAt, collapsed, glowAt } (this session)
local raise, officer, mine, card, banner, bar, glow
local dismissed = {}        -- my finished calls whose panel I closed

---------------------------------------------------------------------------
-- Helpers
---------------------------------------------------------------------------
local function text(parent, fontName, color, justify)
    local fs = parent:CreateFontString(nil, "OVERLAY")
    local obj = _G[fontName or "GameFontHighlight"] or GameFontHighlight
    if obj then fs:SetFontObject(obj) end
    if color then fs:SetTextColor(color[1], color[2], color[3]) end
    fs:SetJustifyH(justify or "LEFT")
    return fs
end

local function panel(name, parent, w, h)
    local f = CreateFrame("Frame", name, parent or UIParent, "BackdropTemplate")
    f:SetSize(w, h)
    if f.SetBackdrop then
        f:SetBackdrop({
            bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
            edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            tile = true, tileSize = 16, edgeSize = 14,
            insets = { left = 3, right = 3, top = 3, bottom = 3 },
        })
        f:SetBackdropColor(0.03, 0.03, 0.04, 0.9)
        f:SetBackdropBorderColor(0.85, 0.68, 0.1, 1)
    end
    f:SetFrameStrata("MEDIUM")
    f:Hide()
    return f
end

local function button(parent, label, w, fn)
    local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    b:SetSize(w or 80, 20)
    b:SetText(label)
    b:SetScript("OnClick", function(self, ...) ns.guard(fn, "alert button")(self, ...) end)
    return b
end

local function colored(key)
    local r, g, b = ns.classColor(A.ClassOf(key))
    return ("|cff%02x%02x%02x%s|r"):format(r * 255, g * 255, b * 255, A.NameOf(key))
end

local function clock(secs)
    secs = math.max(0, math.floor(secs))
    return ("%d:%02d"):format(secs / 60, secs % 60)
end

local function vw(id)
    view[id] = view[id] or {}
    return view[id]
end

-- Lay font strings out top to bottom from y (each wraps at its width), the
-- empty ones skipped. Returns the y under the last.
local function flow(parent, y, list, gap)
    for _, fs in ipairs(list) do
        local txt = fs:GetText()
        if txt and txt ~= "" then
            fs:ClearAllPoints()
            fs:SetPoint("TOPLEFT", parent, "TOPLEFT", 12, y)
            fs:Show()
            local h = fs:GetStringHeight()
            if type(h) ~= "number" or h <= 0 or h > 200 then h = 14 end
            y = y - h - (gap or 3)
        else
            fs:Hide()
        end
    end
    return y
end

---------------------------------------------------------------------------
-- The raise box
---------------------------------------------------------------------------
local pick = { level = 1, need = 0 }

local function refreshRaise()
    if not raise then return end
    for i, row in ipairs(raise.levels) do
        local on = pick.level == i
        row.sel:SetShown(on)
        row.title:SetTextColor(on and 1 or 0.85, on and 0.82 or 0.85, on and 0 or 0.85)
    end
    for i, b in ipairs(raise.needs) do
        b:SetEnabled(pick.level == 1)
        b.sel:SetShown(pick.level == 1 and pick.need == A.NEEDS[i])
    end
    local hint
    if pick.level == 1 then
        hint = "Goes out at once to everyone online who fits."
    elseif A.IsOfficer(ns.meKey) then
        hint = "You're an officer: it goes out at once."
    else
        local n = A.OfficersOnline()
        hint = n == 0 and "|cffff6060No officers are online.|r It waits 5 min; you can send it as level 1."
            or ("An officer approves it first (%d online)."):format(n)
    end
    raise.hint:SetText(hint)
    local map = ns.Position.ReadMine()
    local place = ns.try(GetSubZoneText) or ""
    local zone = map and A.MapName(map) or (ns.try(GetZoneText) or "")
    raise.where:SetText(("Where: %s (your position)"):format(place ~= "" and place ~= zone and (place .. ", " .. zone) or zone))
end

local function sendRaise()
    local s, why = A.Raise(pick.level, pick.need, raise.edit:GetText())
    if not s then raise.err:SetText(why or "") return end
    raise:Hide()
    if s.status == "live" then
        ns.print(("%s your %s went out to the guild."):format(A.Badge(s.level), A.NAMES[s.level]:lower()))
    else
        ns.print(("%s your %s is waiting for an officer."):format(A.Badge(s.level), A.NAMES[s.level]:lower()))
    end
end

local DESCS = {
    "A few guildies, now. Goes out at once.",
    "Everyone free should come. An officer approves it.",
    "Everyone, drop everything. An officer approves it.",
}

local function buildRaise()
    raise = panel("MoonwardensAlertRaise", UIParent, 380, 330)
    raise:SetPoint("CENTER", 0, 80)
    raise:SetFrameStrata("DIALOG")
    raise:EnableMouse(true)
    raise:SetMovable(true)
    raise:RegisterForDrag("LeftButton")
    raise:SetScript("OnDragStart", raise.StartMoving)
    raise:SetScript("OnDragStop", raise.StopMovingOrSizing)
    tinsert(UISpecialFrames, "MoonwardensAlertRaise")
    local title = text(raise, "GameFontNormalLarge", GOLD, "CENTER")
    title:SetPoint("TOP", 0, -14)
    title:SetText("Raise an alert")
    raise.levels = {}
    local y = -42
    for i = 1, 3 do
        local row = CreateFrame("Button", nil, raise, "BackdropTemplate")
        row:SetSize(348, 46)
        row:SetPoint("TOP", 0, y)
        if row.SetBackdrop then
            row:SetBackdrop({ bgFile = "Interface\\Tooltips\\UI-Tooltip-Background", edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
                edgeSize = 10, insets = { left = 2, right = 2, top = 2, bottom = 2 } })
            row:SetBackdropColor(0.08, 0.07, 0.05, 0.9)
            row:SetBackdropBorderColor(0.4, 0.35, 0.25, 1)
        end
        row.sel = row:CreateTexture(nil, "BORDER")
        row.sel:SetAllPoints()
        row.sel:SetColorTexture(A.COLORS[i][1], A.COLORS[i][2], A.COLORS[i][3], 0.16)
        local hl = row:CreateTexture(nil, "HIGHLIGHT")
        hl:SetAllPoints(); hl:SetColorTexture(1, 1, 1, 0.06)
        row.title = text(row, "GameFontNormal", nil, "LEFT")
        row.title:SetPoint("TOPLEFT", 10, -8)
        row.title:SetText(A.Badge(i) .. " " .. A.NAMES[i])
        local d = text(row, "GameFontHighlightSmall", GREY, "LEFT")
        d:SetPoint("TOPLEFT", row.title, "BOTTOMLEFT", 0, -4)
        d:SetText(DESCS[i])
        row:SetScript("OnClick", function() pick.level = i; refreshRaise() end)
        raise.levels[i] = row
        y = y - 52
    end
    local needL = text(raise, "GameFontNormal", nil, "LEFT")
    needL:SetPoint("TOPLEFT", 18, y - 6)
    needL:SetText("Who's needed:")
    raise.needs = {}
    local prev
    for i, label in ipairs({ "Anyone", "50+", "60" }) do
        local b = button(raise, label, 64, function() pick.need = A.NEEDS[i]; refreshRaise() end)
        if prev then b:SetPoint("LEFT", prev, "RIGHT", 2, 0) else b:SetPoint("LEFT", needL, "RIGHT", 10, 0) end
        b.sel = b:CreateTexture(nil, "OVERLAY")
        b.sel:SetPoint("BOTTOMLEFT", 4, 2); b.sel:SetPoint("BOTTOMRIGHT", -4, 2); b.sel:SetHeight(2)
        b.sel:SetColorTexture(1, 0.82, 0, 1)
        raise.needs[i] = b
        prev = b
    end
    y = y - 34
    raise.edit = CreateFrame("EditBox", "MoonwardensAlertNote", raise, "InputBoxTemplate")
    raise.edit:SetSize(330, 22)
    raise.edit:SetPoint("TOP", 4, y)
    raise.edit:SetAutoFocus(false)
    raise.edit:SetMaxLetters(60)
    raise.edit:SetScript("OnEnterPressed", function() ns.guard(sendRaise, "raise")() end)
    raise.edit:SetScript("OnEscapePressed", function(self) self:ClearFocus(); raise:Hide() end)
    local ph = text(raise.edit, "GameFontDisable", nil, "LEFT")
    ph:SetPoint("LEFT", 2, 0)
    ph:SetText("A short note (optional): Horde 60 rogue at the flight path")
    raise.edit:SetScript("OnTextChanged", function(self) ph:SetShown((self:GetText() or "") == "") end)
    raise.where = text(raise, "GameFontHighlightSmall", GREY, "LEFT")
    raise.where:SetPoint("TOPLEFT", 18, y - 30)
    raise.hint = text(raise, "GameFontHighlightSmall", nil, "LEFT")
    raise.hint:SetPoint("TOPLEFT", 18, y - 46)
    raise.hint:SetWidth(344)
    raise.err = text(raise, "GameFontRedSmall", nil, "LEFT")
    raise.err:SetPoint("BOTTOMLEFT", 18, 40)
    raise.send = button(raise, "Send", 200, sendRaise)
    raise.send:SetPoint("BOTTOMLEFT", 16, 14)
    local cancel = button(raise, "Cancel", 120, function() raise:Hide() end)
    cancel:SetPoint("BOTTOMRIGHT", -16, 14)
end

function AlertUI.OpenRaise()
    local m = A.Mine()
    if m then
        ns.print(("you have a call open (%s). /mw alert end ends it."):format(m.status == "waiting" and "waiting for an officer" or "live"))
        return
    end
    if not raise then buildRaise() end
    pick.level, pick.need = 1, 0
    raise.edit:SetText("")
    raise.err:SetText("")
    refreshRaise()
    raise:Show()
    -- (focus on the next frame: the key that opened the box isn't typed into it)
    ns.after(0, function() if raise:IsShown() then raise.edit:SetText(""); raise.edit:SetFocus() end end, "raise focus")
end
function AlertUI.Raise() return raise end
function AlertUI.Pick(level, need) pick.level, pick.need = level, need or pick.need; refreshRaise() end   -- (tests)
function AlertUI.SendRaise() sendRaise() end                                                              -- (tests)

---------------------------------------------------------------------------
-- The column by the minimap
---------------------------------------------------------------------------
-- The column's anchor: an empty frame on UIParent, where the player dragged
-- it (db.alertBoxPos) or under the minimap. Dragging any box moves it.
local holder
local function placeHolder()
    if not holder then
        holder = CreateFrame("Frame", "MoonwardensAlertAnchor", UIParent)
        holder:SetSize(280, 1)
        holder:SetMovable(true)
        holder:SetClampedToScreen(true)
    end
    if holder.moving then return end         -- (mid-drag: leave it to the mouse)
    local pos = ns.db.alertBoxPos
    if type(pos) == "table" and pos[1] then
        holder:ClearAllPoints()
        holder:SetPoint(pos[1], UIParent, pos[2], pos[3], pos[4])
    else
        ns.UnderMinimap(holder)
    end
end

local function draggable(f)
    f:EnableMouse(true)
    f:SetMovable(true)       -- (so StartMoving on the holder is allowed from here)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", function()
        if holder then holder.moving = true; holder:StartMoving() end
    end)
    f:SetScript("OnDragStop", function()
        if not holder then return end
        holder:StopMovingOrSizing()
        holder.moving = false
        local p, _, rp, x, y = holder:GetPoint()
        if p then ns.db.alertBoxPos = { p, rp, x, y } end
    end)
end

function AlertUI.ResetPosition()
    ns.db.alertBoxPos, ns.db.alertBannerPos, ns.db.alertBarPos = nil, nil, nil
    placeHolder()
    if banner then AlertUI.placeTop(banner, "alertBannerPos") end
    if bar then AlertUI.placeTop(bar, "alertBarPos") end
    AlertUI.Update()
end

local function stack()
    placeHolder()
    -- (under the patrol tracker while it's up, unless the column was moved)
    local tracker = _G.MoonwardensPatrolTracker
    local above = not ns.db.alertBoxPos and tracker and tracker:IsShown() and tracker or nil
    -- (by index: ipairs stops at the first nil, and `officer` is nil until an
    -- officer's first request - so for everyone else nothing was ever placed)
    local list = { officer, mine, card }
    for i = 1, 3 do
        local f = list[i]
        if f and f:IsShown() then
            f:ClearAllPoints()
            if above then f:SetPoint("TOPRIGHT", above, "BOTTOMRIGHT", 0, -6)
            else f:SetPoint("TOPRIGHT", holder, "TOPRIGHT", 0, 0) end
            above = f
        end
    end
end

-- An officer's card: the oldest call waiting (not my own).
local function buildOfficer()
    officer = panel("MoonwardensAlertApprove", UIParent, 280, 128)
    draggable(officer)
    officer.title = text(officer, "GameFontNormal", GOLD, "LEFT")
    officer.title:SetPoint("TOPLEFT", 12, -10)
    officer.title:SetText("Alert request")
    officer.age = text(officer, "GameFontHighlightSmall", GREY, "RIGHT")
    officer.age:SetPoint("TOPRIGHT", -12, -11)
    officer.who = text(officer, "GameFontHighlight", nil, "LEFT")
    officer.who:SetPoint("TOPLEFT", 12, -28); officer.who:SetWidth(256)
    officer.note = text(officer, "GameFontHighlight", nil, "LEFT")
    officer.note:SetPoint("TOPLEFT", 12, -44); officer.note:SetWidth(256)
    officer.where = text(officer, "GameFontHighlightSmall", GREY, "LEFT")
    officer.where:SetPoint("TOPLEFT", 12, -60); officer.where:SetWidth(256)
    local as = text(officer, "GameFontHighlightSmall", nil, "LEFT")
    as:SetPoint("TOPLEFT", 12, -80); as:SetText("Send as:")
    officer.as = as
    officer.lv = {}
    for i = 1, 3 do
        local b = button(officer, tostring(i), 26, function() officer.level = i; AlertUI.Update() end)
        b:SetPoint("LEFT", as, "RIGHT", 6 + (i - 1) * 28, 0)
        b.sel = b:CreateTexture(nil, "OVERLAY")
        b.sel:SetPoint("BOTTOMLEFT", 3, 2); b.sel:SetPoint("BOTTOMRIGHT", -3, 2); b.sel:SetHeight(2)
        b.sel:SetColorTexture(A.COLORS[i][1], A.COLORS[i][2], A.COLORS[i][3], 1)
        officer.lv[i] = b
    end
    officer.more = text(officer, "GameFontHighlightSmall", GREY, "RIGHT")
    officer.more:SetPoint("TOPRIGHT", -12, -80)
    officer.approve = button(officer, "Approve", 150, function()
        local ok, why = A.Approve(officer.id, officer.level)
        if not ok then ns.print(why) end
    end)
    officer.approve:SetPoint("BOTTOMLEFT", 10, 10)
    officer.deny = button(officer, "Deny", 96, function()
        local ok, why = A.Deny(officer.id)
        if not ok then ns.print(why) end
    end)
    officer.deny:SetPoint("BOTTOMRIGHT", -10, 10)
end

local function updateOfficer(open, t)
    local waiting = {}
    if A.IsOfficer(ns.meKey) then
        for _, s in ipairs(open) do if s.status == "waiting" and not s.mine then table.insert(waiting, 1, s) end end
    end
    local s = waiting[1]
    if not s then if officer then officer:Hide() end return end
    if not officer then buildOfficer() end
    if officer.id ~= s.id then officer.id, officer.level = s.id, s.level end
    officer.age:SetText(clock(t - s.at))
    officer.who:SetText(("%s asks for a %s %s"):format(colored(s.who), A.Badge(s.level), A.NAMES[s.level]))
    officer.note:SetText(s.note ~= "" and ('"%s"'):format(s.note) or "")
    officer.where:SetText(A.Where(s))
    for i, b in ipairs(officer.lv) do b.sel:SetShown(officer.level == i) end
    officer.more:SetText(#waiting > 1 and ("+%d more waiting"):format(#waiting - 1) or "")
    local y = flow(officer, -28, { officer.who, officer.note, officer.where })
    officer.as:ClearAllPoints(); officer.as:SetPoint("TOPLEFT", 12, y - 8)
    officer.more:ClearAllPoints(); officer.more:SetPoint("TOPRIGHT", -12, y - 8)
    officer:SetHeight(-(y - 8) + 14 + 8 + 30)
    officer:Show()
end

-- My own call: waiting, who's coming, or how it ended.
local function buildMine()
    mine = panel("MoonwardensAlertMine", UIParent, 280, 120)
    draggable(mine)
    mine.title = text(mine, "GameFontNormal", nil, "LEFT")
    mine.title:SetPoint("TOPLEFT", 12, -10); mine.title:SetWidth(256)
    mine.sub = text(mine, "GameFontHighlightSmall", GREY, "LEFT")
    mine.sub:SetPoint("TOPLEFT", 12, -28); mine.sub:SetWidth(256)
    mine.rows = {}
    mine.b1 = button(mine, "", 124, function() if mine.do1 then mine.do1() end end)
    mine.b2 = button(mine, "", 124, function() if mine.do2 then mine.do2() end end)
    mine.b1:SetPoint("BOTTOMLEFT", 10, 10)
    mine.b2:SetPoint("BOTTOMRIGHT", -10, 10)
end

local function mineRows(s, y)
    local inGroup = A.GroupKeys()
    local n = 0
    local function row(key, status)
        n = n + 1
        local r = mine.rows[n]
        if not r then
            r = { name = text(mine, "GameFontHighlightSmall", nil, "LEFT"), info = text(mine, "GameFontHighlightSmall", nil, "RIGHT") }
            mine.rows[n] = r
        end
        r.name:SetPoint("TOPLEFT", 14, y); r.info:SetPoint("TOPRIGHT", -14, y)
        r.name:SetText(colored(key)); r.info:SetText(status)
        r.name:Show(); r.info:Show()
        y = y - 14
    end
    for i, k in ipairs(s.order) do
        if i > 10 then break end
        row(k, inGroup[k] and "|TInterface\\RaidFrame\\ReadyCheck-Ready:12|t" or "coming")
    end
    for i, k in ipairs(s.cantOrder) do
        if i > 4 then break end
        row(k, "|cff9d9d9dcan't come|r")
    end
    for i = n + 1, #mine.rows do mine.rows[i].name:Hide(); mine.rows[i].info:Hide() end
    return y
end

local function updateMine(t)
    local s = A.Mine()
    if not s then
        for _, c in ipairs(A.Calls()) do
            if c.mine then
                if (c.status == "unanswered" or c.status == "denied") and not dismissed[c.id] and t - c.at < A.WAIT + 600 then s = c end
                break
            end
        end
    end
    if not s then if mine then mine:Hide() end return end
    if not mine then buildMine() end
    mine.id = s.id
    local name = A.NAMES[s.level]:lower()
    local y
    local function head() return flow(mine, -10, { mine.title, mine.sub }) - 4 end
    mine.do1, mine.do2 = nil, nil
    if s.status == "waiting" then
        mine.title:SetText(('%s Your "%s" is waiting for an officer'):format(A.Badge(s.level), A.NAMES[s.level]))
        local n = A.OfficersOnline()
        mine.sub:SetText(("%s online - expires in %s"):format(n == 1 and "1 officer" or (n .. " officers"), clock(s.expires - t)))
        mine.b1:SetText("Send as level 1"); mine.do1 = function() A.SendAsOne(s.id) end
        mine.b2:SetText("Cancel"); mine.do2 = function() A.End(s.id) end
        for _, r in ipairs(mine.rows) do r.name:Hide(); r.info:Hide() end
    elseif s.status == "live" then
        mine.title:SetText(('%s Your "%s": %s'):format(A.Badge(s.level), A.NAMES[s.level], s.note ~= "" and s.note or A.Where(s)))
        local by = s.approver and s.approver ~= ns.meKey and (" - approved by " .. A.ShortName(s.approver)) or ""
        mine.sub:SetText(("%d coming%s - %s left"):format(#s.order, by, clock(s.expires - t)))
        y = mineRows(s, head())
        mine.b1:SetText("Invite all"); mine.do1 = A.InviteAll
        mine.b2:SetText("End call"); mine.do2 = function() A.End(s.id) end
    else
        mine.title:SetText(('%s Your "%s"'):format(A.Badge(s.asked), A.NAMES[s.asked]))
        if s.status == "denied" then
            mine.sub:SetText(("%s turned it down."):format(A.NameOf(s.by)))
            mine.b1:SetText("Raise another"); mine.do1 = function() dismissed[s.id] = true; AlertUI.OpenRaise() end
        else
            mine.sub:SetText("No officer answered in time.")
            mine.b1:SetText("Send as level 1"); mine.do1 = function() A.SendAsOne(s.id) end
        end
        mine.b2:SetText("Dismiss"); mine.do2 = function() dismissed[s.id] = true; AlertUI.Update() end
        for _, r in ipairs(mine.rows) do r.name:Hide(); r.info:Hide() end
    end
    y = y or head()
    mine:SetHeight(-y + 40)
    mine:Show()
end

-- A level 1 call's card.
local function buildCard()
    card = panel("MoonwardensAlertCard", UIParent, 270, 92)
    draggable(card)
    card.tag = text(card, "GameFontNormalSmall", nil, "LEFT")
    card.tag:SetPoint("TOPLEFT", 12, -10)
    card.age = text(card, "GameFontHighlightSmall", GREY, "RIGHT")
    card.age:SetPoint("TOPRIGHT", -12, -10)
    card.note = text(card, "GameFontHighlight", nil, "LEFT")
    card.note:SetPoint("TOPLEFT", 12, -28); card.note:SetWidth(246)
    card.where = text(card, "GameFontHighlightSmall", GREY, "LEFT")
    card.where:SetPoint("TOPLEFT", 12, -46); card.where:SetWidth(246)
    card.respond = button(card, "Respond", 80, function() A.Respond(card.id) end)
    card.respond:SetPoint("BOTTOMRIGHT", -10, 10)
    card:SetScript("OnEnter", function(self) self.hover = true end)
    card:SetScript("OnLeave", function(self)
        self.hover = false
        local v = self.id and view[self.id]
        if v then v.cardAt = math.max(v.cardAt or 0, ns.now() - CARD_TIME + 3) end   -- (a moment more once the mouse leaves)
    end)
end

local function updateCard(open, t)
    local s
    if not A.InInstance() then
        for _, c in ipairs(open) do
            if c.status == "live" and c.level == 1 and not c.mine and A.Fits(c) and not c.responders[ns.meKey] then
                local v = view[c.id]
                if v and v.cardAt and (ns.now() - v.cardAt < CARD_TIME or (card and card.hover and card.id == c.id)) then s = c; break end
            end
        end
    end
    if not s then if card then card:Hide(); card.hover = false end return end
    if not card then buildCard() end
    card.id = s.id
    local v = view[s.id]
    card.tag:SetText(("|cffffd27aHELP|r  %s"):format(colored(s.who)))
    card.age:SetText(clock(t - s.liveAt))
    card.note:SetText(s.note ~= "" and s.note or "Needs a hand")
    local need = (s.need or 0) > 0 and (s.need == 60 and " - needs a 60" or (" - needs %d+"):format(s.need)) or ""
    card.where:SetText(A.Where(s) .. need)
    local y = flow(card, -28, { card.note, card.where })
    card:SetHeight(-y + 6 + 20 + 10)        -- (the Respond button under the text)
    local left = CARD_TIME - (ns.now() - v.cardAt)
    card:SetAlpha(card.hover and 1 or (left < 2 and math.max(0, left / 2) or 1))
    card:Show()
end

---------------------------------------------------------------------------
-- Level 2 and 3: the banner, the bar, the glow
---------------------------------------------------------------------------
-- The banner and the bar each move on their own (drag), and keep where
-- they were put (ns.db.alertBannerPos, alertBarPos); else top centre.
local function placeTop(f, key)
    if f.moving then return end
    f:ClearAllPoints()
    local pos = ns.db[key]
    if type(pos) == "table" and pos[1] then f:SetPoint(pos[1], UIParent, pos[2], pos[3], pos[4])
    else f:SetPoint("TOP", UIParent, "TOP", 0, -100) end
end
AlertUI.placeTop = placeTop

local function dragsTop(f, key)
    f:EnableMouse(true)
    f:SetMovable(true)
    f:SetClampedToScreen(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", function(self)
        GameTooltip:Hide()
        self.moving = true; self:StartMoving()
    end)
    f:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing(); self.moving = false
        local p, _, rp, x, y = self:GetPoint()
        if p then ns.db[key] = { p, rp, x, y } end
    end)
    placeTop(f, key)
end

local function buildBanner()
    banner = CreateFrame("Frame", "MoonwardensAlertBanner", UIParent)
    banner:SetSize(640, 96)
    dragsTop(banner, "alertBannerPos")
    banner:SetFrameStrata("HIGH")
    banner:Hide()
    banner.bg = banner:CreateTexture(nil, "BACKGROUND")
    banner.bg:SetAllPoints()
    banner.lines = {}
    for _, edge in ipairs({ "TOP", "BOTTOM" }) do
        local l = banner:CreateTexture(nil, "ARTWORK")
        l:SetHeight(1)
        l:SetPoint(edge .. "LEFT", 40, 0); l:SetPoint(edge .. "RIGHT", -40, 0)
        banner.lines[#banner.lines + 1] = l
    end
    banner.kind = text(banner, "GameFontNormal", nil, "CENTER")
    banner.kind:SetPoint("TOP", 0, -10)
    banner.title = text(banner, "GameFontNormalHuge", nil, "CENTER")
    banner.title:SetPoint("TOP", banner.kind, "BOTTOM", 0, -4)
    banner.title:SetWidth(620)
    banner.sub = text(banner, "GameFontHighlight", nil, "CENTER")
    banner.sub:SetPoint("TOP", banner.title, "BOTTOM", 0, -5)
    banner.respond = button(banner, "Respond", 96, function() vw(banner.id).openAt = nil; A.Respond(banner.id) end)
    banner.respond:SetPoint("TOP", banner, "BOTTOM", -52, 6)
    banner.other = button(banner, "Not now", 96, function()
        local s, v = A.State(banner.id), vw(banner.id)
        if banner.level == 3 and s and not (s.responders[ns.meKey] or s.cant[ns.meKey]) then A.CantCome(banner.id) end
        v.collapsed, v.openAt = true, nil
        AlertUI.Update()
    end)
    banner.other:SetPoint("LEFT", banner.respond, "RIGHT", 8, 0)
    banner.key = text(banner, "GameFontDisableSmall", nil, "LEFT")
    banner.key:SetPoint("LEFT", banner.other, "RIGHT", 8, 0)
end

local function buildBar()
    bar = CreateFrame("Button", "MoonwardensAlertBar", UIParent)
    bar:SetSize(520, 22)
    dragsTop(bar, "alertBarPos")
    bar:SetFrameStrata("HIGH")
    bar:Hide()
    bar.bg = bar:CreateTexture(nil, "BACKGROUND")
    bar.bg:SetAllPoints()
    bar.line = bar:CreateTexture(nil, "ARTWORK")
    bar.line:SetHeight(1); bar.line:SetPoint("BOTTOMLEFT"); bar.line:SetPoint("BOTTOMRIGHT")
    bar.text = text(bar, "GameFontHighlightSmall", nil, "CENTER")
    bar.text:SetPoint("CENTER")
    bar:RegisterForClicks("LeftButtonUp")
    bar:SetScript("OnClick", function(self)
        ns.guard(function()
            local v = self.id and vw(self.id)
            if v then v.collapsed, v.bannerAt, v.openAt = false, ns.now(), ns.now() end   -- (opens even once I've answered)
            AlertUI.Update()
        end, "alert bar")()
    end)
    bar:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
        GameTooltip:AddLine("Click to open the call", 1, 1, 1)
        GameTooltip:AddLine("Drag to move.", 0.62, 0.62, 0.62)
        GameTooltip:Show()
    end)
    bar:SetScript("OnLeave", function() GameTooltip:Hide() end)
end

local function buildGlow()
    glow = CreateFrame("Frame", "MoonwardensAlertGlow", UIParent)
    glow:SetAllPoints(UIParent)
    glow:SetFrameStrata("BACKGROUND")
    glow:Hide()
    -- (fades and hides itself: nothing else has to remember to)
    glow:SetScript("OnUpdate", function(self)
        local left = (self.untilT or 0) - ns.now()
        if left <= 0 then self:Hide() else self:SetAlpha(math.min(1, left / GLOW_TIME)) end
    end)
    local function edge(p1, p2, w, h, orient, flip)
        local t = glow:CreateTexture(nil, "BACKGROUND")
        t:SetPoint(p1); t:SetPoint(p2)
        if w then t:SetWidth(w) else t:SetHeight(h) end
        t:SetColorTexture(1, 1, 1, 1)
        local a, b = 0.65, 0
        if flip then a, b = b, a end
        local ok = CreateColor and pcall(t.SetGradient, t, orient, CreateColor(0.9, 0.05, 0.02, a), CreateColor(0.9, 0.05, 0.02, b))
        if not ok then
            if not pcall(t.SetGradientAlpha, t, orient, 0.9, 0.05, 0.02, a, 0.9, 0.05, 0.02, b) then t:SetColorTexture(0.9, 0.05, 0.02, 0.25) end
        end
    end
    edge("TOPLEFT", "BOTTOMLEFT", 180, nil, "HORIZONTAL", false)
    edge("TOPRIGHT", "BOTTOMRIGHT", 180, nil, "HORIZONTAL", true)
    edge("TOPLEFT", "TOPRIGHT", nil, 140, "VERTICAL", true)
    edge("BOTTOMLEFT", "BOTTOMRIGHT", nil, 140, "VERTICAL", false)
end

local function colorBanner(f, level)
    local c = A.COLORS[level]
    if f.bg then
        if level == 3 then f.bg:SetColorTexture(0.25, 0.02, 0.02, 0.78) else f.bg:SetColorTexture(0, 0, 0, 0.7) end
    end
    for _, l in ipairs(f.lines or { f.line }) do l:SetColorTexture(c[1], c[2], c[3], 0.9) end
end

local function updateBanner(open, t)
    local s
    local inside = A.InInstance()
    for _, c in ipairs(open) do
        if c.status == "live" and c.level > 1 and not c.mine and (c.level == 3 or not inside) then
            if not s or c.level > s.level then s = c end
        end
    end
    if not s then
        if banner then banner:Hide() end
        if bar then bar:Hide() end
        if glow then glow:Hide() end     -- (the call ended inside its 10 s: the glow went with it)
        return
    end
    local v = vw(s.id)
    if not v.bannerAt then v.bannerAt, v.collapsed = ns.now(), true end   -- (not told this session: heard before a reload)
    local answered = s.responders[ns.meKey] or s.cant[ns.meKey]
    local open3 = s.level == 3 and not answered and not v.collapsed
    local reopened = v.openAt and ns.now() - v.openAt < BANNER_TIME      -- (clicked open from the bar)
    local expanded = not v.collapsed and (open3 or reopened or (not answered and ns.now() - v.bannerAt < BANNER_TIME))
    local going = ("|cff20ff20%d going|r"):format(#s.order)
    if expanded then
        if not banner then buildBanner() end
        if bar then bar:Hide() end
        banner.id, banner.level = s.id, s.level
        colorBanner(banner, s.level)
        local c = A.COLORS[s.level]
        banner.kind:SetText(A.NAMES[s.level]:upper())
        banner.kind:SetTextColor(c[1], c[2], c[3])
        banner.title:SetText(s.note ~= "" and s.note or (A.Where(s) .. (s.level == 3 and ": everyone, come now" or ": all welcome")))
        banner.title:SetTextColor(c[1], c[2], c[3])
        local by = s.approver and s.approver ~= s.who and (", approved by " .. colored(s.approver)) or ""
        banner.sub:SetText(("%s - raised by %s%s - %s"):format(A.Where(s), colored(s.who), by, going))
        banner.respond:SetText(s.responders[ns.meKey] and "Responded" or "Respond")
        banner.respond:SetEnabled(not s.responders[ns.meKey])
        banner.other:SetText(s.level == 3 and not answered and "Can't come" or "Not now")
        local key = GetBindingKey and GetBindingKey("MOONWARDENS_RESPOND")
        banner.key:SetText(key and ("or press " .. key) or "")
        banner:Show()
    else
        if banner then banner:Hide() end
        if not bar then buildBar() end
        bar.id = s.id
        colorBanner(bar, s.level)
        local me = s.responders[ns.meKey] and " - you're going" or s.cant[ns.meKey] and " - you can't come" or ""
        bar.text:SetText(("%s %s: %s - %s%s"):format(A.Badge(s.level), A.NAMES[s.level], s.note ~= "" and s.note or A.Where(s), going, me))
        bar:SetWidth(math.min(520, math.max(240, (bar.text:GetStringWidth() or 400) + 40)))   -- (only as wide as its words)
        bar:Show()
    end
    -- The glow: level 3, for its first 10 s.
    if s.level == 3 and v.glowAt and ns.now() - v.glowAt < GLOW_TIME then
        if not glow then buildGlow() end
        glow.untilT = v.glowAt + GLOW_TIME
        glow:SetAlpha(1 - (ns.now() - v.glowAt) / GLOW_TIME)
        glow:Show()
    elseif glow then
        glow:Hide()
    end
end

---------------------------------------------------------------------------
function AlertUI.Announce(s, fresh)
    local v = vw(s.id)
    if s.level == 1 then
        v.cardAt = ns.now()
    else
        v.bannerAt, v.collapsed = ns.now(), false
        if s.level == 3 and fresh then v.glowAt = ns.now() end
    end
    AlertUI.Update()
end

local busy
function AlertUI.Update()
    if busy then return end
    busy = true
    local ok, err = pcall(function()
        local t = A.Now()
        local open = A.Open()
        updateOfficer(open, t)
        updateMine(t)
        updateCard(open, t)
        updateBanner(open, t)
        stack()
    end)
    busy = false
    if not ok then error(err, 0) end
end

function AlertUI.Frames() return { raise = raise, officer = officer, mine = mine, card = card, banner = banner, bar = bar, glow = glow } end

---------------------------------------------------------------------------
-- The alert button: opens the box (or, with a call open, ends nothing: it
-- says what's open). The ornate horn icon (INV_Misc_Horn_01) in an action-button frame.
---------------------------------------------------------------------------
local abutton
local function savePos()
    local p, _, rp, x, y = abutton:GetPoint()
    ns.db.alertButtonPos = { p, rp, x, y }
end

-- The horn (Kira, 12-26: the ornate one, INV_Misc_Horn_01).
local function horn() return "Interface\\Icons\\INV_Misc_Horn_01" end

local function buildButton()
    abutton = CreateFrame("Button", "MoonwardensAlertButton", UIParent)
    abutton:SetSize(42, 42)
    abutton:SetFrameStrata("MEDIUM")
    local pos = ns.db.alertButtonPos
    if pos then abutton:SetPoint(pos[1], UIParent, pos[2], pos[3], pos[4])
    else abutton:SetPoint("RIGHT", UIParent, "RIGHT", -60, -60) end
    abutton:SetClampedToScreen(true)
    abutton:SetMovable(true)
    abutton:RegisterForDrag("LeftButton")
    abutton:RegisterForClicks("LeftButtonUp")
    local icon = abutton:CreateTexture(nil, "ARTWORK")
    icon:SetTexture(horn())
    icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)       -- (in from the icon's own edge)
    icon:SetAllPoints()
    local frame = abutton:CreateTexture(nil, "OVERLAY", nil, -1)
    frame:SetTexture("Interface\\Buttons\\UI-Quickslot2")   -- (the action button's frame)
    frame:SetSize(42 * 64 / 36, 42 * 64 / 36); frame:SetPoint("CENTER", 0, -1)
    abutton.border = abutton:CreateTexture(nil, "OVERLAY")
    abutton.border:SetTexture("Interface\\AddOns\\Moonwardens\\media\\alert_glow")
    abutton.border:SetBlendMode("ADD")
    abutton.border:SetSize(64, 64); abutton.border:SetPoint("CENTER")
    local hl = abutton:CreateTexture(nil, "HIGHLIGHT")
    hl:SetTexture("Interface\\Buttons\\ButtonHilight-Square")
    hl:SetAllPoints(); hl:SetBlendMode("ADD")
    abutton:SetScript("OnMouseDown", function() icon:SetPoint("TOPLEFT", 1, -1); icon:SetPoint("BOTTOMRIGHT", 1, -1) end)
    abutton:SetScript("OnMouseUp", function() icon:ClearAllPoints(); icon:SetAllPoints() end)
    abutton:SetScript("OnClick", function() ns.guard(AlertUI.OpenRaise, "raise")() end)
    abutton:SetScript("OnDragStart", function(self) if not ns.db.alertButtonLocked then self:StartMoving() end end)
    abutton:SetScript("OnDragStop", function(self) self:StopMovingOrSizing(); savePos() end)
    abutton:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:AddLine("Raise an alert", 1, 0.82, 0)
        GameTooltip:AddLine("Calls the guild: level 1 at once, 2 and 3 once an officer approves.", 1, 1, 1, true)
        if not ns.db.alertButtonLocked then GameTooltip:AddLine("Drag to move.", 0.62, 0.62, 0.62) end
        GameTooltip:Show()
    end)
    abutton:SetScript("OnLeave", function() GameTooltip:Hide() end)
end

function AlertUI.UpdateButton()
    if not abutton then return end
    abutton:SetShown(ns.db.alertButton and true or false)
    abutton.border:SetShown(A.Mine() ~= nil)
end
A.UpdateButton = AlertUI.UpdateButton   -- (Settings calls it there)

ns.onLogin(function()
    buildButton()
    AlertUI.UpdateButton()
    ns.listen("SETTINGS", function(k) if k == "alertButton" then AlertUI.UpdateButton() end end)
    ns.listen("ALERT_VIEW", AlertUI.UpdateButton)
    -- (smooth fades; the state itself comes from Alert.Tick)
    local f = CreateFrame("Frame")
    local acc = 0
    f:SetScript("OnUpdate", function(_, el)
        acc = acc + el
        if acc < 0.1 then return end
        acc = 0
        if (card and card:IsShown()) or (glow and glow:IsShown()) or (banner and banner:IsShown()) then
            ns.guard(AlertUI.Update, "alert ui")()
        end
    end)
end, "alert ui")

ns.slash.button = { help = "show the alert button and put it back at the centre of the screen", fn = function()
    if not abutton then ns.print("the alert button wasn't built; there should be an error in chat from login.") return end
    ns.db.alertButton = true
    ns.db.alertButtonPos = nil
    abutton:ClearAllPoints()
    abutton:SetPoint("CENTER", UIParent, "CENTER", 200, 0)
    savePos()
    AlertUI.UpdateButton()
    ns.print("alert button shown at the centre-right of the screen. Drag it where you want it.")
end }
