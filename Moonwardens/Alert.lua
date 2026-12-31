-- Alert: guild-wide calls for help (the minimal release; Kira 12-25).
-- Levels: 1 "Need a hand" goes out at once; 2 "Call to arms" and
-- 3 "Emergency" wait for an officer (the first officer to answer settles
-- it, and may change the level). An officer's own call goes out at once.
-- The calls are a record every client keeps, never deleted, as Patrols:
-- what a call is now (waiting, live, over) is worked out from its events.
--
-- AE|1|id|kind|at|who|ref|level|need|map|x|y|place|note
--   raise    `who` raises call `id`: level, need (level 1's "who's needed":
--            0, 50 or 60), where (map, x, y, place), note
--   approve  an officer (`who`) approves call `ref`, at `level`
--   deny     an officer denies call `ref`
--   now1     the raiser sends waiting call `ref` now, as level 1
--   end      the raiser or an officer ends call `ref`
--   respond  `who` answers call `ref`
--   cant     `who` can't come to call `ref` (level 3)
-- AEQ|1|since    catch-up: "send me the events after `since`"
-- Checks on arrival: `who` is the sender (the server's name); approve and
-- deny only from officers, now1 only from the raiser, end from the raiser
-- or an officer. Passed on in a catch-up, taken on the replier's word (as
-- Patrols and the Ledger).
--
-- The raiser leads: answers are invited (auto-raid at 5), and a responder
-- accepts the raiser's invite. What each level looks like is AlertUI.lua.
local _, ns = ...
local Alert = {}
ns.Alert = Alert

Alert.WAIT = 300              -- a waiting level 2/3 expires after this
Alert.LIFE1 = 300             -- a level 1 lasts this long
Alert.LIFE = 1800             -- a level 2/3 lasts until ended, or this long
Alert.NAMES = { "Need a hand", "Call to arms", "Emergency" }
Alert.NEEDS = { 0, 50, 60 }
local NOTE_MAX = 60
local PLACE_MAX = 40
local CATCHUP_MAX = 300
local FIRST_ASK = 14 * 86400
local FRESH = 60              -- a call heard later than this: no sound
local SEEN_KEEP = 7200
local SOUND = { [2] = 3081, [3] = 8959 }   -- a whisper's chime; RAID_WARNING
local SOUND_ASK = 3081                     -- an officer's "Alert request"
local seq = 0

local KINDS = { raise = true, approve = true, deny = true, now1 = true, ["end"] = true, respond = true, cant = true }
local SETTLE = { approve = true, deny = true, now1 = true }

local function now() return ns.try(GetServerTime) or time() end
Alert.Now = now

local function clean(s, max)
    s = tostring(s or ""):gsub("[|\r\n]", " "):gsub("^%s+", ""):gsub("%s+$", "")
    if max and #s > max then
        -- (cut on a character: a multi-byte one at the cut goes whole)
        s = s:sub(1, max):gsub("[\194-\244][\128-\191]*$", "")
    end
    return s
end

local function isOfficer(key)
    if not key then return false end
    if ns.Ledger and ns.Ledger.IsAdmin then return ns.Ledger.IsAdmin(key) end
    return ns.Roster and ns.Roster.IsOfficer(key) and true or false
end
Alert.IsOfficer = isOfficer

---------------------------------------------------------------------------
-- Geometry and group helpers (also used by the minimap and Patrols)
---------------------------------------------------------------------------
function Alert.Yards(map, x1, y1, x2, y2)
    local w, h = ns.MapMini.ZoneSize(map)
    if not w then return end
    local dx, dy = (x2 - x1) * w, (y2 - y1) * h
    return math.sqrt(dx * dx + dy * dy), dx, dy
end

local DIRS = { "east", "northeast", "north", "northwest", "west", "southwest", "south", "southeast" }
function Alert.Direction(dx, dy)
    local a = math.atan2(-dy, dx)                 -- map y grows southward
    local i = math.floor((a / (2 * math.pi)) * 8 + 0.5) % 8
    return DIRS[i + 1]
end

function Alert.MapName(map)
    local info = map and ns.try(C_Map.GetMapInfo, map)
    return type(info) == "table" and info.name or "?"
end

