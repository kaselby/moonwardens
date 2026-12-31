-- Patrols: who patrolled Ashenvale, when, and who's signed up to. The guild's
-- record, kept by every client; nothing in it is ever removed (Kira, 12-25):
-- a mistake is put right by a later event (an officer's strike).
--
-- Kinds (`who`: whose patrol; `from`/`to`: server timestamps):
--  * live:   `who` started a patrol (a session; `ref` = its id).
--  * span:   `who` was out in Ashenvale from `from` to `to` (session `ref`).
--            Sent when a stretch ends, and every 10 minutes while one runs.
--  * end:    session `ref` ended at `to`.
--  * sign:   `who` signs up for the half hours from `from` to `to`.
--  * cancel: `who` takes back sign-up `ref`.
--  * add:    an officer records a span for `who` (forgot to start, no addon).
--  * strike: an officer says event `ref` doesn't count, with a note.
-- PE|1|id|kind|at|who|from|to|ref|note|by   (GUILD; by: the officer, add/strike)
-- PEQ|1|since                               "send me events after `since`"
-- Checks on arrival: an officer's kinds only from officers; the rest only
-- from `who` themself (the sender's name is the server's). Good faith
-- otherwise: no checks on whether someone really was out.
--
-- Credit: half-hour blocks, realm time. A block counts for `who` when their
-- spans (not struck) cover at least 15 minutes of it. No cap on a block.
local _, ns = ...
local Patrols = {}
ns.Patrols = Patrols

Patrols.MAP = 1440            -- Ashenvale
Patrols.BLOCK = 1800          -- a half hour
Patrols.COUNTS = 900          -- seconds out in a block for it to count
local CHUNK = 600             -- a running stretch is sent this often
local AFK_PAUSE = 300         -- (the game marks AFK itself after 5 min idle)
local ASK_AFTER = 300         -- paused this long: "Still on patrol?"
local GIVE_UP = 900           -- paused this long, no answer: it ends when it paused
local LIVE_FOR = 900          -- a session with nothing heard this long is over
local RESUME = 300            -- a reload or relog this soon carries the patrol on
local FIRST_ASK = 14 * 86400  -- a client with nothing asks for this far back
local CATCHUP_MAX = 400
local NOTE_MAX = 80
local seq = 0

local KINDS = { live = true, span = true, ["end"] = true, sign = true, cancel = true, add = true, strike = true }
local OFFICER_KINDS = { add = true, strike = true }

local function now() return ns.try(GetServerTime) or time() end
Patrols.Now = now

local function store()
    ns.db.patrols = ns.db.patrols or {}
    return ns.db.patrols
end

local function clean(s, max)
    s = tostring(s or ""):gsub("[|\r\n]", " ")
    if max and #s > max then s = s:sub(1, max) end
    return s
end

local function isOfficer(key)
    if not key then return false end
    if ns.Ledger and ns.Ledger.IsAdmin then return ns.Ledger.IsAdmin(key) end
    return ns.Roster and ns.Roster.IsOfficer(key) and true or false
end
Patrols.IsOfficer = isOfficer

---------------------------------------------------------------------------
-- Realm time: half hours and days as the realm counts them (Central).
---------------------------------------------------------------------------
local function offset() return ns.Leaderboard and ns.Leaderboard.RealmOffset and ns.Leaderboard.RealmOffset() or 0 end
Patrols.Offset = offset

-- The block a moment falls in, and when block `b` starts.
function Patrols.BlockOf(t, off) return math.floor((t + (off or offset())) / Patrols.BLOCK) end
function Patrols.BlockStart(b, off) return b * Patrols.BLOCK - (off or offset()) end

-- The realm day a moment falls in (days since 1970-01-01), and its start.
function Patrols.DayOf(t, off) return math.floor((t + (off or offset())) / 86400) end
function Patrols.DayStart(d, off) return d * 86400 - (off or offset()) end

-- The Monday (a day number) of the week day `d` is in. (1970-01-01 was a Thursday.)
function Patrols.WeekOf(d) return d - (d + 3) % 7 end

---------------------------------------------------------------------------
-- The record
---------------------------------------------------------------------------
local badgeCache             -- (Patrols.BadgeCounts, until the record changes)
local function add(e)
    if type(e) ~= "table" or not e.id then return false end
    local s = store()
    if s[e.id] then return false end
    s[e.id] = e
    badgeCache = nil
    ns.fire("PATROLS", e)
    return true
end

local function fields(e)
    return { "PE", ns.Comm.PROTO, e.id, e.kind, e.at, e.who or "", e.from or "", e.to or "", e.ref or "", clean(e.note, NOTE_MAX), e.by or "" }
end

local function newId()
    seq = seq + 1
    return ("%x%x%03x"):format(now(), math.random(0, 0xffff), seq % 4096)
end

local function publish(e, nowSend)
    add(e)
    if nowSend then ns.Comm.SendNow(fields(e), "GUILD") else ns.Comm.Send(fields(e), "GUILD") end
    return e
end

-- The words that end or take back something (end, cancel, strike): at once,
-- past any queue, and again a little later. Lost, they leave a patrol "out"
-- on others' screens for hours, or a sign-up standing (12-29). Dupes are
-- dropped by id.
local RESEND = 45
local function publishSure(e)
    publish(e, true)
    ns.after(RESEND, function() ns.Comm.Send(fields(e), "GUILD") end, "patrol resend")
    return e
end

local function make(kind, t)
    t = t or {}
    t.id, t.kind, t.at = newId(), kind, t.at or now()
    t.who = t.who or ns.meKey
    return t
end

function Patrols.Find(id) return id and store()[id] end

-- Every event, oldest first.
function Patrols.Events()
    local list = {}
    for _, e in pairs(store()) do list[#list + 1] = e end
    table.sort(list, function(a, b)
        if a.at ~= b.at then return a.at < b.at end
        return a.id < b.id
    end)
    return list
end

local function struck()
    local out = {}
    for _, e in pairs(store()) do
        if e.kind == "strike" and e.ref then out[e.ref] = e end
    end
    return out
end
function Patrols.StrikeOf(id) return struck()[id] end

local function cancelled()
    local out = {}
    for _, e in pairs(store()) do
        if e.kind == "cancel" and e.ref then
            local s = store()[e.ref]
            if not s or s.who == e.who then out[e.ref] = e end
        end
    end
    return out
end

---------------------------------------------------------------------------
-- Credit
---------------------------------------------------------------------------
-- Spans that count, for `who` (nil: everyone): { who, from, to, id, officer }.
function Patrols.Spans(who, from, to)
    local x = struck()
    local list = {}
    for _, e in pairs(store()) do
        if (e.kind == "span" or e.kind == "add") and not x[e.id] and (not who or e.who == who)
                and e.from and e.to and e.to > e.from
                and (not from or e.to > from) and (not to or e.from < to) then
            list[#list + 1] = { who = e.who, from = e.from, to = e.to, id = e.id, officer = e.kind == "add" }
        end
    end
    table.sort(list, function(a, b) return a.from < b.from end)
    return list
end

-- Seconds out in each block: who -> block -> seconds (overlaps merged, so a
-- span heard twice, or an officer's add over a span, never counts twice).
function Patrols.Coverage(from, to, off)
    off = off or offset()        -- (the Patrols tab passes its view's: local time if that's on)
    local by = {}
    for _, s in ipairs(Patrols.Spans(nil, from, to)) do
        by[s.who] = by[s.who] or {}
        local l = by[s.who]
        l[#l + 1] = s
    end
    local out = {}
    for who, l in pairs(by) do
        local merged, cur = {}, nil
        for _, s in ipairs(l) do
            if cur and s.from <= cur[2] then
                if s.to > cur[2] then cur[2] = s.to end
            else
                cur = { s.from, s.to }; merged[#merged + 1] = cur
            end
        end
        local blocks = {}
        for _, m in ipairs(merged) do
            local a, b = m[1], m[2]
            if from and a < from then a = from end
            if to and b > to then b = to end
            local blk = Patrols.BlockOf(a, off)
            while a < b do
                local edge = Patrols.BlockStart(blk + 1, off)
                local stop = math.min(edge, b)
                blocks[blk] = (blocks[blk] or 0) + (stop - a)
                a, blk = stop, blk + 1
            end
        end
        out[who] = blocks
    end
    return out
end

-- Blocks that count: who -> { block = true }, within [from, to).
function Patrols.Credited(from, to)
    local out = {}
    for who, blocks in pairs(Patrols.Coverage(from, to)) do
        for b, secs in pairs(blocks) do
            if secs >= Patrols.COUNTS then
                out[who] = out[who] or {}
                out[who][b] = true
            end
        end
    end
    return out
end

-- How many blocks count for each guildie from `from` to `to`: who -> n.
function Patrols.Counts(from, to)
    local out = {}
    for who, set in pairs(Patrols.Credited(from, to)) do
        local n = 0
        for _ in pairs(set) do n = n + 1 end
        out[who] = n
    end
    return out
end

-- For the patrol badges (Badges.Compute): a half hour that counts is a
-- patrol. Everyone's, worked out once until the record changes:
-- key -> { total, weeks = { [leaderboard week] = n }, lastAt }. (Badge
-- weeks are the badges' own, the leaderboard's: Tuesday resets.)
function Patrols.BadgeCounts(key)
    if not badgeCache then
        badgeCache = {}
        local off = offset()
        local weekOf = ns.Leaderboard and ns.Leaderboard.WeekOf
        for who, set in pairs(Patrols.Credited()) do
            local c = { total = 0, weeks = {}, lastAt = nil }
            for b in pairs(set) do
                local at = Patrols.BlockStart(b, off)
                c.total = c.total + 1
                if weekOf then
                    local w = weekOf(at)
                    c.weeks[w] = (c.weeks[w] or 0) + 1
                end
                local fin = at + Patrols.BLOCK
                if not c.lastAt or fin > c.lastAt then c.lastAt = fin end
            end
            badgeCache[who] = c
        end
    end
    return badgeCache[key]
end

-- The week (Monday's day number) a moment's in, and its bounds.
function Patrols.WeekBounds(t, off)
    off = off or offset()
    local mon = Patrols.WeekOf(Patrols.DayOf(t or now(), off))
    return Patrols.DayStart(mon, off), Patrols.DayStart(mon + 7, off), mon
end

---------------------------------------------------------------------------
-- Sign-ups
---------------------------------------------------------------------------
-- Sign-ups that stand (not cancelled, not struck), touching [from, to).
function Patrols.Signs(from, to)
    local x, c = struck(), cancelled()
    local list = {}
    for _, e in pairs(store()) do
        if e.kind == "sign" and not x[e.id] and not c[e.id] and e.from and e.to
                and (not from or e.to > from) and (not to or e.from < to) then
            list[#list + 1] = e
        end
    end
    table.sort(list, function(a, b) return a.from < b.from end)
    return list
end

-- Sign up for the half hours from `from` to `to` (rounded out to blocks).
-- This week and next only; not in the past. Returns the event or nil, why.
function Patrols.SignUp(from, to)
    local off = offset()
    from = Patrols.BlockStart(Patrols.BlockOf(from, off), off)
    to = Patrols.BlockStart(Patrols.BlockOf(to - 1, off) + 1, off)
    local t = now()
    if to <= from then return nil, "Pick a time." end
    if from < Patrols.BlockStart(Patrols.BlockOf(t, off), off) then return nil, "That time has passed. Start a patrol instead." end
    local _, weekEnd = Patrols.WeekBounds(t, off)
    if to > weekEnd + 7 * 86400 then return nil, "Sign-ups go up to the end of next week." end
    if to - from > 12 * 3600 then return nil, "That's more than 12 hours." end
    for _, e in ipairs(Patrols.Signs(from, to)) do
        if e.who == ns.meKey then return nil, "You're already signed up then." end
    end
    return publish(make("sign", { from = from, to = to }))
end

function Patrols.Cancel(signId)
    local s = Patrols.Find(signId)
    if not (s and s.kind == "sign" and s.who == ns.meKey) then return nil, "That isn't your sign-up." end
    if cancelled()[signId] then return nil, "Already cancelled." end
    return publishSure(make("cancel", { ref = signId }))
end

-- My sign-ups still to come, soonest first.
function Patrols.MySigns()
    local t, out = now(), {}
    for _, e in ipairs(Patrols.Signs(t)) do
        if e.who == ns.meKey then out[#out + 1] = e end
    end
    return out
end

-- Did a sign-up's patrol happen? (Any of its time out.) For no-shows.
function Patrols.Showed(sign)
    return #Patrols.Spans(sign.who, sign.from, sign.to) > 0
end

---------------------------------------------------------------------------
-- Officers
---------------------------------------------------------------------------
function Patrols.Add(who, from, to, note)
    if not isOfficer(ns.meKey) then return nil, "Only officers can add a patrol for someone." end
    if not (who and ns.Roster.Get(who)) then return nil, "Pick a guildie on the roster." end
    if not (from and to and to > from) then return nil, "Pick a time." end
    if to > now() + 300 then return nil, "That hasn't happened yet." end
    if to - from > 8 * 3600 then return nil, "That's more than 8 hours." end
    return publish(make("add", { by = ns.meKey, who = who, from = from, to = to, note = clean(note, NOTE_MAX) }))
end

function Patrols.Strike(id, note)
    if not isOfficer(ns.meKey) then return nil, "Only officers can strike a patrol." end
    local e = Patrols.Find(id)
    if not (e and (e.kind == "span" or e.kind == "add" or e.kind == "sign")) then return nil, "Nothing to strike." end
    if struck()[id] then return nil, "Already struck." end
    note = clean(note, NOTE_MAX)
    if note == "" then return nil, "Say why." end
    return publishSure(make("strike", { by = ns.meKey, who = e.who, ref = id, note = note }))
end

---------------------------------------------------------------------------
-- Who's out now
---------------------------------------------------------------------------
-- Patrol news from a guildie (their live, span, PZ, PJ): key -> GetTime.
-- Only this keeps their session "out": not just any message from them
-- (12-29: an end that never arrived kept people out for as long as they
-- were online, a chip moving on through every half hour).
local patrolHeard = {}
Patrols.patrolHeard = patrolHeard

-- Sessions running: { who, sid, since, last }, longest out first. One
-- each: a guildie's newer session means their older one is over.
function Patrols.OutNow()
    local t = now()
    local sessions, newestOf = {}, {}
    for _, e in pairs(store()) do
        if e.kind == "live" then
            local s = { who = e.who, sid = e.id, since = e.from or e.at, last = e.at }
            sessions[e.id] = s
            local n = newestOf[e.who]
            if not n or s.since > n.since or (s.since == n.since and s.sid > n.sid) then newestOf[e.who] = s end
        end
    end
    for id, s in pairs(sessions) do
        if newestOf[s.who] ~= s then sessions[id] = nil end
    end
    for _, e in pairs(store()) do
        local s = e.ref and sessions[e.ref]
        if s and e.who == s.who then
            if e.kind == "end" then s.ended = true
            elseif e.kind == "span" and (e.to or 0) > s.last then s.last = e.to end
        end
    end
    local out = {}
    for _, s in pairs(sessions) do
        local heard = patrolHeard[s.who]
        local last = s.last
        if s.who ~= ns.meKey and heard then last = math.max(last, t - (ns.now() - heard)) end
        if s.who == ns.meKey then
            if Patrols.Session() and Patrols.Session().sid == s.sid then out[#out + 1] = s end
        elseif not s.ended and t - last < LIVE_FOR then
            out[#out + 1] = s
        end
    end
    table.sort(out, function(a, b) return a.since < b.since end)
    return out
end

---------------------------------------------------------------------------
-- My patrol (the session). db.char.patrol carries it over a reload:
-- { sid, since, seg (a stretch out started), paused (when it paused) }.
---------------------------------------------------------------------------
-- (MoonwardensDB is account-wide: kept per character, so an alt logging in
-- never takes over a main's patrol)
local function sessions()
    ns.db.char = ns.db.char or {}
    if type(ns.db.char.patrol) ~= "table" or ns.db.char.patrol.sid then ns.db.char.patrol = {} end
    return ns.db.char.patrol
end
local function mine() return ns.meKey and sessions()[ns.meKey] end
function Patrols.Session() return mine() end

local function setMine(s) if ns.meKey then sessions()[ns.meKey] = s end end

local function inZone()
    local m = ns.Position and ns.Position.ReadMine and ns.Position.ReadMine()
    if m ~= Patrols.MAP then return false end
    if ns.try(UnitIsAFK, "player") == true then return false end
    return true
end
Patrols.InZone = inZone

local function closeStretch(s, at, nowSend)
    if s.seg and at > s.seg then
        publish(make("span", { from = s.seg, to = at, ref = s.sid }), nowSend)
    end
    s.seg = nil
end

-- Start a patrol. Time counts while I'm in Ashenvale.
function Patrols.Start()
    if mine() then return nil, "You're already on patrol." end
    local t = now()
    local live = publish(make("live", { from = t }))
    local s = { sid = live.id, since = t }
    if inZone() then s.seg = t else s.paused = t end
    setMine(s)
    ns.fire("PATROL_STATE", "start")
    return s
end

-- End my patrol at `at` (default now).
function Patrols.End(at, nowSend)
    local s = mine()
    if not s then return nil, "You're not on patrol." end
    at = at or now()
    closeStretch(s, at, nowSend)
    publishSure(make("end", { ref = s.sid, to = at }))
    setMine(nil)
    ns.fire("PATROL_STATE", "end")
    return true
end

-- "I'm heading back": the question goes until it's needed again.
function Patrols.KeepGoing()
    local s = mine()
    if s and s.paused then s.asked = nil; s.paused = now() end
    ns.fire("PATROL_STATE", "resume")
end

-- How long I've been out this patrol (counted time), and paused or not.
function Patrols.Elapsed()
    local s = mine()
    if not s then return 0 end
    local n = 0
    for _, e in pairs(store()) do
        if e.kind == "span" and e.ref == s.sid and e.who == ns.meKey then n = n + (e.to - e.from) end
    end
    if s.seg then n = n + (now() - s.seg) end
    return n, s.paused ~= nil
end

function Patrols.Tick()
    local s = mine()
    if not s then return end
    local t = now()
    if inZone() then
        if not s.seg then
            s.seg, s.paused, s.asked = t, nil, nil
            ns.fire("PATROL_STATE", "resume")
        elseif t - s.seg >= CHUNK then
            closeStretch(s, t); s.seg = t
        end
    else
        if s.seg then
            closeStretch(s, t)
            s.paused = t
            ns.fire("PATROL_STATE", "pause")
        end
        s.paused = s.paused or t
        if t - s.paused >= GIVE_UP then
            Patrols.End(s.paused)
        elseif t - s.paused >= ASK_AFTER and not s.asked then
            s.asked = true
            ns.fire("PATROL_STATE", "ask")
        end
    end
end

-- Logging out: what's open goes now (the queue won't get another pump).
-- A reload keeps the patrol (db.char): back within RESUME, it carries on.
local function onLogout()
    local s = mine()
    if not s then return end
    local t = now()
    closeStretch(s, t, true)
    s.paused, s.leftAt = s.paused or t, t
end

local function resumeAfterLogin()
    local s = mine()
    if not s then return end
    if s.leftAt and now() - s.leftAt > RESUME then
        local at = s.paused or s.leftAt
        s.seg = nil
        Patrols.End(at)
        ns.print("your patrol ended when you logged out.")
        return
    end
    s.leftAt = nil
end

---------------------------------------------------------------------------
-- Where patrollers are: the game's own subzone name, sent by a patroller's
-- client as it changes (PZ|1|subzone), for "Out on patrol now".
---------------------------------------------------------------------------
local where = {}            -- key -> { text, at (GetTime) }
local WHERE_EVERY = 20      -- at most this often
local lastWhere, whereAt, whereQueued = nil, -100, false

local function subzone()
    local t = ns.try(GetSubZoneText)
    if type(t) ~= "string" or t == "" then t = ns.try(GetZoneText) end
    return type(t) == "string" and t ~= "" and clean(t, 40) or nil
end

local function sendWhere(force)
    if not mine() or ns.Position.ReadMine() ~= Patrols.MAP then return end
    local t = subzone()
    if not t or (t == lastWhere and not force) then return end
    if ns.now() - whereAt < WHERE_EVERY then
        if not whereQueued then
            whereQueued = true
            ns.after(WHERE_EVERY - (ns.now() - whereAt) + 0.1, function() whereQueued = false; sendWhere() end, "patrol where")
        end
        return
    end
    lastWhere, whereAt = t, ns.now()
    where[ns.meKey] = { text = t, at = ns.now() }
    ns.Comm.Send({ "PZ", ns.Comm.PROTO, t }, "GUILD")
end
Patrols.SendWhere = sendWhere

local function onPZ(f, sender, key)
    local t = f[3]
    if not key or type(t) ~= "string" or t == "" then return end
    where[key] = { text = clean(t, 40), at = ns.now() }
    patrolHeard[key] = ns.now()
    ns.fire("PATROL_WHERE", key)
end

-- Where a patroller is: their subzone (heard in the last 15 min), else
-- "Ashenvale" if the guild map has them there; "away" if it has them elsewhere.
function Patrols.Where(key)
    if key == ns.meKey and mine() then
        if ns.Position.ReadMine() == Patrols.MAP then return subzone() end
        return "away", true
    end
    local w = where[key]
    local g = ns.Position.Get(key)
    if g and g.map and g.map ~= Patrols.MAP then return "away", true end
    if w and ns.now() - w.at < LIVE_FOR then return w.text end
    if g and g.map == Patrols.MAP then return "Ashenvale" end
    return nil
end

---------------------------------------------------------------------------
-- Auto-join: patrollers with the box ticked end up in one group.
-- PJ|1|sid|grouped    "I'm on patrol, invite me" (on Start, and when I join
--                     or leave a group while out); grouped: 1 if I'm in one.
-- Who invites a newcomer: the leader of a group with a patroller in it (an
-- assist, if its leader isn't a patroller with the addon). If no patroller
-- is grouped, the first one out (box ticked) leads: invites, and the group
-- forms around them. A newcomer accepts an invite from anyone on patrol.
-- Leaving the group never ends a patrol (layers: some leave to hop).
---------------------------------------------------------------------------
local joinState = {}        -- key -> { sid, grouped, at (GetTime) }
local invitedFor = {}       -- session id -> true (one invite each)
local lastGrouped

local function autoJoin() return ns.db.patrolAutoJoin ~= false end
local function grouped() return (ns.try(GetNumGroupMembers) or 0) > 0 end

local function sendJoin()
    local s = mine()
    if not (s and autoJoin()) then return end
    lastGrouped = grouped()
    ns.Comm.Send({ "PJ", ns.Comm.PROTO, s.sid, lastGrouped and 1 or 0 }, "GUILD")
end
Patrols.SendJoin = sendJoin

local function outBy()
    local by = {}
    for _, s in ipairs(Patrols.OutNow()) do by[s.who] = s end
    return by
end

-- Should my client invite `key` (a patroller who wants in)? Pure, for tests.
function Patrols.ShouldInvite(key)
    local s = mine()
    if not (s and autoJoin()) or key == ns.meKey then return false end
    local out = outBy()
    if not out[key] then return false end
    local inGroup = ns.Alert and ns.Alert.GroupKeys and ns.Alert.GroupKeys() or {}
    if inGroup[key] then return false end
    if grouped() then
        if ns.try(UnitIsGroupLeader, "player") == true then return true end
        if ns.try(IsInRaid) == true and ns.try(UnitIsGroupAssistant, "player") == true then
            -- (an assist: only if the leader isn't a patroller who'd do it)
            local lead
            for i = 1, ns.try(GetNumGroupMembers) or 0 do
                if ns.try(UnitIsGroupLeader, "raid" .. i) == true then lead = ns.unitKey("raid" .. i) end
            end
            return not (lead and out[lead] and joinState[lead])
        end
        return false
    end
    -- Nobody's group to join: the first one out (box ticked, not grouped) leads.
    for k, o in pairs(out) do
        local j = joinState[k]
        if k ~= key and k ~= ns.meKey and j and j.sid == o.sid then
            if j.grouped then return false end
            if o.since < s.since or (o.since == s.since and k < ns.meKey) then return false end
        end
    end
    return true
end

local function onPJ(f, sender, key)
    local sid, g = f[3], f[4] == "1"
    if not key or type(sid) ~= "string" then return end
    joinState[key] = { sid = sid, grouped = g, at = ns.now() }
    patrolHeard[key] = ns.now()
    if g or invitedFor[sid] then return end
    -- (a moment's wait: the leader's client goes first if it's quicker,
    -- and a live event sent just before has time to arrive)
    ns.after(1 + math.random() * 1.5, function()
        if invitedFor[sid] or not Patrols.ShouldInvite(key) then return end
        local m = ns.Roster.Get(key)
        local address = m and m.address or ns.address(sender)
        if not address then return end
        invitedFor[sid] = true
        if ns.Alert and ns.Alert.Invite then ns.Alert.Invite({ key = key, address = address }) end
    end, "patrol invite")
end

-- An invite from someone on patrol, while I'm on patrol with the box ticked.
local function onInvite(name)
    if not (mine() and autoJoin()) then return end
    local key = ns.key(name)
    if not (key and outBy()[key]) then return end
    pcall(AcceptGroup)
    -- (the game's invite box is left to the game: StaticPopup_Hide taints)
end

local function onGroupChanged()
    if not (mine() and autoJoin()) then return end
    if grouped() ~= lastGrouped then sendJoin() end
end

---------------------------------------------------------------------------
-- Messages
---------------------------------------------------------------------------
local function decode(f)
    local e = { id = f[3], kind = f[4], at = tonumber(f[5]), who = f[6] ~= "" and f[6] or nil,
        from = tonumber(f[7]), to = tonumber(f[8]), ref = f[9] ~= "" and f[9] or nil,
        note = f[10] ~= "" and f[10] or nil, by = f[11] ~= "" and f[11] or nil }
    if type(e.id) ~= "string" or #e.id > 24 or not e.at or not KINDS[e.kind] or not e.who then return nil end
    if (e.kind == "span" or e.kind == "add" or e.kind == "sign") and not (e.from and e.to and e.to > e.from) then return nil end
    if (e.kind == "end" or e.kind == "cancel" or e.kind == "strike") and not e.ref then return nil end
    if e.kind == "span" and e.to - e.from > 2 * CHUNK then return nil end
    return e
end

-- Catching up (AskCatchUp): what came by whisper since I asked.
local catch = { got = 0, newest = 0, rounds = 0 }
local function catchHeard(e)
    catch.got = catch.got + 1
    if e.at > catch.newest then catch.newest = e.at end
end

local function onPE(f, sender, key, channel)
    local e = decode(f)
    if not e then return end
    if OFFICER_KINDS[e.kind] then
        -- Sent by its maker: the maker is the sender, whatever it says.
        -- Passed on in a catch-up: taken on the sender's word (as the Ledger).
        if channel == "GUILD" then e.by = key end
        if not isOfficer(e.by) then return end
    elseif channel == "GUILD" and e.who ~= key then
        return
    end
    if channel == "GUILD" and (e.kind == "live" or e.kind == "span") then patrolHeard[key] = ns.now() end
    if channel == "GUILD" and e.kind == "end" then patrolHeard[key] = nil end
    if channel == "WHISPER" then catchHeard(e) end
    add(e)
end

-- After a login, my own sign-ups and cancels (an officer: adds and
-- strikes too) of the last 3 days go to the guild again: they're what put
-- names on the schedule, and a catch-up from a guildie who never had one
-- can't bring it (see Ledger.ResendMine). Not the sheet's: every client
-- makes those itself. Not spans: too many, and they're heard as they go.
local RESEND_BACK = 3 * 86400
function Patrols.ResendMine()
    if not (IsInGuild() and ns.meKey) then return 0 end
    local cut = now() - RESEND_BACK
    local list = {}
    for id, e in pairs(store()) do
        local mineKind = ((e.kind == "sign" or e.kind == "cancel") and e.who == ns.meKey)
            or ((e.kind == "add" or e.kind == "strike") and e.by == ns.meKey)
        if mineKind and e.at > cut and id:sub(1, 2) ~= "sh" then list[#list + 1] = e end
    end
    table.sort(list, function(a, b) return a.at < b.at end)
    for _, e in ipairs(list) do ns.Comm.Send(fields(e), "GUILD") end
    return #list
end

local function newest()
    local t = 0
    for _, e in pairs(store()) do if e.at > t then t = e.at end end
    return t
end

-- Catching up: the first replier answers. Officers first: they keep it all
-- (everyone does, but they're the ones expected to).
local function repliers(exclude)
    local list = ns.Leaderboard and ns.Leaderboard.Repliers and ns.Leaderboard.Repliers(exclude) or {}
    table.sort(list, function(a, b)
        local oa, ob = isOfficer(a), isOfficer(b)
        if oa ~= ob then return oa end
        return a < b
    end)
    return list
end
Patrols.Repliers = repliers

local function onPEQ(f, sender, key)
    local since = tonumber(f[3]) or 0
    if repliers(key)[1] ~= ns.meKey then return end
    local list = {}
    for _, e in pairs(store()) do if e.at > since then list[#list + 1] = e end end
    -- (oldest first: a full batch, and the asker asks again from its end)
    table.sort(list, function(a, b) return a.at < b.at end)
    local to = ns.address(sender)
    if not to then return end
    for i = 1, math.min(#list, CATCHUP_MAX) do ns.Comm.Send(fields(list[i]), "WHISPER", to) end
end

-- From the newest event I had when I logged in, not the newest now: in the
-- 22 s before asking, a guildie's span can arrive, and asking after it
-- skipped all I'd missed (12-29: 112 of Kira's spans had no session).
local loginNewest
local CATCH_WAIT, CATCH_ROUNDS = 150, 6
function Patrols.AskCatchUp(since)
    if not IsInGuild() then return end
    if not since then
        local n = loginNewest or newest()
        since = n > 0 and math.max(0, n - 60) or (now() - FIRST_ASK)
        catch.rounds = 0
    end
    catch.got, catch.newest, catch.rounds = 0, 0, catch.rounds + 1
    ns.Comm.Send({ "PEQ", ns.Comm.PROTO, since }, "GUILD")
    ns.after(CATCH_WAIT, function()
        -- (a full batch: there may be more)
        if catch.got >= CATCHUP_MAX and catch.rounds < CATCH_ROUNDS then
            Patrols.AskCatchUp(math.max(0, catch.newest - 60))
        end
    end, "patrol catch-up more")
end

---------------------------------------------------------------------------
-- The sheet's sign-ups (ScheduleImport.lua, baked by
-- tools_import_schedule.py): each becomes a sign-up for the guildie it
-- names, on every client alike - the same id everywhere, so it's one event
-- however many clients add it, and its guildie can cancel it as their own.
-- Names are as typed in the sheet: the full name, else a first name only
-- one guildie has, else a name one letter off only one guildie's.
---------------------------------------------------------------------------
local function hash(s)
    local h = 5381
    for i = 1, #s do h = (h * 33 + s:byte(i)) % 4294967296 end
    return h
end

local function near(a, b)            -- one letter added, dropped or changed
    if a == b then return true end
    local la, lb = #a, #b
    if math.abs(la - lb) > 1 then return false end
    local i = 1
    while i <= la and i <= lb and a:sub(i, i) == b:sub(i, i) do i = i + 1 end
    if la == lb then return a:sub(i + 1) == b:sub(i + 1) end
    if la > lb then return a:sub(i + 1) == b:sub(i) end
    return a:sub(i) == b:sub(i + 1)
end

function Patrols.MatchName(name)
    local key = ns.key(name)
    if not key then return nil end
    if ns.Roster.Get(key) then return key end
    local first = key:match("^(%S+)$")
    local found
    for k in pairs(ns.Roster.All()) do
        local hit
        if first then hit = k:match("^(%S+)") == first else hit = near(key, k) end
        if hit then
            if found then return nil end   -- (two could be meant: neither)
            found = k
        end
    end
    return found
end

local unmatched = {}
function Patrols.ImportSheet()
    local list = ns.SCHEDULE_IMPORT
    if not (list and ns.Roster.Loaded()) then return 0 end
    local t, n = now(), 0
    unmatched = {}
    for _, row in ipairs(list) do
        local name, from, to = row[1], row[2], row[3]
        if to > t then
            local id = ("sh%x%08x"):format(from, hash(name))
            local who = Patrols.MatchName(name)
            if not who then
                unmatched[name] = true
            elseif not store()[id] then
                local dup = false
                for _, e in ipairs(Patrols.Signs(from, to)) do if e.who == who then dup = true end end
                if not dup then
                    add({ id = id, kind = "sign", at = ns.SCHEDULE_IMPORT_AT or from, who = who, from = from, to = to, note = "from the sheet" })
                    n = n + 1
                end
            end
        end
    end
    return n
end
function Patrols.Unmatched()
    local l = {}
    for k in pairs(unmatched) do l[#l + 1] = k end
    table.sort(l)
    return l
end

ns.onLogin(function()
    ns.Comm.handlers.PE = onPE
    ns.Comm.handlers.PEQ = onPEQ
    ns.Comm.handlers.PZ = onPZ
    ns.Comm.handlers.PJ = onPJ
    ns:On("PARTY_INVITE_REQUEST", onInvite)
    ns:On("GROUP_ROSTER_UPDATE", onGroupChanged)
    for _, ev in ipairs({ "ZONE_CHANGED", "ZONE_CHANGED_INDOORS", "ZONE_CHANGED_NEW_AREA" }) do
        ns:On(ev, function() sendWhere() end)
    end
    ns.listen("PATROL_STATE", function(k)
        if k == "start" or k == "resume" then sendWhere(true) end
        if k == "start" then sendJoin() end
    end)
    store()
    loginNewest = newest()
    resumeAfterLogin()
    ns:On("PLAYER_LOGOUT", onLogout)
    ns.every(5, Patrols.Tick, "patrol tick")
    ns.after(22, function() Patrols.AskCatchUp() end, "patrol catch-up")
    ns.after(40, function() Patrols.ResendMine() end, "patrol resend mine")
    local lastImport = -60
    ns.listen("ROSTER", function()
        if ns.now() - lastImport < 60 then return end
        lastImport = ns.now()
        Patrols.ImportSheet()
    end)
end, "patrols")

ns.slash.patrol = { help = "open the Patrols tab (start | end | status | mode | sightings | import)", fn = function(rest)
    local arg = (rest or ""):lower():match("%S+") or ""
    if arg == "start" then
        local s, why = Patrols.Start()
        ns.print(s and "on patrol. Time counts while you're in Ashenvale." or why)
    elseif arg == "end" then
        local ok, why = Patrols.End()
        ns.print(ok and "patrol ended." or why)
    elseif arg == "mode" and ns.PatrolMode then
        ns.PatrolMode.Set(not ns.PatrolMode.On())
        ns.print("patrol mode is " .. (ns.PatrolMode.On() and "on: open the Ashenvale map." or "off."))
    elseif arg == "sightings" and ns.PatrolMode then
        local st = ns.PatrolMode.Stats()
        ns.print(("sightings: %d seen by me, %d messages sent, %d received, %d kept."):format(
            st.seen, st.sent, st.recv, #ns.PatrolMode.Recent()))
    elseif arg == "import" then
        local n = Patrols.ImportSheet()
        local miss = Patrols.Unmatched()
        ns.print(("sheet sign-ups: %d added now; %d of the sheet's names not matched to a guildie%s"):format(
            n, #miss, #miss > 0 and (": " .. table.concat(miss, ", ")) or "."))
    elseif arg == "status" then
        local n, paused = Patrols.Elapsed()
        if mine() then ns.print(("on patrol, %d min out%s."):format(math.floor(n / 60), paused and " (paused)" or ""))
        else ns.print("not on patrol.") end
        local wkFrom, wkTo = Patrols.WeekBounds()
        ns.print(("this week: %d half hours."):format(Patrols.Counts(wkFrom, wkTo)[ns.meKey] or 0))
    elseif ns.Patrols.Open then
        ns.Patrols.Open()
    end
end }
