-- Core: namespace, saved settings, events, timers, safe reads, slash command.
local ADDON, ns = ...
ns.VERSION = "0.9.1"
_G.Moonwardens = ns -- for /dump and other addons; nothing reads it back

---------------------------------------------------------------------------
-- Safe reads. Forever runs 12.x UI code: some values are "secret" and any
-- comparison or arithmetic on them is an error. Everything read from a unit,
-- the map or the roster goes through readable() or try().
---------------------------------------------------------------------------
function ns.readable(v)
    if v == nil then return true end
    if canaccessvalue then
        local ok, r = pcall(canaccessvalue, v)
        if ok then return r and true or false end
    end
    if issecretvalue then
        local ok, r = pcall(issecretvalue, v)
        if ok then return not r end
    end
    return true
end
local readable = ns.readable

-- Call f(...) and return its results only if the call worked and the first
-- result is readable; otherwise nothing.
-- (No table: it's called many times a second, and each would be garbage.)
local function tried(ok, ...)
    if not ok or not readable((...)) then return end
    return ...
end
function ns.try(f, ...)
    if type(f) ~= "function" then return end
    return tried(pcall(f, ...))
end

function ns.now() return GetTime() end

-- In a battleground (or arena)? There the guild window's member details are
-- secret, and the game's own roster code errors if anything of ours has
-- touched the window: we leave it to the game there (GuildTabs, RosterLayer,
-- GuildInfoStats).
function ns.InBattleground()
    local inside, kind = ns.try(IsInInstance)
    return inside == true and (kind == "pvp" or kind == "arena")
end
ns.BG_GUILD_NOTE = "Moonwardens' guild window tabs and roster extras are off in battlegrounds."

-- Is this character in the Moonwardens? Guildies' locations (map dots,
-- alerts, patrol whereabouts and sightings, layers) are only sent, taken in
-- and shown then: another guild with the addon, a guildless alt, or an alt
-- logging in after a Moonwarden (the saved dots and alerts are account-wide)
-- sees none. Checked at most once a second; a name the game hides (a
-- battleground) keeps the last answer. Not in a guild, or the name not known
-- yet (just after login), is no.
ns.GUILD_NAME = "Moonwardens"
local inMoonwardens, checkedAt = false, -10
function ns.InMoonwardens()
    local t = GetTime()
    if t - checkedAt < 1 then return inMoonwardens end
    checkedAt = t
    local okG, guilded = pcall(IsInGuild)
    if not okG or not ns.readable(guilded) then return inMoonwardens end
    if guilded ~= true then inMoonwardens = false; return false end
    local ok, name = pcall(GetGuildInfo, "player")
    if not ok or not ns.readable(name) then return inMoonwardens end    -- (hidden: as it was)
    inMoonwardens = name == ns.GUILD_NAME
    return inMoonwardens
end

-- Layers: off for the stable release (the detection is too unsure to show).
-- Off, nothing reads or works out a layer: no creature or nameplate reading
-- (Layer.lua), no sightings or layer numbers between guildies (LayerLink.lua),
-- no layer panel on the world map, no Layer column on the roster, and the two
-- layer settings hidden. Positions and alerts still carry their layer field,
-- always 0 ("not known"), so older versions read them as before. Every
-- guildie's dot is drawn plain. true brings it all back; nothing was removed.
ns.LAYERS = false

---------------------------------------------------------------------------
-- Names. On Forever a character is "First Surname"; addon senders arrive as
-- "First-Surname" or "First Surname", sometimes with "-Realm" after.
-- key(): stable lowercase id "first surname" for tables.
-- address(): "First-Surname", the form whispers and invites need.
---------------------------------------------------------------------------
function ns.key(name)
    if type(name) ~= "string" or not readable(name) then return nil end
    local a, b = name:gsub("%-", " "):match("^%s*(%S+)%s*(%S*)")
    if not a then return nil end
    if b ~= "" then return (a .. " " .. b):lower() end
    return a:lower()
end

-- The "first surname" key of the player behind a unit token, or nil. (In
-- a battleground the game may give a name as a secret: nil then.)
function ns.unitKey(unit)
    if type(unit) ~= "string" then return nil end
    local first, last = ns.try(UnitName, unit)
    if type(first) ~= "string" or not readable(first) then return nil end
    if type(last) == "string" and readable(last) and last ~= "" then first = first .. " " .. last end
    return ns.key(first)