local function groupKeys()
    local keys = {}
    local raid = ns.try(IsInRaid) == true
    local n = ns.try(GetNumGroupMembers) or 0
    for i = 1, raid and n or 4 do
        local k = ns.unitKey((raid and "raid" or "party") .. i)
        if k then keys[k] = true end
    end
    return keys
end
Alert.GroupKeys = groupKeys

local function invite(r)
    if groupKeys()[r.key] then return end
    local n = ns.try(GetNumGroupMembers) or 0
    if n >= 5 and ns.try(IsInRaid) ~= true then
        if not ns.db.autoRaid then return end
        local convert = C_PartyInfo and C_PartyInfo.ConvertToRaid or ConvertToRaid
        pcall(convert)
    end
    local inv = C_PartyInfo and C_PartyInfo.InviteUnit or InviteUnit
    pcall(inv, r.address)
    r.invited = true
end
Alert.Invite = invite       -- (Patrols.lua's auto-join: { key, address })

local function addressOf(key)
    local m = ns.Roster.Get(key)
    return m and m.address or (key and key:gsub(" ", "-"):gsub("^%l", string.upper):gsub("%-%l", string.upper))
end

function Alert.NameOf(key)
    local m = key and ns.Roster.Get(key)
    if m and m.name then return m.name end
    return key and (key:gsub("(%a)(%a*)", function(a, b) return a:upper() .. b end)) or "?"
end
function Alert.ClassOf(key) local m = key and ns.Roster.Get(key); return m and m.classFile end
function Alert.ShortName(key) return (Alert.NameOf(key):match("^(%S+)")) or "?" end

function Alert.OfficersOnline()
    local n = 0
    for k, m in pairs(ns.Roster.All()) do
        if m.online and k ~= ns.meKey and isOfficer(k) then n = n + 1 end
    end
    return n
end

---------------------------------------------------------------------------
-- The record
---------------------------------------------------------------------------
local byRef                 -- ref -> list of events (built on first use)
local raises                -- list of raise events, oldest first

local function store()
    ns.db.alerts = ns.db.alerts or {}
    return ns.db.alerts
end

local function order(a, b)
    if a.at ~= b.at then return a.at < b.at end
    return a.id < b.id
end

local function index()
    if byRef then return end
    byRef, raises = {}, {}
    for _, e in pairs(store()) do
        if e.kind == "raise" then raises[#raises + 1] = e
        elseif e.ref then byRef[e.ref] = byRef[e.ref] or {}; table.insert(byRef[e.ref], e) end
    end
    table.sort(raises, order)
    for _, l in pairs(byRef) do table.sort(l, order) end
end

local version = 0           -- (bumped on each event: Alert.Calls' cache)
local function add(e)
    if type(e) ~= "table" or not e.id then return false end
    local s = store()
    if s[e.id] then return false end
    s[e.id] = e
    version = version + 1
    if byRef then
        if e.kind == "raise" then
            raises[#raises + 1] = e
            table.sort(raises, order)
        else
            local l = byRef[e.ref] or {}
            byRef[e.ref] = l
            l[#l + 1] = e
            table.sort(l, order)
        end
    end
    ns.fire("ALERTS", e)
    return true
end

local function fields(e)
    return { "AE", ns.Comm.PROTO, e.id, e.kind, e.at, e.who or "", e.ref or "", e.level or "", e.need or "",
        e.map or "", e.x and ("%.4f"):format(e.x) or "", e.y and ("%.4f"):format(e.y) or "",
        clean(e.place, PLACE_MAX), clean(e.note, NOTE_MAX) }
end

local function newId()
    seq = seq + 1
    return ("%x%x%03x"):format(now(), math.random(0, 0xffff), seq % 4096)
end

local function publish(kind, t)
    t.id, t.kind, t.at, t.who = newId(), kind, now(), ns.meKey
    local r = t.ref and store()[t.ref]
    if r and r.preview then t.preview = true end      -- (a preview stays on this client)
    add(t)
    if not t.preview then ns.Comm.Send(fields(t), "GUILD") end
    return t
end

function Alert.Find(id) return id and store()[id] end

---------------------------------------------------------------------------
-- A call, now: worked out from its events
---------------------------------------------------------------------------
-- status: "waiting" (for an officer), "live", or over: "unanswered",
-- "denied", "cancelled" (ended while waiting), "ended", "expired".
function Alert.State(id, t)
    local r = store()[id]
    if not r or r.kind ~= "raise" then return nil end
    index()
    t = t or now()
    local s = { id = id, who = r.who, level = r.level, asked = r.level, need = r.need or 0, map = r.map, x = r.x, y = r.y,
        place = r.place, note = r.note, at = r.at, responders = {}, order = {}, cant = {}, cantOrder = {} }
    local ended
    for _, e in ipairs(byRef[id] or {}) do
        if SETTLE[e.kind] and not s.settled and r.level > 1 and (not ended) then
            local inTime = e.at < r.at + Alert.WAIT
            if e.kind == "now1" or inTime then s.settled = e end
        elseif e.kind == "end" and not ended then
            ended = e
        elseif e.kind == "respond" and not s.responders[e.who] then
            s.responders[e.who] = e
            s.order[#s.order + 1] = e.who
        elseif e.kind == "cant" and not s.cant[e.who] then
            s.cant[e.who] = e
            s.cantOrder[#s.cantOrder + 1] = e.who
        end
    end
    if r.level == 1 then
        s.status, s.liveAt = "live", r.at
    elseif s.settled then
        local e = s.settled
        if e.kind == "deny" then s.status, s.by = "denied", e.who
        elseif e.kind == "now1" then s.status, s.liveAt, s.level = "live", e.at, 1
        else s.status, s.liveAt, s.level, s.approver = "live", e.at, e.level, e.who end
    elseif ended then
        s.status, s.by, s.endedAt = "cancelled", ended.who, ended.at
    elseif t < r.at + Alert.WAIT then
        s.status, s.expires = "waiting", r.at + Alert.WAIT
    else
        s.status = "unanswered"
    end
    if s.status == "live" then
        s.expires = s.liveAt + (s.level == 1 and Alert.LIFE1 or Alert.LIFE)
        if ended then s.status, s.by, s.endedAt = "ended", ended.who, ended.at
        elseif t >= s.expires then s.status = "expired" end
    end
    s.open = s.status == "waiting" or s.status == "live"
    s.mine = s.who == ns.meKey
    return s
end

-- Calls raised since `since` (default: any still open could be), newest first.
-- None for a character outside the Moonwardens (ns.InMoonwardens): the
-- record is account-wide, and says where each call was.
local cache = {}
local NONE = {}
function Alert.Calls(since)
    if not ns.InMoonwardens() then return NONE end
    index()
    if not since then
        -- (the minimap asks often: the same second and record, the same answer)
        local t = now()
        if cache.t == t and cache.v == version and cache.me == ns.meKey then return cache.list end
        cache.list = Alert.Calls(t - Alert.WAIT - Alert.LIFE - 60)
        cache.t, cache.v, cache.me = t, version, ns.meKey
        return cache.list
    end
    since = since or (now() - Alert.WAIT - Alert.LIFE - 60)
    local out = {}
    for i = #raises, 1, -1 do
        local r = raises[i]
        if r.at < since then break end
        out[#out + 1] = Alert.State(r.id)
    end
    return out
end

function Alert.Open()
    local out = {}
    for _, s in ipairs(Alert.Calls()) do if s.open then out[#out + 1] = s end end
    return out
end

-- My own open call (the newest), if any.
function Alert.Mine()
    for _, s in ipairs(Alert.Calls()) do if s.mine and s.open then return s end end
end

-- Does a live call reach me? Level 1's "who's needed" is a level floor.
function Alert.Fits(s)
    if s.level > 1 then return true end
    local lvl = ns.try(UnitLevel, "player") or 60
    return lvl >= (s.need or 0)
end

---------------------------------------------------------------------------
-- Doing
---------------------------------------------------------------------------
function Alert.Raise(level, need, note)
    level = tonumber(level) or 1
    if level < 1 or level > 3 then return nil, "no such level." end
    if not IsInGuild() then return nil, "you're not in a guild." end
    if not ns.InMoonwardens() then return nil, "alerts are only for characters in the Moonwardens." end
    if Alert.Mine() then return nil, "you already have a call open: end it first." end
    local map, x, y = ns.Position.ReadMine()
    local place = clean(ns.try(GetSubZoneText) or "", PLACE_MAX)
    if place == "" then place = clean(ns.try(GetZoneText) or "", PLACE_MAX) end
    local r = publish("raise", { level = level, need = level == 1 and (tonumber(need) or 0) or 0,
        map = map, x = x, y = y, place = place, note = clean(note, NOTE_MAX) })
    if level > 1 and isOfficer(ns.meKey) then publish("approve", { ref = r.id, level = level }) end
    ns.fire("ALERT_VIEW")
    return Alert.State(r.id)
end

function Alert.Approve(id, level)
    local s = Alert.State(id)
    if not (s and s.status == "waiting") then return nil, "that call isn't waiting any more." end
    if not isOfficer(ns.meKey) then return nil, "only officers approve calls." end
    publish("approve", { ref = id, level = tonumber(level) or s.level })
    ns.fire("ALERT_VIEW")
    return true
end

function Alert.Deny(id)
    local s = Alert.State(id)
    if not (s and s.status == "waiting") then return nil, "that call isn't waiting any more." end
    if not isOfficer(ns.meKey) then return nil, "only officers deny calls." end
    publish("deny", { ref = id })
    ns.fire("ALERT_VIEW")
    return true
end

-- "Send it now as level 1": a waiting call, or one no officer answered.
function Alert.SendAsOne(id)
    local s = Alert.State(id)
    if not (s and s.mine and (s.status == "waiting" or s.status == "unanswered")) then return nil, "that call can't go as level 1 now." end
    publish("now1", { ref = id, level = 1 })
    ns.fire("ALERT_VIEW")
    return true
end

function Alert.End(id)
    local s = id and Alert.State(id) or Alert.Mine()
    if not s then
        for _, c in ipairs(Alert.Open()) do if store()[c.id].preview then s = c; break end end
    end
    if not (s and s.open) then return nil, "no open call to end." end
    if not (s.mine or isOfficer(ns.meKey) or store()[s.id].preview) then return nil, "only its raiser or an officer can end a call." end
    publish("end", { ref = s.id })
    ns.fire("ALERT_VIEW")
    return true
end

local acceptFrom, acceptUntil = nil, 0

-- The call Respond answers by default: the newest live one that reaches me,
-- not mine, not answered yet.
function Alert.ToAnswer()
    for _, s in ipairs(Alert.Calls()) do
        if s.status == "live" and not s.mine and Alert.Fits(s) and not s.responders[ns.meKey] and not s.cant[ns.meKey] then return s end
    end
end

function Alert.Respond(id)
    local s = id and Alert.State(id) or Alert.ToAnswer()
    if not (s and s.status == "live") then ns.print("no call to answer.") return end
    if s.mine then return end
    if not s.responders[ns.meKey] then publish("respond", { ref = s.id }) end
    acceptFrom, acceptUntil = s.who, ns.now() + 600
    ns.print(("you answered %s's call. Their invite will be accepted."):format(Alert.NameOf(s.who)))
    ns.fire("ALERT_VIEW")
end

function Alert.CantCome(id)
    local s = id and Alert.State(id) or Alert.ToAnswer()
    if not (s and s.status == "live") or s.mine or s.cant[ns.meKey] then return end
    publish("cant", { ref = s.id })
    ns.fire("ALERT_VIEW")
end

-- (the old name: the keybind and the alert button open the box)
function Alert.Send() if ns.AlertUI then ns.AlertUI.OpenRaise() end end

local function onPartyInvite(name)
    if not acceptFrom or ns.now() > acceptUntil then return end
    if ns.key(name) ~= acceptFrom then return end
    acceptFrom = nil
    pcall(AcceptGroup)
    -- (The game's invite box is left for the game to close. Closing it
    -- ourselves - StaticPopup_Hide - taints the game's popups for the rest
    -- of the session: the next one, a guild note's, had its saving blocked
    -- as "Moonwardens".)
end

-- An answer to my live call: invite them.
local function onEvent(e)
    if e.kind ~= "respond" or e.who == ns.meKey or not ns.db.autoInvite then return end
    local s = Alert.State(e.ref)
    if not (s and s.mine and s.status == "live") then return end
    invite({ key = e.who, address = addressOf(e.who) })
end

function Alert.InviteAll()
    local s = Alert.Mine()
    if not (s and s.status == "live") then return end
    for _, k in ipairs(s.order) do invite({ key = k, address = addressOf(k) }) end
end

-- Where the minimap pip points: the newest live call that reaches me.
function Alert.PipTarget()
    for _, s in ipairs(Alert.Calls()) do
        if s.status == "live" and not s.mine and Alert.Fits(s) and not s.cant[ns.meKey] and s.map and s.x then
            return s.map, s.x, s.y
        end
    end
end

---------------------------------------------------------------------------
-- Telling me: once per call and stage. Remembered across a reload
-- (db.alertSeen), so a reload doesn't sound it again.
---------------------------------------------------------------------------
local function seen()
    ns.db.alertSeen = ns.db.alertSeen or {}
    return ns.db.alertSeen
end
Alert.Seen = function(id) return seen()[id] end

local COLORS = { "ffd27a", "ff9b2f", "ff3b3b" }
Alert.COLORS = { { 1, 0.82, 0.48 }, { 1, 0.61, 0.18 }, { 1, 0.23, 0.23 } }
function Alert.Badge(level) return ("|cff%s[%d]|r"):format(COLORS[level] or "ffffff", level) end

local function links() return EventRegistry and EventRegistry.RegisterCallback and true or false end
local function link(action, id, label) return ("|cff71d5ff|Haddon:Moonwardens:%s:%s|h[%s]|h|r"):format(action, id, label) end

function Alert.RespondHint(id)
    if links() then return link("respond", id, "Respond") end
    local key = GetBindingKey and GetBindingKey("MOONWARDENS_RESPOND")
    return key and ("press " .. key) or "/mw respond"
end

function Alert.Where(s)
    if not s.map then return s.place and s.place ~= "" and s.place or "somewhere" end
    local zone = Alert.MapName(s.map)
    if s.place and s.place ~= "" and s.place ~= zone then return s.place .. ", " .. zone end
    return zone
end

local function lineFor(s)
    local who = Alert.NameOf(s.who)
    local bits = { s.note ~= "" and s.note or Alert.NAMES[s.level], Alert.Where(s) }
    if s.level == 1 and (s.need or 0) > 0 then bits[#bits + 1] = s.need == 60 and "needs a 60" or ("needs %d+"):format(s.need) end
    return ("%s %s: %s - %s"):format(Alert.Badge(s.level), who, table.concat(bits, " - "), Alert.RespondHint(s.id))
end
Alert.LineFor = lineFor

local function inInstance()
    local inside, kind = ns.try(IsInInstance)
    return inside == true and kind ~= "none"
end
Alert.InInstance = inInstance

local function announce(s, fresh)
    ns.print(lineFor(s))
    if fresh and SOUND[s.level] then pcall(PlaySound, SOUND[s.level], "Master") end
    if fresh and s.level == 3 and FlashClientIcon then pcall(FlashClientIcon) end
    if ns.AlertUI then ns.AlertUI.Announce(s, fresh) end
end

function Alert.Tick()
    local sn = seen()
    local t = now()
    local me = ns.meKey
    for _, s in ipairs(Alert.Calls()) do
        local stage = s.status == "waiting" and "w" or s.status == "live" and ("l" .. s.level) or "done"
        local prev = sn[s.id]
        if not prev or prev.k ~= stage then
            local was = prev and prev.k
            sn[s.id] = { k = stage, t = t, shown = prev and prev.shown }
            local rec = sn[s.id]
            if stage == "w" and not s.mine and isOfficer(me) then
                ns.print(("%s %s asks for a %s: %s - approve it on the card."):format(Alert.Badge(s.level), Alert.NameOf(s.who),
                    Alert.NAMES[s.level]:lower(), s.note ~= "" and s.note or Alert.Where(s)))
                if t - s.at < FRESH then pcall(PlaySound, SOUND_ASK, "Master") end
            elseif stage:sub(1, 1) == "l" and not s.mine and Alert.Fits(s) then
                rec.shown = true
                announce(s, t - s.liveAt < FRESH)
            elseif stage == "done" and s.mine and was then
                if s.status == "denied" then
                    ns.print(("%s turned down your %s."):format(Alert.NameOf(s.by), Alert.NAMES[s.asked]:lower()))
                elseif s.status == "unanswered" then
                    ns.print(("no officer answered your %s. %s"):format(Alert.NAMES[s.asked]:lower(),
                        links() and link("now1", s.id, "Send it now as level 1") or "Send it as level 1 from the box by the minimap."))
                elseif s.status == "expired" then
                    ns.print("your call is over (it ran its time).")
                end
            elseif stage == "done" and prev and prev.shown and s.level > 1 then
                ns.print(("%s %s's %s is over."):format(Alert.Badge(s.level), Alert.NameOf(s.who), Alert.NAMES[s.level]:lower()))
            end
        end
    end
    for id, v in pairs(sn) do if t - (v.t or 0) > SEEN_KEEP then sn[id] = nil end end
    if ns.AlertUI then ns.AlertUI.Update() end
end

---------------------------------------------------------------------------
-- Messages
---------------------------------------------------------------------------
local function decode(f)
    local e = { id = f[3], kind = f[4], at = tonumber(f[5]), who = f[6] ~= "" and f[6] or nil,
        ref = f[7] ~= "" and f[7] or nil, level = tonumber(f[8]), need = tonumber(f[9]),
        map = tonumber(f[10]), x = tonumber(f[11]), y = tonumber(f[12]),
        place = f[13] ~= "" and f[13] or nil, note = f[14] or "" }
    if type(e.id) ~= "string" or #e.id > 24 or not e.at or not KINDS[e.kind] or not e.who then return nil end
    if e.kind == "raise" then
        if not (e.level and e.level >= 1 and e.level <= 3) then return nil end
        e.ref = nil
    elseif not e.ref then
        return nil
    end
    if e.kind == "approve" and not (e.level and e.level >= 1 and e.level <= 3) then return nil end
    return e
end

local function onAE(f, sender, key, channel)
    local e = decode(f)
    if not e then return end
    if channel == "GUILD" and e.who ~= key then return end
    if e.kind ~= "raise" then
        local r = store()[e.ref]
        if e.kind == "approve" or e.kind == "deny" then
            if not isOfficer(e.who) then return end
        elseif e.kind == "now1" then
            if not r or r.who ~= e.who then return end
        elseif e.kind == "end" then
            if not (isOfficer(e.who) or (r and r.who == e.who)) then return end
        end
    end
    if add(e) then ns.fire("ALERT_VIEW") end
end

local function newest()
    local t = 0
    for _, e in pairs(store()) do if e.at > t and not e.preview then t = e.at end end
    return t
end

local function onAEQ(f, sender, key)
    local since = tonumber(f[3]) or 0
    local list = ns.Patrols and ns.Patrols.Repliers and ns.Patrols.Repliers(key) or {}
    if list[1] ~= ns.meKey then return end
    local out = {}
    for _, e in pairs(store()) do if e.at > since and not e.preview then out[#out + 1] = e end end
    table.sort(out, function(a, b) return a.at > b.at end)
    local to = ns.address(sender)
    if not to then return end
    -- (oldest first, so a raise arrives before what refers to it)
    for i = math.min(#out, CATCHUP_MAX), 1, -1 do ns.Comm.Send(fields(out[i]), "WHISPER", to) end
end

function Alert.AskCatchUp()
    if not IsInGuild() then return end
    local n = newest()
    local since = n > 0 and math.max(0, n - 60) or (now() - FIRST_ASK)
    ns.Comm.Send({ "AEQ", ns.Comm.PROTO, since }, "GUILD")
end

function Alert.Stats()
    local n = 0
    for _, e in pairs(store()) do if not e.preview then n = n + 1 end end
    return n
end

---------------------------------------------------------------------------
-- Previews (/mw test alert): a made-up call, on this client only - never
-- sent, never in a catch-up, gone at the next login. To see each level's
-- look without a second guildie.
---------------------------------------------------------------------------
local PREVIEW = {
    ["1"] = { level = 1, need = 60, note = "Horde 60 rogue at the Astranaar flight path" },
    ["2"] = { level = 2, note = "Horde raid group hitting Astranaar, about 10" },
    ["3"] = { level = 3, note = "Astranaar is under attack: everyone, come now" },
    request = { level = 2, note = "Horde raid group hitting Astranaar, about 10", ask = true },
}
function Alert.Preview(which)
    local p = PREVIEW[which or ""]
    if not p then return nil, "/mw test alert 1, 2, 3 or request" end
    local t = now()
    local map, x, y = ns.Position.ReadMine()
    local r = { id = newId(), kind = "raise", at = t, who = "saelira moonwhisper", level = p.level, need = p.need or 0,
        map = map, x = x and math.min(0.99, x + 0.03), y = y, place = "Astranaar", note = p.note, preview = true }
    add(r)
    if p.level > 1 and not p.ask then
        add({ id = newId(), kind = "approve", at = t, who = "ilyanthe dawnstar", ref = r.id, level = p.level, preview = true })
        for _, k in ipairs({ "thalion starsong", "miriel duskwhisper" }) do
            add({ id = newId(), kind = "respond", at = t, who = k, ref = r.id, preview = true })
        end
    end
    ns.after(p.level == 1 and 90 or 120, function()
        local st = Alert.State(r.id)
        if st and st.open then add({ id = newId(), kind = "end", at = now(), who = r.who, ref = r.id, preview = true }); ns.fire("ALERT_VIEW") end
    end, "preview end")
    ns.fire("ALERT_VIEW")
    if p.ask and not isOfficer(ns.meKey) then return true, "only officers see the request card; you'll see nothing until an officer would approve it." end
    return true, "a preview call from a made-up guildie, on your screen only. It ends by itself in a minute or two (or /mw alert end)."
end

ns.tests.alert = { usage = "1 | 2 | 3 | request", help = "preview a call's look (on your screen only)", fn = function(arg)
    local _, msg = Alert.Preview((arg or ""):lower())
    ns.print(msg)
end }

ns.onLogin(function()
    for id, e in pairs(store()) do if e.preview then store()[id] = nil end end
    ns.Comm.handlers.AE = onAE
    ns.Comm.handlers.AEQ = onAEQ
    ns:On("PARTY_INVITE_REQUEST", onPartyInvite)
    ns.listen("ALERTS", onEvent)
    ns.listen("ALERT_VIEW", Alert.Tick)
    if links() then
        EventRegistry:RegisterCallback("SetItemRef", function(_, l)
            local action, id = tostring(l):match("^addon:Moonwardens:(%a+%d?):(%w+)")
            if action == "respond" then ns.guard(Alert.Respond, "respond")(id)
            elseif action == "now1" then
                local ok, why = Alert.SendAsOne(id)
                if not ok then ns.print(why) end
            end
        end, Alert)
    end
    ns.every(0.5, Alert.Tick, "alert tick")
    ns.after(25, Alert.AskCatchUp, "alert catch-up")
end, "alert")

-- The last calls, from the record.
local function history(n)
    local list = Alert.Calls(0)
    if #list == 0 then ns.print("no calls in the record yet.") return end
    ns.print(("the last %d calls:"):format(math.min(n, #list)))
    for i = 1, math.min(n, #list) do
        local s = list[i]
        local by = s.approver and (", approved by " .. Alert.ShortName(s.approver)) or ""
        ns.print(("  %s %s %s: %s - %s%s; %d answered%s"):format(date("%b %d %H:%M", s.at), Alert.Badge(s.level),
            Alert.NameOf(s.who), s.note ~= "" and s.note or Alert.NAMES[s.level], s.status, by, #s.order,
            #s.cantOrder > 0 and (", %d couldn't come"):format(#s.cantOrder) or ""))
    end
end

ns.slash.alert = { help = "raise an alert (opens the box); /mw alert end | history | reset (puts the alert boxes and the banner back)", fn = function(rest)
    local arg = (rest or ""):lower():match("%S+") or ""
    if arg == "end" then
        local ok, why = Alert.End()
        ns.print(ok and "call ended." or why)
    elseif arg == "history" then
        history(10)
    elseif arg == "reset" then
        if ns.AlertUI then ns.AlertUI.ResetPosition() end
        ns.print("alert boxes back under the minimap, the banner back at the top.")
    else
        Alert.Send()
    end
end }
ns.slash.respond = { help = "answer the newest call", fn = function() Alert.Respond() end }

BINDING_HEADER_MOONWARDENS = "Moonwardens"
BINDING_NAME_MOONWARDENS_ALERT = "Raise an alert"
BINDING_NAME_MOONWARDENS_RESPOND = "Answer the newest call"