end

function ns.address(name)
    if type(name) ~= "string" or not readable(name) then return nil end
    local a, b = name:gsub("%-", " "):match("^%s*(%S+)%s*(%S*)")
    if not a then return nil end
    if b ~= "" then return a .. "-" .. b end
    return a
end

function ns.playerName()
    local first, last = ns.try(UnitName, "player")
    if type(first) ~= "string" then return nil end
    if type(last) == "string" and readable(last) and last ~= "" then return first .. " " .. last end
    return first
end

---------------------------------------------------------------------------
-- Saved settings
---------------------------------------------------------------------------
ns.DEFAULTS = {
    alertButton = true, alertButtonLocked = false, alertButtonPos = nil,
    autoInvite = true, autoRaid = true, autoAccept = false, sound = true,
    worldDots = true, otherLayers = true, minimapDots = true,
    layerPlates = true,  -- show nameplates for a moment to read the layer (Layer.lua)
    rpColors = false, rpNames = false, -- totalRP3 profiles on the dots (RP.lua)
    patrolTracker = true, patrolAutoJoin = true, patrolLocalTime = false,   -- (PatrolsUI.lua)
    patrolMode = false, shareSightings = true,     -- (PatrolMode.lua)
    dataCollection = true, minimapAngle = 200, mapKill = false,
}

local function applyDefaults(db)
    for k, v in pairs(ns.DEFAULTS) do
        if db[k] == nil then db[k] = v end
    end
    db.char = db.char or {}
    -- Leaderboard: week -> key -> {n=name, c=count, cls=class}, Tuesday weeks.
    -- (0.6.0-test's Sunday weeks in db.weeks are carried back at login.)
    db.board = db.board or {}
    -- (and month -> key -> the same: calendar months, realm time)
    db.monthBoard = db.monthBoard or {}
    db.kills = db.kills or {}   -- my kill log: character key -> list (Leaderboard.lua)
    db.data = db.data or {}     -- research log
    db.schema = 1
end

---------------------------------------------------------------------------
-- Events: ns:On(event, fn) registers any number of handlers. Errors in one
-- handler are caught so the rest still run; the first few are printed.
---------------------------------------------------------------------------
local frame = CreateFrame("Frame")
ns.frame = frame
local handlers = {}
-- Every error is kept (label -> count, last message), for /mw errors; each
-- label's first is printed (up to 10 labels), so one noisy error can't hide
-- another.
local errors = 0
local errorLog = {}
ns.errorLog = errorLog

function ns.guard(fn, label)
    return function(...)
        local ok, err = pcall(fn, ...)
        if not ok then
            local l = tostring(label or "?")
            local e = errorLog[l]
            if not e then
                errors = errors + 1
                e = { n = 0 }
                errorLog[l] = e
                if errors <= 10 then ns.print("|cffff4040error|r " .. l .. ": " .. tostring(err)) end
            end
            e.n, e.msg, e.at = e.n + 1, tostring(err), time()
        end
    end
end

function ns:On(event, fn)
    if not handlers[event] then
        handlers[event] = {}
        pcall(frame.RegisterEvent, frame, event) -- an unknown event on this client is not fatal
    end
    table.insert(handlers[event], ns.guard(fn, event))
end

frame:SetScript("OnEvent", function(_, event, ...)
    local list = handlers[event]
    if not list then return end
    for i = 1, #list do list[i](...) end
end)

-- Repeating timer with error guard. Returns the ticker (cancel with :Cancel()).
function ns.every(seconds, fn, label)
    return C_Timer.NewTicker(seconds, ns.guard(fn, label))
end

function ns.after(seconds, fn, label)
    C_Timer.After(seconds, ns.guard(fn, label))
end

function ns.print(msg)
    DEFAULT_CHAT_FRAME:AddMessage("|cffffd100Moonwardens:|r " .. tostring(msg))
end

-- Internal messages between modules: ns.listen("ROSTER", fn); ns.fire("ROSTER", ...)
local listeners = {}
function ns.listen(name, fn)
    listeners[name] = listeners[name] or {}
    table.insert(listeners[name], ns.guard(fn, name))
end
function ns.fire(name, ...)
    local l = listeners[name]
    if not l then return end
    for i = 1, #l do l[i](...) end
end

-- Put `f` (a child of UIParent) just under the minimap's bottom-right, in
-- UIParent's terms - not anchored TO the Minimap, which UI suites (Ellesmere,
-- 12-26) hide or replace. No usable minimap: the screen's top-right.
function ns.UnderMinimap(f, dx, dy)
    f:ClearAllPoints()
    local mm = Minimap
    local ok, r, b, ms = pcall(function() return mm:GetRight(), mm:GetBottom(), mm:GetEffectiveScale() end)
    local us = UIParent:GetEffectiveScale()
    if ok and r and b and ms and us and us > 0 and mm:IsVisible() then
        local k = ms / us
        f:SetPoint("TOPRIGHT", UIParent, "BOTTOMLEFT", r * k + (dx or 12), b * k + (dy or -34))
    else
        f:SetPoint("TOPRIGHT", UIParent, "TOPRIGHT", -20, -240)
    end
end

function ns.classColor(classFile)
    local c = classFile and RAID_CLASS_COLORS and RAID_CLASS_COLORS[classFile]
    if c then return c.r, c.g, c.b end
    return 0.8, 0.8, 0.8
end

-- Modules register init functions; they run at PLAYER_LOGIN in order.
local inits = {}
function ns.onLogin(fn, label) inits[#inits + 1] = { fn = fn, label = label } end

ns:On("ADDON_LOADED", function(name)
    if name ~= ADDON then return end
    MoonwardensDB = MoonwardensDB or {}
    applyDefaults(MoonwardensDB)
    ns.db = MoonwardensDB
end)

ns:On("PLAYER_LOGIN", function()
    ns.me = ns.playerName()
    ns.meKey = ns.key(ns.me)
    for _, i in ipairs(inits) do ns.guard(i.fn, i.label)() end
end)

---------------------------------------------------------------------------
-- Slash command: modules add verbs with ns.slash[verb] = { fn, help }.
-- `dev = true`: a tool for testing the addon, for its makers only (ns.DEVS);
-- `allowed()`: only for those it says (officers...). Anyone else never sees
-- it in the lists, and typing it just lists the commands.
---------------------------------------------------------------------------
ns.DEVS = { ["shandor moonfang"] = true, ["kaelith nightbough"] = true }   -- (Shandor; Krylea)
function ns.IsDev(key)
    key = key or ns.meKey
    return key ~= nil and ns.DEVS[key] == true
end
local function usable(c)
    if c.dev and not ns.IsDev() then return false end
    if c.allowed then
        local ok, yes = pcall(c.allowed)
        if not (ok and yes) then return false end
    end
    return true
end
ns.SlashUsable = usable

ns.slash = {}
SLASH_MOONWARDENS1 = "/mw"
SLASH_MOONWARDENS2 = "/moonwardens"
SlashCmdList.MOONWARDENS = function(msg)
    local verb, rest = (msg or ""):match("^%s*(%S*)%s*(.-)%s*$")
    verb = verb:lower()
    local c = ns.slash[verb]
    if c and usable(c) then return c.fn(rest) end
    if verb == "" and ns.ToggleWindow then return ns.ToggleWindow() end
    ns.print("v" .. ns.VERSION .. " commands:")
    local verbs = {}
    for v, cc in pairs(ns.slash) do if usable(cc) then verbs[#verbs + 1] = v end end
    table.sort(verbs)
    for _, v in ipairs(verbs) do ns.print("  /mw " .. v .. " - " .. ns.slash[v].help) end
end

---------------------------------------------------------------------------
-- /mw test: things to try out in game, each its own word ("/mw test
-- badges on"). Modules add them with ns.tests[name] = { usage, help, fn },
-- `dev` and `allowed` as for commands; "/mw test" alone lists the ones
-- I may use.
---------------------------------------------------------------------------
ns.tests = {}
ns.slash.test = { help = "things to try out in game (/mw test for the list)", fn = function(rest)
    local name, arg = (rest or ""):match("^%s*(%S*)%s*(.-)%s*$")
    local t = ns.tests[name:lower()]
    if t and usable(t) then return t.fn(arg) end
    ns.print("things to test in game:")
    local names = {}
    for n, tt in pairs(ns.tests) do if usable(tt) then names[#names + 1] = n end end
    table.sort(names)
    for _, n in ipairs(names) do
        local u = ns.tests[n].usage
        ns.print(("  /mw test %s%s - %s"):format(n, (u and u ~= "") and (" " .. u) or "", ns.tests[n].help))
    end
end }
