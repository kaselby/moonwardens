-- Loads the addon from the .toc under the mock and runs checks.
-- Run from repo root: luajit tests/sim.lua
package.path = "./tests/?.lua;" .. package.path
local W = require("wow")
local fails, passes = 0, 0
local function check(cond, what)
    if cond then passes = passes + 1 else fails = fails + 1; print("FAIL: " .. what) end
end

local ns = {}
for line in io.lines("Moonwardens/Moonwardens.toc") do
    if line:match("%.lua$") then
        local chunk = assert(loadfile("Moonwardens/" .. line))
        chunk("Moonwardens", ns)
        -- (layers are off for release, Core.lua; on here, to keep checking
        -- their code: tests/layers_off.lua checks them off)
        if line == "Core.lua" then ns.LAYERS = true end
    end
end
W.fire("ADDON_LOADED", "Moonwardens")
W.fire("PLAYER_LOGIN")
W.fire("GUILD_ROSTER_UPDATE")

-- Names
check(ns.key("Thalanor-Oakheart") == "thalanor oakheart", "key dash form")
check(ns.key("Thalanor Oakheart-ClassicBetaPvP") == "thalanor oakheart", "key with realm")
check(ns.address("Thalanor Oakheart") == "Thalanor-Oakheart", "address")
check(ns.meKey == "sanalune silverwind", "my key")

-- Roster + stats
check(ns.Roster.Count() == 4, "roster count")
check(ns.Roster.IsMember("caelith shade"), "member")
check(not ns.Roster.IsMember("random stranger"), "non-member")
check(ns.Roster.IsOfficer("sanalune silverwind"), "officer rank")
local s = ns.Roster.Stats(false)
check(s.total == 4 and s.online == 3 and s.max == 2, "stats totals")
check(s.race.NightElf and s.race.NightElf.n == 1 and s.unknownRace == 2, "race counts")
W.races["Player-1-04"] = { "High Order Skyborne", "Skyborne" }
ns.Roster.Build()
check(ns.Roster.Stats(false).race.Skyborne.label == "Skyborne", "race name shortened")
check(s.level[7] == 2 and s.level[5] == 1 and s.level[4] == 1, "level bands")
check(ns.Roster.Stats(true).total == 3, "online-only stats")
-- Garbage: ns.try passes every result on (no table); a rebuild keeps each
-- member's table (the roster updates often), and drops who left.
check(select("#", ns.try(function() return 1, nil, 3 end)) == 3 and select(3, ns.try(function() return 1, nil, 3 end)) == 3
    and ns.try(error) == nil and ns.try(nil) == nil, "try: all results, nothing on an error")
do
    local m = ns.Roster.Get("thalanor oakheart")
    if jit then jit.off() end                          -- (its compiler's own memory would count)
    ns.Roster.Build()
    collectgarbage("collect"); collectgarbage("stop")
    local kb = collectgarbage("count")
    for _ = 1, 20 do ns.Roster.Build() end
    kb = collectgarbage("count") - kb
    collectgarbage("restart")
    if jit then jit.on() end
    check(ns.Roster.Get("thalanor oakheart") == m and m.rank == "Sentinel" and kb < 5, "roster rebuilt in place (" .. kb .. " KB)")
    local gone = table.remove(W.roster)
    ns.Roster.Build()
    check(ns.Roster.Get("caelith shade") == nil and ns.Roster.Count() == 3, "a member who left is dropped")
    W.roster[#W.roster + 1] = gone
    ns.Roster.Build()
    check(ns.Roster.Get("caelith shade") and ns.Roster.Count() == 4, "and back")
end
check(ns.UI.Pct(108, 130) == "83%" and ns.UI.Pct(1, 300) == "<1%" and ns.UI.Pct(0, 5) == "0%" and ns.UI.Pct(1, 0) == "", "percent")

-- Comm: decode, membership, own messages, newer version
local got = {}
ns.Comm.handlers.T = function(f, sender, key) got[#got + 1] = { f = f, key = key } end
W.fire("CHAT_MSG_ADDON", "MWG1", "T|1|hello", "GUILD", "Thalanor-Oakheart")
W.fire("CHAT_MSG_ADDON", "MWG1", "T|1|spoof", "GUILD", "Random-Stranger")
W.fire("CHAT_MSG_ADDON", "MWG1", "T|1|me", "GUILD", "Sanalune-Silverwind")
W.fire("CHAT_MSG_ADDON", "OTHER", "T|1|x", "GUILD", "Thalanor-Oakheart")
check(#got == 1 and got[1].f[3] == "hello" and got[1].key == "thalanor oakheart", "dispatch only guild, not self, right prefix")
W.fire("CHAT_MSG_ADDON", "MWG1", "T|2|future", "GUILD", "Thalanor-Oakheart")
check(#got == 1, "newer protocol ignored")

-- Send queue: spacing and coalescing
for i = 1, 3 do ns.Comm.Send({ "P", 1, i }, "GUILD", nil, "pos") end
ns.Comm.Send({ "X", 1 }, "GUILD")
check(ns.Comm.QueueLength() == 2, "position coalesced")
W.advance(1)
check(#W.sent == 2 and W.sent[1].m == "P|1|3", "queue drained, latest position sent")
check(W.sent[2].at - W.sent[1].at >= 0.25 - 1e-9, "spacing")

-- UI builds and opens. (The pages live on the guild window when it can
-- host them; the mock has none, so here it's our own window, the fallback.)
ns.GuildTabs.Hosting = function() return false end
ns.ToggleWindow()
check(MoonwardensFrame and MoonwardensFrame:IsShown(), "window opens")
-- (The guild's race, class and level stats were the Stats page; they're on
-- the guild window's Info tab now - GuildInfoStats.lua - which the mock
-- doesn't have, so they aren't checked here.)
ns.ToggleWindow(9)
check(MoonwardensFrame.current == 9, "settings page")
W.missingTemplates = { PortraitFrameTemplate = true }
-- The makers' tools (dev): not for me (an officer, not one of them) -
-- hidden from the lists and refused; officers' ones there. Then I'm one.
do
    local from = #W.prints
    SlashCmdList.MOONWARDENS("help")
    SlashCmdList.MOONWARDENS("test")
    local shown = table.concat(W.prints, "\n", from + 1)
    check(not shown:find("/mw debug", 1, true) and not shown:find("/mw comm", 1, true)
        and not shown:find("mapdots", 1, true) and not shown:find("newdots", 1, true) and not shown:find("test fill", 1, true)
        and shown:find("/mw hk", 1, true) and shown:find("test victory", 1, true) and shown:find("test badgepoints", 1, true),
        "the makers' tools hidden from the lists; the rest there:\n" .. shown)
    from = #W.prints
    SlashCmdList.MOONWARDENS("comm")
    check(not W.prints[#W.prints]:find("sent %d") and W.prints[from + 1]:find("commands:", 1, true), "/mw comm refused (just the list)")
    SlashCmdList.MOONWARDENS("test mapdots on")
    check(W.prints[#W.prints] and not W.prints[#W.prints]:find("placed", 1, true), "/mw test mapdots refused")
    check(not ns.IsDev() and ns.IsDev("shandor moonfang") and ns.IsDev("kaelith nightbough"), "the makers: Shandor and Kaelith")
    ns.DEVS[ns.meKey] = true
end
SlashCmdList.MOONWARDENS("comm")
check(W.prints[#W.prints]:find("sent"), "slash comm")
MoonwardensMinimapButton._scripts.OnEnter(MoonwardensMinimapButton)
check(#GameTooltip.lines >= 3, "minimap tooltip")

W.advance(130)
check(W.rosterRequests >= 2, "roster re-requested")


---------------------------------------------------------------------------
-- Phase 2: positions
---------------------------------------------------------------------------
local P = ns.Position
local function lastSent(kind)
    for i = #W.sent, 1, -1 do if W.sent[i].m:sub(1, #kind + 1) == kind .. "|" then return W.sent[i], i end end
end
local function countSent(kind)
    local n = 0
    for _, m in ipairs(W.sent) do if m.m:sub(1, #kind + 1) == kind .. "|" then n = n + 1 end end
    return n
end
W.pos = { 0.52, 0.5 }
W.advance(4)
local m = lastSent("P")
check(m and m.m == "P|1|1440|0.5200|0.5000|0|4|60" and m.ch == "GUILD", "own P sent: " .. tostring(m and m.m))
local before = countSent("P")
W.advance(10)
check(countSent("P") == before, "standing still: no P for 10 s")
W.advance(6)
check(countSent("P") == before + 1, "standing still: P every 15 s")
before = countSent("P")
W.pos = { 0.51, 0.5 }
W.advance(4)
check(countSent("P") == before + 1 and lastSent("P").m:find("0.5100", 1, true), "moved: P within 3 s")
W.combat = true
W.advance(2.5)
check(lastSent("P").m:match("|(%d+)|60$") == "5", "combat flag sent at once")
W.combat = false
W.instance = true
W.advance(2)
check(lastSent("Q") and lastSent("Q").m == "Q|1", "Q in instance")
local qAt = select(2, lastSent("Q"))
W.advance(5)
check(select(2, lastSent("Q")) == qAt and select(2, lastSent("P")) < qAt, "nothing more while in instance")
W.instance = false
W.advance(2)
check(select(2, lastSent("P")) > qAt, "P again after the instance")
W.fire("PLAYER_LEAVING_WORLD")
check(lastSent("Q") and select(2, lastSent("Q")) > qAt, "Q sent at once on loading screen")
W.advance(2)

-- Receiving
local function recv(text, from) W.fire("CHAT_MSG_ADDON", "MWG1", text, "GUILD", from) end
recv("P|1|1440|0.4000|0.6000|0|1|60", "Thalanor-Oakheart")
recv("P|1|1440|0.4500|0.5000|0|0|33", "Caelith-Shade")
recv("P|1|1440|0.3|0.3|0|0|60", "Random-Stranger")
recv("P|1|1440|7|0.3|0|0|60", "Caelith-Shade")
recv("P|1|1440|0.2|0.2|0|0|41", "Velanya-Dawnleaf")   -- offline on the roster
local g = P.Get("thalanor oakheart")
check(g and g.x == 0.4 and g.y == 0.6 and g.level == 60 and P.HasFlag(g, P.FLAG_COMBAT), "P stored")
check(P.Get("caelith shade").x == 0.45, "bad P ignored")
check(P.Get("random stranger") == nil, "stranger's P ignored")
check(P.CountInMyZone() == 2, "count in my zone (offline member dropped): " .. tostring(P.CountInMyZone()))
MoonwardensMinimapButton._scripts.OnEnter(MoonwardensMinimapButton)
check(table.concat(GameTooltip.lines, "\n"):find("2 in your zone", 1, true), "minimap tooltip zone count")
recv("Q|1", "Caelith-Shade")
check(P.Get("caelith shade") == nil, "Q drops the dot")
recv("P|1|1440|0.4500|0.5000|0|0|33", "Caelith-Shade")
W.advance(55)
check(P.CountInMyZone() == 0, "stale dots dropped")

-- Layers seen through positions (a stand-in detector says I'm on 7)
local realLayer = ns.Layer
ns.Layer = { Mine = function() return 7 end }
W.advance(1.5)
recv("P|1|1440|0.4000|0.6000|7|0|60", "Thalanor-Oakheart")
recv("P|1|1440|0.4500|0.5000|3|0|33", "Caelith-Shade")
local list, unknown = P.LayersIn(1440)
check(#list == 2 and list[1].label == "Your layer" and list[1].mine and list[1].n == 2
    and list[2].label == "Another layer" and not list[2].mine and list[2].n == 1 and unknown == 0,
    "layers in zone: yours and another (no agreed numbers yet)")
check(P.Relation(P.Get("thalanor oakheart")) == "same" and P.Relation(P.Get("caelith shade")) == "other", "relation same/other")
recv("P|1|1440|0.4500|0.5000|0|0|33", "Caelith-Shade")
check(P.Relation(P.Get("caelith shade")) == "unknown", "relation unknown")
recv("P|1|1440|0.4500|0.5000|3|0|33", "Caelith-Shade")

-- Conversion between maps
local cx, cy = ns.MapWorld.Convert(1440, 0.5, 0.5, 1414)
check(cx and math.abs(cx - (20000 + 2883.5) / 40000) < 1e-6 and math.abs(cy - (10000 + 1922) / 30000) < 1e-6, "zone to continent")
check(ns.MapWorld.Convert(1440, 0.5, 0.5, 1439) == nil, "off the other zone's map")

---------------------------------------------------------------------------
-- World map
---------------------------------------------------------------------------
WorldMapFrame:Show()
W.advance(0.3)
local dots, used, panel, root = ns.MapWorld.Debug()
check(used == 2, "two dots on the world map: " .. tostring(used))
local tdot
for i = 1, used do if dots[i].g.key == "thalanor oakheart" then tdot = dots[i] end end
check(tdot and tdot._point[2] == root and tdot._point[3] == "TOPLEFT"
    and math.abs(tdot._point[4] - 400) < 1e-6 and math.abs(tdot._point[5] + 0.6 * 667) < 1e-6, "dot placed on the canvas")
check(tdot.rel == "same" and tdot:GetAlpha() == 0.8, "same layer dot: slightly faint (0.8)")
check(panel and panel:IsShown() and panel.head:GetText() == "Layers in Ashenvale", "side panel heading")
check(panel.cards[1] and panel.cards[1].name:GetText() == "Your layer" and panel.cards[1].count:GetText() == "2 guildies"
    and panel.cards[2] and panel.cards[2].name:GetText() == "Another layer" and panel.cards[2].count:GetText() == "1 guildie",
    "layer cards")
-- Hovering a layer card lists who is on it
if panel.cards[1] then
    panel.cards[1]._scripts.OnEnter(panel.cards[1])
    local ctip = table.concat(GameTooltip.lines, "\n")
    check(ctip:find("Your layer", 1, true) and ctip:find("Thalanor Oakheart  level 60", 1, true)
        and ctip:find("Sanalune Silverwind  you", 1, true) and not ctip:find("Caelith", 1, true), "layer card tooltip: " .. ctip)
    panel.cards[1]._scripts.OnLeave(panel.cards[1])
end

-- Hover
GameTooltip:Hide() -- (nobody else's tooltip up: ours steps back for those)
W.cursor = { tdot._cx + 3, tdot._cy - 2 }
W.advance(0.1)
local tip = table.concat(GameTooltip.lines, "\n")
check(GameTooltip:GetOwner() ~= nil and tip:find("Thalanor Oakheart", 1, true) and tip:find("Your layer", 1, true)
    and tip:find("<Moonwardens> Sentinel", 1, true), "hover tooltip")
W.cursor = { 0, 0 }
W.advance(0.1)

-- Other layer hidden by the checkbox
ns.db.otherLayers = false
W.advance(0.3)
dots, used = ns.MapWorld.Debug()
check(used == 1 and dots[1].g.key == "thalanor oakheart", "other layer hidden")
ns.db.otherLayers = true

-- Continent view: converted, panel says how many
W.shownMap = 1414
W.advance(0.3)
dots, used, panel = ns.MapWorld.Debug()
check(used == 2 and panel.empty:GetText():find("2 guildies on this map", 1, true), "continent view")
W.shownMap = 1440

-- Kill switch
SlashCmdList.MOONWARDENS("map off")
dots, used = ns.MapWorld.Debug()
check(ns.db.mapKill and used == 0 and not panel:IsShown(), "map off hides everything")
WorldMapFrame:Hide(); WorldMapFrame:Show()
W.advance(0.3)
dots, used = ns.MapWorld.Debug()
check(used == 0 and not panel:IsShown(), "map stays off on reopen")
SlashCmdList.MOONWARDENS("map on")
WorldMapFrame:Hide(); WorldMapFrame:Show()
W.advance(0.3)
dots, used = ns.MapWorld.Debug()
check(used == 2 and panel:IsShown(), "map on again")
WorldMapFrame:Hide()
W.advance(0.1)

---------------------------------------------------------------------------
-- Minimap (width 100 -> 50 px radius = 233.33 yd)
---------------------------------------------------------------------------
W.pos = { 0.5, 0.5 }
local ppy = 50 / 233.33
local ex, ey = ns.MapMini.Offset(0.5 + 10 / 5767, 0.5, 0.5, 0.5, 5767, 3844, ppy)
check(math.abs(ex - 10 * ppy) < 1e-6 and math.abs(ey) < 1e-9, "10 yd east")
local nx, ny = ns.MapMini.Offset(0.5, 0.5 - 20 / 3844, 0.5, 0.5, 5767, 3844, ppy)
check(math.abs(ny - 20 * ppy) < 1e-6 and math.abs(nx) < 1e-9, "20 yd north is up")
local rx, ry = ns.MapMini.Offset(0.5 + 10 / 5767, 0.5, 0.5, 0.5, 5767, 3844, ppy, math.pi / 2)
check(math.abs(rx) < 1e-6 and math.abs(ry - 10 * ppy) < 1e-6, "rotation by facing")
recv("P|1|1440|" .. ("%.4f"):format(0.5 + 30 / 5767) .. "|0.5000|7|0|60", "Thalanor-Oakheart")
recv("P|1|1440|0.9000|0.5000|3|0|33", "Caelith-Shade")   -- far away
W.advance(0.2)
local md, mused = ns.MapMini.Debug()
check(mused == 1 and md[1].g.key == "thalanor oakheart" and math.abs(md[1]._point[4] - 30 * ppy) < 0.3, "minimap: near dot placed, far one hidden")
-- Minimap hover (polling, 0.5.5): nothing of the game's under the cursor,
-- so we show GameTooltip ourselves with the guildie under it
GameTooltip:Hide(); GameTooltip.lines = {}
W.cursor = { md[1]._cx + 2, md[1]._cy }
W.advance(0.1)
local mtip = table.concat(GameTooltip.lines, "\n")
check(GameTooltip:IsShown() and GameTooltip:GetOwner() ~= UIParent and mtip:find("Thalanor Oakheart", 1, true), "minimap hover: name in our tooltip: " .. mtip)
W.cursor = { 0, 0 }
W.advance(0.1)
check(not GameTooltip:IsShown(), "minimap hover: nothing under the cursor, tooltip gone")
ns.db.minimapDots = false
W.advance(0.2)
check(select(2, ns.MapMini.Debug()) == 0, "minimap dots setting")
ns.db.minimapDots = true
ns.Layer = realLayer
-- Guildies in my group: the game draws them, so our dots hide (guildie fix, 11-10)
W.group = { "Thalanor Oakheart" }
W.fire("GROUP_ROSTER_UPDATE")
W.advance(0.3)
check(select(2, ns.MapMini.Debug()) == 0, "minimap: grouped guildie not drawn twice")
WorldMapFrame:Show(); W.advance(0.3)
local gd, gused = ns.MapWorld.Debug()
local hasT = false
for i = 1, gused do if gd[i].g.key == "thalanor oakheart" then hasT = true end end
check(not hasT, "world map: grouped guildie not drawn twice")
-- ...and a gold ring goes around the game's own dot for them, on both maps
W.unitPos = { party1 = { 0.5 + 30 / 5767, 0.5 } }
W.advance(0.3)
local _, _, _, mh = ns.MapMini.Debug()
check(not (mh[1] and mh[1]:IsShown()), "minimap: no ring on the party member (off since 0.5.4)")
local wh = ns.MapWorld.Halos()
check(not (wh[1] and wh[1]:IsShown()), "world map: no ring on the party member (off since 0.5.4)")
check(gd[1] and gd[1].fill:GetTexture():find("diamond", 1, true), "guildie dots are diamonds")
W.group = {}
W.fire("GROUP_ROSTER_UPDATE")
W.advance(0.3)
gd, gused = ns.MapWorld.Debug()
hasT = false
for i = 1, gused do if gd[i].g.key == "thalanor oakheart" then hasT = true end end
check(hasT and select(2, ns.MapMini.Debug()) == 1, "dots come back after leaving the group")
W.unitPos = nil
WorldMapFrame:Hide(); W.advance(0.1)
SlashCmdList.MOONWARDENS("test mapdots on")
check(W.prints[#W.prints]:find("2 guildies placed", 1, true) and P.CountInMyZone() == 2, "/mw test mapdots on")
W.advance(70)
check(P.CountInMyZone() == 2, "test dots stay until turned off")
SlashCmdList.MOONWARDENS("test mapdots off")
check(P.CountInMyZone() == 0 and W.prints[#W.prints]:find("test dots off", 1, true), "/mw test mapdots off")

---------------------------------------------------------------------------
-- Phase 3: layer detector
---------------------------------------------------------------------------
local Lr = ns.Layer
local function npc(server, spawn) return ("Creature-0-%d-1-2-3346-%s"):format(server, spawn) end
local layerEvents = {}
ns.listen("LAYER", function(map, from, to) layerEvents[#layerEvents + 1] = { map, from, to } end)
W.fire("PLAYER_ENTERING_WORLD")
W.advance(4)   -- (past the first 3 s after a loading screen)
check(Lr.Mine(1440) == 0, "unknown at start")
W.units.mouseover = { guid = "Pet-0-7052-1-2-1234-B1", pc = true }
W.fire("UPDATE_MOUSEOVER_UNIT")
W.units.mouseover = { guid = npc(7052, "B2"), pc = true }    -- a player's guardian
W.fire("UPDATE_MOUSEOVER_UNIT")
W.units.mouseover = { guid = "Player-0-7052-0001" }
W.fire("UPDATE_MOUSEOVER_UNIT")
check(Lr.Mine(1440) == 0, "pets, guardians and players ignored")
W.units.mouseover = nil
-- One creature: a provisional layer; a second agreeing one confirms it.
W.units.target = { guid = npc(7075, "A1") }
W.fire("PLAYER_TARGET_CHANGED")
check(Lr.Mine(1440) == 7075 and Lr.State().single and layerEvents[#layerEvents][3] == 7075, "one creature gives a provisional layer")
W.fire("PLAYER_TARGET_CHANGED")
check(Lr.State().single, "the same creature twice doesn't confirm it")
W.units.mouseover = { guid = npc(7075, "A2") }
W.fire("UPDATE_MOUSEOVER_UNIT")
check(Lr.Mine(1440) == 7075 and not Lr.State().single, "a second creature confirms it")
check(Lr.Mine(1439) == 0, "layer is per zone")
W.advance(1.5)
check(lastSent("P").m:match("^P|1|1440|[%d.]+|[%d.]+|7075|"), "P carries the layer: " .. lastSent("P").m)
-- A confirmed layer: another number needs 3 of the last 5 creatures.
W.units.n1 = { guid = npc(7062, "C1") }
W.plates = { "n1" }
W.advance(2.1)
check(Lr.Mine(1440) == 7075, "one creature with a new number doesn't switch")
W.fire("NAME_PLATE_UNIT_ADDED", "n1")
check(Lr.Mine(1440) == 7075, "the same creature again doesn't count twice")
W.units.target = { guid = npc(7062, "C2") }
W.fire("PLAYER_TARGET_CHANGED")
check(Lr.Mine(1440) == 7075, "two don't switch a confirmed layer")
W.units.mouseover = { guid = npc(7062, "C3") }
W.fire("UPDATE_MOUSEOVER_UNIT")
check(Lr.Mine(1440) == 7062, "three of the last five switch it")
W.plates = {}
-- Tooltip: a guildie here on my layer
recv("P|1|1440|0.4000|0.6000|7062|0|60", "Thalanor-Oakheart")
MoonwardensMinimapButton._scripts.OnEnter(MoonwardensMinimapButton)
check(table.concat(GameTooltip.lines, "\n"):find("On your layer here: 1 guildie", 1, true), "minimap tooltip layer line: " .. table.concat(GameTooltip.lines, " / "))
-- A zone border forgets it; one creature isn't believed just after one.
-- (Not in the first 10 s after a login: that's the login's own zone.)
W.advance(10)
W.fire("ZONE_CHANGED_NEW_AREA")
check(Lr.Mine(1440) == 0, "forgotten at a zone border")
W.units.target = { guid = npc(7075, "A4") }; W.fire("PLAYER_TARGET_CHANGED")
check(Lr.Mine(1440) == 0, "one creature isn't believed just after a border")
W.units.mouseover = { guid = npc(7075, "A5") }; W.fire("UPDATE_MOUSEOVER_UNIT")
check(Lr.Mine(1440) == 7075, "two agreeing creatures are")
W.advance(16)
-- A layer move: kept, and rechecked: a creature right after it doesn't
-- decide; once the move has settled (3 s), one new creature does.
W.fire("SHARD_TRANSFER")
check(Lr.Mine(1440) == 7075, "kept through a layer move (rechecking)")
W.advance(1)
W.units.target = { guid = npc(7062, "B1") }; W.fire("PLAYER_TARGET_CHANGED")
check(Lr.Mine(1440) == 7075, "a creature just after a move doesn't decide yet")
W.advance(3)
W.fire("PLAYER_TARGET_CHANGED")
check(Lr.Mine(1440) == 7062, "once the move has settled, it decides")
W.fire("SHARD_TRANSFER")
W.advance(4)
W.units.target = { guid = npc(7075, "A6") }; W.fire("PLAYER_TARGET_CHANGED")
check(Lr.Mine(1440) == 7075, "and back again")
-- (provisional now, on one creature: it takes two of another number to correct)
W.units.target = { guid = npc(7062, "B3") }; W.fire("PLAYER_TARGET_CHANGED")
check(Lr.Mine(1440) == 7075, "outside a recheck one creature doesn't switch")
W.units.mouseover = { guid = npc(7062, "B4") }; W.fire("UPDATE_MOUSEOVER_UNIT")
check(Lr.Mine(1440) == 7062, "two of another number correct a provisional layer")
W.advance(601)
check(Lr.Mine(1440) == 0, "forgotten after 10 min")
W.units = {}
local printed = #W.prints
SlashCmdList.MOONWARDENS("layer")
check(table.concat(W.prints, "\n", printed + 1):find("isn't known yet", 1, true), "/mw layer")
-- Seeing a guildie: they're on my layer (seeing them proves it).
recv("P|1|1440|0.5010|0.5000|0|0|60", "Thalanor-Oakheart")
W.units.target = { guid = "Player-0-7062-0002", name = "Thalanor Oakheart" }
W.fire("PLAYER_TARGET_CHANGED")
local tg = ns.Position.All()["thalanor oakheart"]
check(ns.Position.Relation(tg) == "same", "unknown guildie I can see is on my layer")
local ll, lunk = ns.Position.LayersIn(1440)
local onMine = false
for _, e in ipairs(ll) do if e.mine then for _, k in ipairs(e.keys) do if k == "thalanor oakheart" then onMine = true end end end end
check(onMine and lunk == 0, "layer list puts them on my layer, not 'not known'")
W.advance(40)   -- still targeted: the held target keeps counting
check(ns.Position.Relation(tg) == "same", "held target still counts as seen")
W.units = {}
W.advance(40)
check(ns.Position.Relation(tg) == "unknown", "out of sight for 30 s: unknown again")

---------------------------------------------------------------------------
-- Phase 4: alerts (guild-wide calls; levels 1-3, the record)
---------------------------------------------------------------------------
local A, AUI = ns.Alert, ns.AlertUI
W.pos = { 0.5, 0.5 }
W.advance(1)
local function lastAE(kind)
    for i = #W.sent, 1, -1 do
        local m = W.sent[i].m
        if m:match("^AE|1|[^|]*|" .. kind .. "|") then return W.sent[i], { strsplit("|", m) } end
    end
end
local function ae(sender, id, kind, who, ref, level, need, note, channel)
    local m = table.concat({ "AE", 1, id, kind, GetServerTime(), who, ref or "", level or "", need or "", 1440, "0.5000", "0.5600", "Astranaar", note or "" }, "|")
    W.fire("CHAT_MSG_ADDON", "MWG1", m, channel or "GUILD", sender)
end
local function setRank(i, rank) W.roster[i][2] = rank; ns.Roster.Build() end
local function lastPrint() return W.prints[#W.prints] or "" end
local function F() return AUI.Frames() end
check(A.IsOfficer(ns.meKey), "alerts: I'm an officer (Warden-General)")

-- The raise box
AUI.OpenRaise()
check(MoonwardensAlertRaise and MoonwardensAlertRaise:IsShown(), "raise box opens")
AUI.Pick(2)
check(F().raise.hint:GetText():find("You're an officer", 1, true), "raise box: an officer's level 2 goes at once")
AUI.Pick(1, 50)
check(F().raise.needs[2].sel:IsShown() and not F().raise.needs[1].sel:IsShown(), "who's needed: 50+ picked")
MoonwardensAlertNote:SetText("Horde rogue at|the flight path")
AUI.SendRaise()
W.advance(0.5)
local am, af = lastAE("raise")
check(am and am.ch == "GUILD" and af[6] == "sanalune silverwind" and af[8] == "1" and af[9] == "50"
    and af[14] == "Horde rogue at the flight path", "raise sent (a | in the note made safe): " .. tostring(am and am.m))
check(not MoonwardensAlertRaise:IsShown(), "box closes on send")
local my = A.Mine()
check(my and my.status == "live" and my.level == 1 and my.need == 50, "level 1 is live at once")
check(F().mine and F().mine:IsShown() and F().mine.title:GetText():find('Your "Need a hand"', 1, true), "my call's panel")
check(MoonwardensAlertButton.border:IsShown(), "alert button glows while my call is open")
check(F().mine._point and F().mine._point[2] == MoonwardensAlertAnchor, "my call's panel: placed (12-26: never placed while no officer card existed)")
do   -- the column: under the minimap in UIParent's terms; top-right when the minimap is hidden (Ellesmere); dragged and kept
    local hp = MoonwardensAlertAnchor._point
    check(hp and hp[2] == UIParent and hp[3] == "BOTTOMLEFT", "alert column: under the minimap, on UIParent")
    Minimap:Hide(); AUI.Update()
    hp = MoonwardensAlertAnchor._point
    check(hp[2] == UIParent and hp[3] == "TOPRIGHT", "alert column: minimap hidden (a UI suite): top-right of the screen")
    Minimap:Show()
    local keep = MoonwardensAlertAnchor.GetPoint
    MoonwardensAlertAnchor.GetPoint = function() return "TOPLEFT", UIParent, "TOPLEFT", 300, -200 end
    F().mine._scripts.OnDragStart(F().mine); F().mine._scripts.OnDragStop(F().mine)
    MoonwardensAlertAnchor.GetPoint = keep
    AUI.Update()
    hp = MoonwardensAlertAnchor._point
    check(ns.db.alertBoxPos and ns.db.alertBoxPos[3] == 300 and hp[1] == "TOPLEFT" and hp[4] == 300, "alert column: dragging a box moves it, and it's kept")
    SlashCmdList.MOONWARDENS("alert reset")
    check(ns.db.alertBoxPos == nil and MoonwardensAlertAnchor._point[3] == "BOTTOMLEFT", "/mw alert reset: back under the minimap")
end
check(not (F().card and F().card:IsShown()), "no card for my own call")
local r0, e0 = A.Raise(1)
check(not r0 and e0:find("already have a call", 1, true), "one open call at a time")
-- Answers: invited (the raiser leads)
ae("Thalanor-Oakheart", "r1", "respond", "thalanor oakheart", my.id)
check(W.invites[#W.invites] == "Thalanor-Oakheart", "an answer is invited")
check(F().mine.sub:GetText():find("1 coming", 1, true), "panel: 1 coming")
local nInv = #W.invites
ae("Caelith-Shade", "r2", "respond", "thalanor oakheart", my.id)
check(#W.invites == nInv and not A.Find("r2"), "an answer in someone else's name is dropped")
W.group = { "Thalanor Oakheart", "A B", "C D", "E F" }
ae("Caelith-Shade", "r3", "respond", "caelith shade", my.id)
check(W.converted >= 1 and W.invites[#W.invites] == "Caelith-Shade", "converted to raid at 5, then invited")
W.group, W.raid = {}, false
-- Ending
check(A.End(), "end my call")
W.advance(0.5)
check(lastAE("end") and A.Mine() == nil and not F().mine:IsShown(), "end sent; panel gone")
-- An officer's own level 2: raise and approve together
local s2 = A.Raise(2, 0, "Astranaar raid")
W.advance(1)
check(s2 and s2.status == "live" and s2.approver == ns.meKey and lastAE("approve"), "officer's level 2: approved by me, live at once")
A.End()
W.advance(1)

-- Receiving a level 1
W.sounds, W.flashes = {}, 0
ae("Thalanor-Oakheart", "c1", "raise", "thalanor oakheart", nil, 1, 60, "Horde 60 rogue at the flight path")
W.advance(0.6)
check(lastPrint():find("Thalanor Oakheart: Horde 60 rogue", 1, true) and lastPrint():find("needs a 60", 1, true)
    and lastPrint():find("|Haddon:Moonwardens:respond:c1|h[Respond]|h", 1, true), "level 1 chat line with a Respond link: " .. lastPrint())
check(#W.sounds == 0, "level 1: no sound")
check(F().card and F().card:IsShown() and F().card.note:GetText() == "Horde 60 rogue at the flight path", "level 1 card")
check(F().card.where:GetText():find("Astranaar, Ashenvale - needs a 60", 1, true), "card: where and who's needed: " .. tostring(F().card.where:GetText()))
local _, _, pip = ns.MapMini.Debug()
W.advance(0.2)
check(pip:IsShown(), "minimap pip toward the call")
W.advance(20)
check(not F().card:IsShown(), "card fades after 20 s")
check(A.ToAnswer() and A.ToAnswer().id == "c1", "still answerable after the card")
EventRegistry:TriggerEvent("SetItemRef", "addon:Moonwardens:respond:c1", "[Respond]", "LeftButton")
W.advance(0.5)
local rm, rf = lastAE("respond")
check(rm and rf[7] == "c1" and rf[6] == "sanalune silverwind", "the chat link answers")
local acc = W.accepted
W.fire("PARTY_INVITE_REQUEST", "Caelith-Shade")
check(W.accepted == acc, "no auto-accept from someone else")
W.fire("PARTY_INVITE_REQUEST", "Thalanor-Oakheart")
check(W.accepted == acc + 1 and #W.popupsHidden == 0, "the raiser's invite accepted (the game's box left to the game)")
ae("Thalanor-Oakheart", "c1e", "end", "thalanor oakheart", "c1")
W.advance(0.6)
check(A.State("c1").status == "ended" and not pip:IsShown(), "ended by the raiser; pip gone")
-- Who's needed: too low, nothing
W.players.player = { level = 40 }
local np = #W.prints
ae("Thalanor-Oakheart", "c2", "raise", "thalanor oakheart", nil, 1, 50, "need 50s")
W.advance(0.6)
check(#W.prints == np and not F().card:IsShown(), "level 1 for 50+: nothing for a level 40")
ae("Thalanor-Oakheart", "c2e", "end", "thalanor oakheart", "c2")
W.players.player = nil
-- In an instance: the chat line, no card
W.instance = true
ae("Thalanor-Oakheart", "c3", "raise", "thalanor oakheart", nil, 1, 0, "in a dungeon?")
W.advance(0.6)
check(lastPrint():find("in a dungeon?", 1, true) and not F().card:IsShown(), "instance: level 1 chat line only")
ae("Thalanor-Oakheart", "c3e", "end", "thalanor oakheart", "c3")
W.instance = false
W.advance(0.6)

-- An officer's view: a request, approved as level 3
W.sounds = {}
ae("Caelith-Shade", "c4", "raise", "caelith shade", nil, 2, 0, "Horde raid group hitting Astranaar")
W.advance(0.6)
check(A.State("c4").status == "waiting", "level 2 waits")
check(F().officer and F().officer:IsShown() and F().officer.who:GetText():find("asks for a", 1, true), "officer's request card")
check(#W.sounds == 1 and lastPrint():find("asks for a call to arms", 1, true), "officer: a chime and a chat line")
ae("Thalanor-Oakheart", "c4x", "approve", "thalanor oakheart", "c4", 2)
check(not A.Find("c4x") and A.State("c4").status == "waiting", "approve from a non-officer dropped")
F().officer.lv[3]:GetScript("OnClick")(F().officer.lv[3])
F().officer.approve:GetScript("OnClick")(F().officer.approve)
W.advance(0.6)
local apm, apf = lastAE("approve")
check(apf and apf[7] == "c4" and apf[8] == "3", "approved, as level 3")
local s4 = A.State("c4")
check(s4.status == "live" and s4.level == 3 and s4.approver == ns.meKey and s4.asked == 2, "live at level 3")
check(not F().officer:IsShown(), "request card gone once settled")
check(F().banner and F().banner:IsShown() and F().banner.kind:GetText() == "EMERGENCY", "level 3 banner")
check(F().banner.sub:GetText():find("approved by", 1, true) and F().banner.other:GetText() == "Can't come", "banner: approved by, Can't come")
check(F().glow and F().glow:IsShown(), "red edge glow")
check(W.sounds[#W.sounds] == 8959 and W.flashes == 1, "raid-warning sound and taskbar flash")
W.advance(11)
check(not F().glow:IsShown(), "glow gone after 10 s")
W.advance(30)
check(F().banner:IsShown(), "level 3 doesn't shrink on its own")
F().banner.other:GetScript("OnClick")(F().banner.other)
W.advance(0.6)
check(lastAE("cant") and A.State("c4").cant[ns.meKey], "Can't come recorded")
check(not F().banner:IsShown() and F().bar:IsShown() and F().bar.text:GetText():find("you can't come", 1, true), "answered: down to the bar")
W.instance = true
W.advance(0.6)
check(F().bar:IsShown(), "level 3 still shows in an instance")
W.instance = false
A.End("c4")    -- an officer may end anyone's call
W.advance(0.6)
check(A.State("c4").status == "ended" and not F().bar:IsShown(), "an officer ends it; bar gone")
check(lastPrint():find("is over", 1, true), "chat: the call is over")

-- Level 2 received (approved by an officer elsewhere)
setRank(2, "High Council")
W.sounds = {}
ae("Thalanor-Oakheart", "c5", "raise", "thalanor oakheart", nil, 2, 0, "")
ae("Thalanor-Oakheart", "c5a", "approve", "thalanor oakheart", "c5", 2)
W.advance(0.6)
check(A.State("c5").status == "live" and F().banner:IsShown() and F().banner.kind:GetText() == "CALL TO ARMS", "level 2 banner")
check(F().banner.title:GetText():find("all welcome", 1, true) and W.sounds[1] == 3081, "no note: where + all welcome; soft chime")
W.advance(31)
check(not F().banner:IsShown() and F().bar:IsShown(), "level 2 shrinks to the bar after 30 s")
F().bar:GetScript("OnClick")(F().bar)
check(F().banner:IsShown(), "clicking the bar opens it again")
F().banner.other:GetScript("OnClick")(F().banner.other)
check(not F().banner:IsShown() and F().bar:IsShown(), "Not now: down to the bar")
F().bar:GetScript("OnClick")(F().bar)
check(F().banner:IsShown(), "the bar opens it again after Not now")
F().banner.respond:GetScript("OnClick")(F().banner.respond)
W.advance(0.6)
check(A.State("c5").responders[ns.meKey] and F().bar:IsShown() and F().bar.text:GetText():find("you're going", 1, true), "Respond: the bar says I'm going")
F().bar:GetScript("OnClick")(F().bar)
check(F().banner:IsShown() and F().banner.respond:GetText() == "Responded", "the bar opens it even once I've answered")
F().banner.other:GetScript("OnClick")(F().banner.other)
check(not F().banner:IsShown() and F().bar:IsShown(), "and Not now shrinks it again")
F().bar:ClearAllPoints(); F().bar:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 50, -60)
F().bar:GetScript("OnDragStart")(F().bar); F().bar:GetScript("OnDragStop")(F().bar)
check(ns.db.alertBarPos and ns.db.alertBarPos[3] == 50 and not ns.db.alertBannerPos, "dragging the bar keeps its place, not the banner's")
ns.AlertUI.ResetPosition()
check(not ns.db.alertBarPos and select(1, F().bar:GetPoint()) == "TOP", "/mw alert reset puts the bar back")
ae("Thalanor-Oakheart", "c5e", "end", "thalanor oakheart", "c5")
W.instance = true
ae("Thalanor-Oakheart", "c6", "raise", "thalanor oakheart", nil, 2, 0, "x")
ae("Thalanor-Oakheart", "c6a", "approve", "thalanor oakheart", "c6", 2)
W.advance(0.6)
check(not F().banner:IsShown() and not F().bar:IsShown() and lastPrint():find("Call to arms", 1, true) == nil and lastPrint():find("[2]", 1, true), "instance: level 2 chat line only")
ae("Thalanor-Oakheart", "c6e", "end", "thalanor oakheart", "c6")
W.instance = false
W.advance(0.6)

-- As a member: my level 2 waits for an officer
setRank(1, "Initiate")
check(not A.IsOfficer(ns.meKey), "now I'm not an officer")
local nApp = select(2, lastAE("approve"))[3]
local w = A.Raise(2, 0, "need help at Raynewood")
W.advance(0.6)
check(w.status == "waiting" and select(2, lastAE("approve"))[3] == nApp, "member's level 2: raised, not approved")
check(F().mine.title:GetText():find("waiting for an officer", 1, true) and F().mine.sub:GetText():find("1 officer online", 1, true), "waiting panel: officers online, expiry")
ae("Thalanor-Oakheart", "w1a", "approve", "thalanor oakheart", w.id, 2)
W.advance(0.6)
check(A.State(w.id).status == "live" and A.State(w.id).approver == "thalanor oakheart", "an officer approves it")
check(F().mine.sub:GetText():find("approved by Thalanor", 1, true), "panel: approved by")
A.End()
W.advance(0.6)
-- Unanswered: send it as level 1
local w2 = A.Raise(3, 0, "help")
W.advance(301)
check(A.State(w2.id).status == "unanswered", "unanswered after 5 min")
check(lastPrint():find("no officer answered", 1, true) and lastPrint():find("addon:Moonwardens:now1:" .. w2.id, 1, true), "chat: send it now as level 1 (a link)")
check(F().mine:IsShown() and F().mine.b1:GetText() == "Send as level 1", "panel offers level 1")
ae("Thalanor-Oakheart", "w2a", "approve", "thalanor oakheart", w2.id, 3)
check(A.State(w2.id).status == "unanswered", "an approval after it expired doesn't count")
EventRegistry:TriggerEvent("SetItemRef", "addon:Moonwardens:now1:" .. w2.id)
W.advance(0.6)
local s6 = A.State(w2.id)
check(s6.status == "live" and s6.level == 1 and s6.asked == 3, "sent as level 1")
A.End()
W.advance(0.6)
-- Denied
local w3 = A.Raise(2, 0, "")
ae("Thalanor-Oakheart", "w3d", "deny", "thalanor oakheart", w3.id)
W.advance(0.6)
check(A.State(w3.id).status == "denied" and lastPrint():find("Thalanor Oakheart turned down your call to arms", 1, true), "denied, and told")
F().mine.b2:GetScript("OnClick")(F().mine.b2)
check(not F().mine:IsShown(), "dismissed")
-- now1 only from the raiser; end only from the raiser or an officer
ae("Caelith-Shade", "c7", "raise", "caelith shade", nil, 2, 0, "")
setRank(2, "Sentinel")
ae("Thalanor-Oakheart", "c7n", "now1", "thalanor oakheart", "c7", 1)
ae("Thalanor-Oakheart", "c7e", "end", "thalanor oakheart", "c7")
check(not A.Find("c7n") and not A.Find("c7e"), "now1/end from someone else dropped")
ae("Caelith-Shade", "c7c", "end", "caelith shade", "c7")
check(A.State("c7").status == "cancelled", "raiser cancels while waiting")
setRank(1, "Warden-General")
-- The record: kept, and caught up
local before = A.Stats()
check(before >= 30, "everything is in the record: " .. before)
W.fire("CHAT_MSG_ADDON", "MWG1", "AE|1|old1|raise|1600000000|velanya dawnleaf||1|0|1440|0.5|0.5|x|old", "WHISPER", "Thalanor-Oakheart")
check(A.Find("old1") and A.State("old1").status == "expired", "a catch-up's old call is kept, not shown")
-- Previews: on this client only
local nSent = #W.sent
local stBefore = A.Stats()
SlashCmdList.MOONWARDENS("test alert 1")
W.advance(0.6)
check(F().card:IsShown() and F().card.tag:GetText():find("Saelira Moonwhisper", 1, true), "preview: a level 1 card")
F().card.respond:GetScript("OnClick")(F().card.respond)
SlashCmdList.MOONWARDENS("alert end")
W.advance(0.6)
SlashCmdList.MOONWARDENS("test alert 3")
W.advance(0.6)
check(F().banner:IsShown() and F().banner.sub:GetText():find("Ilyanthe Dawnstar", 1, true) and F().glow:IsShown(), "preview: level 3 banner, glow")
SlashCmdList.MOONWARDENS("alert end")
W.advance(0.6)
check(not F().banner:IsShown() and not F().glow:IsShown(), "an emergency ended inside its 10 s takes the glow with it")
SlashCmdList.MOONWARDENS("test alert request")
W.advance(0.6)
check(F().officer:IsShown(), "preview: the request card")
F().officer.approve:GetScript("OnClick")(F().officer.approve)
W.advance(121)
check(not F().banner:IsShown() and not F().bar:IsShown() and not F().officer:IsShown(), "previews end by themselves")
local leaked = false
for i = nSent + 1, #W.sent do if W.sent[i].m:match("^AE|") then leaked = true end end
check(not leaked and A.Stats() == stBefore, "previews never sent, not counted in the record")
check(io.open("Moonwardens/Bindings.xml"):read("*a"):find("Moonwardens.Alert.Respond()", 1, true), "keybinds file")
check(A.Direction(1, 0) == "east" and A.Direction(0, -1) == "north" and A.Direction(-1, 1) == "southwest", "compass")

---------------------------------------------------------------------------
-- Phase 5: leaderboard
---------------------------------------------------------------------------
local LB = ns.Leaderboard
local WEEK = 604800
-- Week id: fallback (Tuesday 15:00 UTC), and the client API agreeing with it
local nr = LB.NextReset()
local left = nr - GetServerTime()
check(left > 0 and left <= WEEK and (nr - 1704207600) % WEEK == 0, "fallback reset on the Tuesday grid")
check(os.date("!%A %H:%M", nr) == "Tuesday 15:00", "reset is Tuesday 15:00 UTC: " .. os.date("!%A %H:%M", nr))
local wk = LB.Week()
W.untilReset = left + 3 * 3600   -- a region resetting 3 h later
check(LB.Week() == wk and LB.NextReset() == nr + 3 * 3600, "client reset API used, same week id")
W.untilReset = nil
-- Login HQ went out, and the retry (nobody answered)
local hq1, hq2 = false, false
for _, m in ipairs(W.sent) do
    if m.m == "HQ|1|" .. wk .. "|1" then hq1 = m.ch == "GUILD" end
    if m.m == "HQ|1|" .. wk .. "|2" then hq2 = true end
end
check(hq1 and hq2, "HQ on login, retry when no HS")
-- Counting
W.map, W.instance = 1440, false
W.hk = 30
W.advance(6)
check(LB.Mine() == 0, "kills from before login not counted")
W.hk = 31
W.fire("PLAYER_PVP_KILLS_CHANGED"); W.fire("PLAYER_PVP_KILLS_CHANGED")
check(LB.Mine() == 1, "one kill, event fired twice: counted once")
W.map = 1413; W.hk = 32; W.advance(6)
check(LB.Mine() == 1, "kill in the Barrens not counted")
W.map, W.subzone = 1442, "Sun Rock Retreat"; W.hk = 33; W.advance(6)
check(LB.Mine() == 1, "kill elsewhere in Stonetalon not counted")
W.subzone = "Stonetalon Peak"; W.hk = 34; W.advance(6)
check(LB.Mine() == 2, "kill at Stonetalon Peak counted")
W.subzone = ""; W.map = 1440; W.hk = 35; W.advance(6)
check(LB.Mine() == 3, "back in Ashenvale")
-- A loading screen: the counter reads 0 for a while (several reads), then
-- the day's kills again. Nothing new; a kill after it still counts.
W.map = 1440; W.hk = 0; W.advance(16); W.hk = 35; W.advance(6)
check(LB.Mine() == 3, "loading-screen dip to 0 doesn't count the day's kills again")
W.hk = 36; W.advance(6)
check(LB.Mine() == 4, "after a dip, the next kill counts")
-- The daily reset: the counter stays low; after a minute that's the new baseline.
W.hk = 0; W.advance(66)
local nH = countSent("H")   -- (the debounce check below counts from here)
W.hk = 1; W.fire("PLAYER_PVP_KILLS_CHANGED")
check(LB.Mine() == 5, "counter reset (new day) handled")
W.instance = true; W.hk = 3; W.advance(6); W.instance = false
check(LB.Mine() == 5, "kill in an instance (Warsong) not counted")
W.map = 2482
check(LB.Counts(), "Mount Hyjal counts (map 2482)")
W.map = 1438
check(LB.Counts(), "Teldrassil counts (map 1438)")
W.subzone = "Rut'theran Village"
check(LB.Counts(), "Rut'theran Village counts (in Teldrassil)")
W.subzone = ""; W.map = 1457
check(LB.Counts(), "Darnassus counts (map 1457)")
for _, m in ipairs({ 1439, 1448, 1452, 1447 }) do
    W.map = m
    check(LB.Counts(), ("%s counts (map %d)"):format(W.maps[m].name, m))
end
W.map = 1413
check(not LB.Counts(), "the Barrens doesn't count")
W.map = 1440
W.advance(1)
local function hIs(m, n) return m and m:sub(1, #("H|1|" .. wk .. "|" .. n .. "|")) == "H|1|" .. wk .. "|" .. n .. "|" end
check(countSent("H") == nH + 1 and hIs(lastSent("H").m, 5), "one debounced H (the week's count, then the month's): " .. tostring(lastSent("H") and lastSent("H").m))
W.hk = 4; W.fire("PLAYER_PVP_KILLS_CHANGED"); W.advance(5)
W.hk = 5; W.fire("PLAYER_PVP_KILLS_CHANGED"); W.advance(5)
check(countSent("H") == nH + 1, "no second H within 30 s")
W.advance(25)
check(countSent("H") == nH + 2 and hIs(lastSent("H").m, 7), "then one H with the latest count")
-- Receiving H
recv("H|1|" .. wk .. "|50", "Thalanor-Oakheart")
recv("H|1|" .. wk .. "|40", "Thalanor-Oakheart")
recv("H|1|" .. wk .. "|99", "Random-Stranger")
recv("H|1|" .. (wk + 5) .. "|77", "Caelith-Shade")
local rows = LB.Rows(wk)
check(#rows == 2 and rows[1].name == "Thalanor Oakheart" and rows[1].c == 50 and rows[1].level == 60
    and rows[2].key == "sanalune silverwind", "H stored as max, stranger and far week ignored")
-- Sync: Caelith (online, just heard) is lowest, so she answers attempt 1; I answer attempt 2
recv("H|1|" .. wk .. "|5", "Caelith-Shade")
check(LB.Repliers("thalanor oakheart")[1] == "caelith shade", "elected replier: lowest recent name")
local nHS = countSent("HS")
recv("HQ|1|" .. wk .. "|1", "Thalanor-Oakheart")
W.advance(1)
check(countSent("HS") == nHS, "not elected: no reply")
recv("HQ|1|" .. wk .. "|2", "Thalanor-Oakheart")
W.advance(1)
local hs = lastSent("HS")
check(hs and hs.ch == "WHISPER" and hs.to == "Thalanor-Oakheart" and hs.m:find("Thalanor-Oakheart:50", 1, true)
    and hs.m:find("Sanalune-Silverwind:7", 1, true) and hs.m:find("Caelith-Shade:5", 1, true), "HS reply: " .. tostring(hs and hs.m))
W.fire("CHAT_MSG_ADDON", "MWG1", "HS|1|" .. wk .. "|Velanya-Dawnleaf:12,Sanalune-Silverwind:999,Random-Stranger:7,bad", "WHISPER", "Caelith-Shade")
rows = LB.Rows(wk)
check(#rows == 4 and LB.Mine() == 7, "HS merged; my own count not overwritten; stranger not shown")
-- Chunks stay under 255 bytes and carry everyone
local big = {}
for i = 1, 40 do big["member" .. i .. " longsurname"] = { n = ("Member%d Longsurname"):format(i), c = i } end
ns.db.board[wk - 1] = big
local chunks, total = LB.Chunks(wk - 1), 0
local okLen = true
for _, c in ipairs(chunks) do
    total = total + #c
    if #table.concat({ "HS", 1, wk - 1, table.concat(c, ",") }, "|") > 254 then okLen = false end
end
check(#chunks >= 4 and total == 40 and okLen, "chunks: " .. #chunks .. " messages, " .. total .. " entries")
-- Any kill, not just honorable: PARTY_KILL, matched against the HK counter
local base = LB.Mine()
local function pk(victim) W.fire("PARTY_KILL", "Player-1-0001", victim) end
pk("Player-9-00AA")                     -- a grey-level Horde: no HK
W.advance(11)
check(LB.Mine() == base + 1, "kill with no honour counted")
pk("Player-9-00AB"); W.advance(1); W.hk = W.hk + 1; W.fire("PLAYER_PVP_KILLS_CHANGED")
check(LB.Mine() == base + 2, "honorable kill seen twice (party kill, then HK) counted once")
W.advance(11)
W.hk = W.hk + 1; W.fire("PLAYER_PVP_KILLS_CHANGED"); W.advance(1); pk("Player-9-00AC")
check(LB.Mine() == base + 3, "HK first, then party kill: counted once")
W.advance(11)
pk("Creature-0-7075-1-2-3346-A1")
W.map = 1413; pk("Player-9-00AD"); W.map = 1440
check(LB.Mine() == base + 3, "NPCs and other zones not counted")
W.hk = W.hk + 1; W.fire("PLAYER_PVP_KILLS_CHANGED")
check(LB.Mine() == base + 4, "HK alone still counts (party kill secret or missed)")
W.advance(11)
for k, e in pairs(ns.db.board[wk]) do if k == ns.meKey then e.c = 5 end end   -- back to the numbers below
-- Page
ns.db.board[wk - 1] = { ["thalanor oakheart"] = { n = "Thalanor Oakheart", c = 241 } }
ns.db.board[wk - 6] = { x = { n = "X", c = 1 } }
ns.ToggleWindow(5)
local pg = LB.page
check(MoonwardensFrame.current == 5 and pg and pg:IsShown(), "leaderboard page opens")
check(ns.db.board[wk - 6] == nil, "old weeks pruned")
check(pg.rows[1].name:GetText() == "Thalanor Oakheart" and pg.rows[1].n:GetText() == 50
    and pg.rows[1].class:GetText() == "60 Warrior", "row 1")
local mine
for _, r in ipairs(pg.rows) do if r:IsShown() and r.name:GetText():find("(you)", 1, true) then mine = r end end
check(mine and mine.hl:IsShown(), "my row highlighted")
check(pg.total:GetText() == "Guild Total |cffffd100" .. (50 + 12 + 5 + 5) .. "|r" and pg.sub:GetText():find("^Horde kills in Northern Kalimdor")
    and pg.reset:GetText():find("^Resets Tuesday  %-  .+ left$"), "heading: " .. pg.sub:GetText() .. " / " .. pg.reset:GetText() .. " / " .. pg.total:GetText())
GameTooltip.lines = {}
pg.where:GetScript("OnEnter")(pg.where)
do
    local all = table.concat(GameTooltip.lines, " | ")
    check(all:find("Darkshore", 1, true) and all:find("Azshara", 1, true) and all:find("Stonetalon Peak", 1, true),
        "heading tooltip lists the zones that count")
end
check(pg.foot:GetText():find("Thalanor Oakheart|r (241)", 1, true), "last week's winner in the footer: " .. pg.foot:GetText())
pg.SetView("lastweek")
check(pg.sub:GetText():find("^Horde kills in Northern Kalimdor") and pg.reset:GetText():find("^Last week's final standings, %a+ %d+ %- %a+ %d+$")
    and pg.total:GetText():find("^Guild Total ")
    and pg.rows[1].n:GetText() == 241 and not pg.rows[2]:IsShown(), "last week view")
pg.SetView("week")
SlashCmdList.MOONWARDENS("hk")
check(W.prints[#W.prints - 1]:find("5 Horde kills", 1, true) and W.prints[#W.prints]:find("Counts in Ashenvale", 1, true),
    "/mw hk: my kills, and where they count")
ns.ToggleWindow()

---------------------------------------------------------------------------
-- 0.6.0-test's Sunday weeks carried back into Tuesday weeks; the kill log
---------------------------------------------------------------------------
do
    local LBo = ns.Leaderboard
    local cw = LBo.Week()
    -- The Sunday week that starts 2 days before this Tuesday week
    local sunWeek = math.floor((1704207600 + cw * 604800 - 2 * 86400 - 1704639600) / 604800 + 0.5)
    check(1704639600 + sunWeek * 604800 + 2 * 86400 == 1704207600 + cw * 604800, "Sunday week id found")
    local myBefore = LBo.Mine()
    ns.db.weeks = { [sunWeek] = { ["sanalune silverwind"] = { n = "Sanalune Silverwind", c = myBefore + 90, cls = "DRUID" },
                                  ["velanya dawnleaf"] = { n = "Velanya Dawnleaf", c = 3, cls = "PRIEST" } } }
    LBo.CarryBack()
    check(LBo.Mine() == myBefore + 90 and ns.db.board[cw]["velanya dawnleaf"].c >= 3, "Sunday counts carried back to this Tuesday week")
    check(ns.db.weeks == nil, "carried back once")

    -- Kill log: every kill, wherever it happened, with its time
    local log = LBo.Log()
    local n0 = #log
    W.advance(11)
    W.map, W.subzone = 1413, ""
    W.hk = (W.hk or 0) + 1; W.fire("PLAYER_PVP_KILLS_CHANGED")
    local e = log[#log]
    check(#log == n0 + 1 and e.m == 1413 and e.z == "The Barrens" and e.s == "h" and not e.k and e.t == GetServerTime(),
        "kill in the Barrens logged (not counted), with its time")
    W.map = 1440
    local mineNow = LBo.Mine()
    W.advance(11)
    LBo.PartyKill("Player-1-01", "Player-0-7062-ABCD")
    W.hk = W.hk + 1; W.fire("PLAYER_PVP_KILLS_CHANGED")
    e = log[#log]
    check(#log == n0 + 2 and e.s == "ph" and e.k == 1 and e.g == "Player-0-7062-ABCD" and LBo.Mine() == mineNow + 1,
        "party kill + honour counter: one entry, both sources, counted once")
    W.advance(11)
    W.hk = W.hk + 1; W.fire("PLAYER_PVP_KILLS_CHANGED")
    LBo.PartyKill("Player-1-02", "Player-0-7062-EF01")
    e = log[#log]
    check(#log == n0 + 3 and e.s == "ph" and e.g == "Player-0-7062-EF01", "twin the other way round fills in the victim")
    W.advance(11)
    check(ns.db.kills[ns.meKey] == log, "log saved per character")
    SlashCmdList.MOONWARDENS("kills")
    check(W.prints[#W.prints]:find("Ashenvale", 1, true) and table.concat(W.prints, "\n", #W.prints - 5):find("kills logged", 1, true), "/mw kills: " .. W.prints[#W.prints])
end

---------------------------------------------------------------------------
-- Update reminder (V messages)
---------------------------------------------------------------------------
local Ver = ns.Comm.Version
check(Ver.Newer("0.6.0", "0.6.0-test") and not Ver.Newer("0.6.0-test", "0.6.0"), "a release is newer than its test build")
check(Ver.Newer("0.10.0", "0.9.9") and Ver.Newer("0.6.1-test", "0.6.0") and not Ver.Newer("0.6.0", "0.6.0"), "version order")
check(countSent("V") >= 1 and lastSent("V").m == "V|1|" .. ns.VERSION, "my version said after login")
local before = #W.prints
recv("V|1|0.9.5", "Thalanor-Oakheart")
check(#W.prints == before and Ver.Newest() == nil, "one non-officer saying 0.9.5 is not enough")
recv("V|1|9.9.9-test", "Caelith-Shade"); recv("V|1|9.9.9-test", "Thalanor-Oakheart")
check(Ver.Newest() == nil, "test builds never prompt an update")
recv("V|1|0.9.5", "Caelith-Shade")
check(Ver.Newest() == "0.9.5" and W.prints[#W.prints]:find("0.9.5 is out", 1, true), "two guildies: update reminder")
recv("V|1|0.9.6", "Thalanor-Oakheart"); recv("V|1|0.9.6", "Caelith-Shade")
check(#W.prints == before + 1 and Ver.Newest() == "0.9.6", "said once per session; tooltip follows the newest")
local mt = { lines = {}, AddLine = function(self, l) self.lines[#self.lines + 1] = l end }
ns.UI.MinimapTooltip(mt)
check(table.concat(mt.lines, "\n"):find("Update available: 0.9.6", 1, true), "minimap tooltip shows the update")
-- Someone behind me logs in: I answer once (unless someone else does)
W.advance(301)
local nV = countSent("V")
recv("V|1|0.5.4", "Caelith-Shade")
W.advance(31)
check(countSent("V") == nV + 1, "answered a guildie on an old version")
recv("V|1|0.5.4", "Thalanor-Oakheart"); W.advance(31)
check(countSent("V") == nV + 1, "not again within 5 minutes")
W.advance(301)
recv("V|1|0.5.4", "Caelith-Shade"); W.advance(2)
recv("V|1|" .. ns.VERSION, "Thalanor-Oakheart"); W.advance(31)
check(countSent("V") == nV + 1, "someone else answered first: I stay quiet")

check(not W.events["COMBAT_LOG_EVENT_UNFILTERED"], "combat log never registered (forbidden on 12.x)")

---------------------------------------------------------------------------
-- Badge Management (Officers): a window of its own, not a tab
---------------------------------------------------------------------------
check(not ns.UI.pages[6], "no Officers tab any more")
ns.OfficerUI.Toggle()
check(MoonwardensBadgeManagement and MoonwardensBadgeManagement:IsShown(), "Badge Management opens (I'm an officer)")
ns.OfficerUI.Toggle()
check(not MoonwardensBadgeManagement:IsShown(), "and closes")
ns.OfficerUI.Open("thalanor oakheart")
check(MoonwardensBadgeManagement:IsShown(), "Award Badge Progress opens it too")
-- Its Guildie field is the Badge Inspector's (ns.GuildiePicker): the same
-- name shown, the same suggestions, Enter takes the first of them.
do
    local function drive(p, label)
        p.box:SetText("cae")
        p.box._scripts.OnTextChanged(p.box, true)
        local first = p.picks.rows[1]
        check(p.picks:IsShown() and first:IsShown() and first.key == "caelith shade"
            and tostring(first.text:GetText()):find("Caelith Shade", 1, true), label .. ": suggestions while typing")
        p.box._scripts.OnEnterPressed(p.box)
        W.advance(0.3)
        return p.box:GetText()
    end
    local op = ns.OfficerUI.Picker()
    check(op and op.box:GetText() == "Thalanor Oakheart" and op.arrow, "Badge Management: the guildie opened for, in the field, with the list beside it")
    check(drive(op, "Badge Management") == "Caelith Shade", "Badge Management: Enter picks the first suggestion")
    MoonwardensBadgeManagement:Hide()
    ns.BadgeChest.Open("thalanor oakheart")
    local cp = ns.BadgeChest.Picker()
    check(cp and cp.box:GetText() == "Thalanor Oakheart", "Badge Inspector: the same field")
    check(drive(cp, "Badge Inspector") == "Caelith Shade", "Badge Inspector: Enter picks the first suggestion")
    MoonwardensBadgeChest:Hide()
end

-- The Audit Log and Approvals: hovering an entry shows its badge (the top
-- of every badge tooltip), the line in full, and the date.
do
    local B, L = ns.Badges, ns.Ledger
    local realGST = GetServerTime
    GetServerTime = function() return B.FRESH_START + 300000 + W.clock end
    local e = L.Award("thalanor oakheart", "pt1", 1, "tooltip test")
    ns.OfficerUI.Toggle()
    local pg = ns.OfficerUI.Page()
    for _, nb in ipairs(pg.nav) do if nb.id == "log" then nb._scripts.OnClick(nb) end end
    local row = pg.logRows[1]
    check(row and row.event == e and row._scripts.OnEnter, "Audit Log: the newest entry, hoverable")
    row._scripts.OnEnter(row)
    local tip = table.concat(GameTooltip.lines, "\n")
    check(tip:find(B.Title(B.Get("pt1")), 1, true) and tip:find(row.line:GetText(), 1, true)
        and tip:find(date("%B %d, %Y", e.at), 1, true), "Audit Log tooltip: the badge, the full line, the date:\n" .. tip)
    row._scripts.OnLeave(row)
    ns.OfficerUI.Toggle()
    ns.db.ledger[e.id] = nil
    GetServerTime = realGST
end

-- Badge points: hidden, until an officer shows them (/mw test badgepoints)
check(not ns.BadgesUI.ShowPoints(), "badge points hidden")
SlashCmdList.MOONWARDENS("test badgepoints on")
check(ns.BadgesUI.ShowPoints(), "/mw test badgepoints on (an officer)")
SlashCmdList.MOONWARDENS("test badgepoints off")
check(not ns.BadgesUI.ShowPoints(), "/mw test badgepoints off")

-- A tier track: its best tier earned in the Collection, its lowest not
-- earned in the unacquired list (Wrath of the Kaldorei: lt1..lt4)
do
    local B = ns.Badges
    local fake = { badges = {} }
    for _, b in ipairs(B.LIST) do fake.badges[b.id] = { times = 0, value = 0 } end
    fake.badges.lt1.times, fake.badges.lt2.times = 1, 1
    local show, rest = B.Arrange("someone else", fake, "arranged")
    local inCol = {}
    for i = 1, B.SHOWCASE_N do if show[i] then inCol[show[i].b.id] = true end end
    for _, it in ipairs(rest) do inCol[it.b.id] = true end
    check(inCol.lt2 and not inCol.lt1, "Collection: Wrath's best tier earned (Silver) only")
    local un = {}
    for _, it in ipairs(B.Unearned(fake)) do un[it.b.id] = true end
    check(un.lt3 and not un.lt4 and not un.lt1, "unacquired: Wrath's next tier (Gold) only")
end

-- Outposts and forts: only Kalimdor's count (Captures.REGION)
do
    local C, at = ns.Captures, ns.Badges.FRESH_START + 100
    local keep = ns.db.objectiveCaptures
    ns.db.objectiveCaptures = {
        { series = "outposts", zone = "ashenvale", at = at, week = 1 },     -- Shobek'Aran: counts
        { series = "outposts", zone = "tanaris", at = at, week = 1 },       -- Broken Pillar: counts
        { series = "outposts", zone = "elwynn", at = at, week = 1 },        -- Thunder Falls: doesn't
        { series = "forts", zone = "mulgore", at = at, week = 1 },          -- Prairie Keep: counts
        { series = "forts", zone = "wetlands", at = at, week = 1 },         -- Menethil Keep: doesn't
    }
    local _, o = C.Weeks("outposts")
    local _, f = C.Weeks("forts")
    check(o == 2 and f == 1, "only Kalimdor's outposts and forts count")
    local B = ns.Badges
    check(B.Get("ul1").name == "Elune's Reach" and B.Get("fl1").name == "Ancient of War", "outposts: Elune's Reach; forts: Ancient of War")
    check(B.Needs(B.Get("fl2")) == "Requires the Overlord addon." and B.Needs(B.Get("ul4")) and B.Needs(B.Get("ol1")) and not B.Get("bk1")
        and not B.Needs(B.Get("lt1")) and not B.Needs(B.Get("tv")) and not B.Needs(B.Get("lb1")),
        "the Overlord note on captures, outposts and forts only; Bankai! gone")
    -- Kalimdor Defense: Ashenvale Defense and Overlord, one page
    local kal = {}
    for _, b in ipairs(B.InCategory("kalimdor")) do kal[b.name] = true end
    check(B.IsPage("kalimdor") and not B.IsPage("ashenvale") and not B.IsPage("overlord")
        and kal["Wrath of the Kaldorei"] and kal["Chosen of Elune (Weekly)"] and kal["Elune's Reach"] and kal["Ancient of War"],
        "one Kalimdor Defense page with both pages' badges")
    ns.db.objectiveCaptures = keep
end

-- I'm Doing My Part!: inside Dor'Danil Barrow Den or Raynewood Retreat as
-- Splintertree Post falls for a Total Victory (Overlord's SetVictoryCooldown;
-- a small Overlord, faked). A capture of it lost straight after (no
-- victory): nothing.
do
    local keep = ns.db.objectiveCaptures
    ns.db.objectiveCaptures = {}
    local inZone
    local st = { id = "ash_splintertree", name = "Splintertree Post", status = "held", owner = "Horde" }
    local dd = { id = "ash_dor_danil", name = "Dor'Danil Barrow Den", status = "captured", owner = "Alliance", capturedTime = 1 }
    local O = {
        PlayerFaction = "Alliance", L = {},
        Fronts = { activeFrontId = "ashenvale", ResolveFrontByMapID = function() return {} end,
            GetEnemyCapitalId = function() return "ash_splintertree" end, GetMapID = function() return 1440 end },
        Zones = { GetCurrentPlayerZone = function() return inZone end, SetVictoryCooldown = function() end,
            GetMapAspectRatio = function() return 1 end },
        ZoneDatabase = { st, dd },
    }
    _G.Overlord = O
    W.fire("ADDON_LOADED", "Overlord")
    local function held() local _, n = ns.Captures.Weeks("support"); return n end
    local function fall()
        local t = time()
        st.status, st.owner, st.capturedTime = "captured", "Alliance", t
        return t
    end
    -- 1. Inside Dor'Danil as Splintertree falls, then lost straight after: no victory, nothing.
    inZone = dd
    W.advance(3)                                          -- (inside Dor'Danil; Splintertree seen, not ours)
    fall()
    W.advance(2)
    st.status, st.owner = "held", "Horde"
    W.advance(60)
    local _, caps = ns.Captures.Weeks("captures")
    check(held() == 0 and caps == 0, "I'm Doing My Part!: Splintertree taken and lost, no Total Victory: not counted")
    -- 2. Taken again, me in Dor'Danil, and Overlord calls the Total Victory a minute on: counted.
    W.advance(60)
    local ct = fall()
    W.advance(2)
    inZone = nil
    W.advance(60)
    O.Zones:SetVictoryCooldown("ashenvale", "Alliance", ct)
    W.advance(1)
    local _, vic = ns.Captures.Weeks("victory")
    check(held() == 1 and vic == 0, "I'm Doing My Part!: held Dor'Danil as it fell for a Total Victory (not inside it: no Tor ilisar'thera'nal!)")
    check((ns.db.victoryLog[#ns.db.victoryLog].result or ""):find("I'm Doing My Part!", 1, true), "/mw test victory says the line was held")
    check(ns.Badges.Needs(ns.Badges.Get("dp")) and ns.Badges.Get("dp").cat == "kalimdor", "I'm Doing My Part! on Kalimdor Defense, needs Overlord")
    do
        local B = ns.Badges
        check(B.Get("dp").tier == "copper" and B.Get("dp2").goal == 3 and B.Get("dp3").goal == 6 and B.Get("dp4").goal == 10
            and B.Get("dp").track == B.Get("dp4").track and B.Needs(B.Get("dp4")),
            "I'm Doing My Part!: tiers 1, 3, 6, 10, one track, copper keeps the id dp, all need Overlord")
        local m = B.Mine().badges
        check(m.dp.times == 1 and m.dp2.times == 0 and m.dp2.value == 1, "I'm Doing My Part! once: copper, silver 1/3")
    end
    -- (the same victory recorded again, re-stamped a few seconds on: once)
    for _, d in ipairs({ 0, 3, 5 }) do O.Zones:SetVictoryCooldown("ashenvale", "Alliance", ct + d) end
    W.advance(1)
    check(held() == 1, "the same victory recorded again: counts once")
    -- 3. The next victory, me inside neither approach: nothing.
    W.advance(1900, 1)
    local ct2 = fall()
    W.advance(2)
    O.Zones:SetVictoryCooldown("ashenvale", "Alliance", ct2)
    W.advance(1)
    check(held() == 1, "not inside either approach: doesn't count")
    -- 4. The one after, me in Dor'Danil again: counts again.
    W.advance(1900, 1)
    st.status, st.owner = "held", "Horde"
    inZone = dd
    W.advance(3)
    local ct3 = fall()
    W.advance(2)
    O.Zones:SetVictoryCooldown("ashenvale", "Alliance", ct3)
    W.advance(1)
    check(held() == 2, "the next Total Victory, holding the line again: counts again")
    inZone = nil
    _G.Overlord = nil
    ns.db.objectiveCaptures = keep
end

-- Three Moonwardens inside one capture point, outpost or fort as it's
-- taken: me, Thalanor and Caelith. My client credits me once - their
-- clients re-stamp the capture as their syncs of it arrive, a few seconds
-- apart - so my progress goes up by exactly one; at the tier's goal I
-- claim it once, to the guild. Their claims come in: theirs on their
-- boards (a claim sent twice, or twice over, counted once), mine unchanged.
-- (A small Overlord, faked; me one short of each copper tier beforehand.)
do
    local B, C, LB = ns.Badges, ns.Captures, ns.Leaderboard
    local keepCaps, keepClaimed = ns.db.objectiveCaptures, ns.db.badgeClaimed
    local keepDB = _G.OverlordDB
    local me, tha, cae = ns.meKey, ns.key("Thalanor-Oakheart"), ns.key("Caelith-Shade")
    local function claimsSent(badge)
        local n = 0
        for _, m in ipairs(W.sent) do
            if m.m:find("^BL|1|[^|]+|claim|%d+|" .. me .. "|" .. me .. "|" .. badge .. "|") then n = n + 1 end
        end
        return n
    end
    local seq = 0
    local function theirClaim(sender, badge, times, value)
        seq = seq + 1
        local who = ns.key(sender)
        local t = B.FRESH_START + 50000 + seq    -- (the sim's clock is from before the fresh start: a claim then is dropped)
        local id = ("%xab%03x"):format(t, seq)
        local m = ("BL|1|%s|claim|%d|%s|%s|%s|%d|%d|%d|0.6.0||"):format(id, t, who, who, badge, times, LB.WeekOf(t), value)
        W.fire("CHAT_MSG_ADDON", "MWG1", m, "GUILD", sender)
        return m
    end
    local function printed(what, from)
        local n = 0
        for i = from + 1, #W.prints do if W.prints[i]:find(what, 1, true) then n = n + 1 end end
        return n
    end

    -- One kind: `series`, the copper tier `badge`, the place's `zone` (an
    -- objective id or a site key), `take(ct)` takes it for us at `ct`,
    -- `what` the line it prints.
    local function together(label, series, badge, zone, take, what)
        local goal = B.Get(badge).goal
        -- (me one short: goal - 1 of them before, long ago, a place in the region)
        local seeds = {}
        for i = 1, goal - 1 do
            local at = B.FRESH_START + 1000 * i
            seeds[i] = { series = series, zone = zone, name = zone, at = at, week = LB.WeekOf(at) }
        end
        ns.db.objectiveCaptures = seeds
        ns.db.badgeClaimed = {}
        local _, before = C.Weeks(series)
        W.advance(3)                                     -- (inside it a while, before it falls)
        local claims0, from = claimsSent(badge), #W.prints
        local ct = time()
        take(ct); W.advance(2)
        take(ct + 2); W.advance(1)                       -- (Thalanor's sync of it: re-stamped)
        take(ct + 5); W.advance(3)                       -- (Caelith's, later still)
        local _, after = C.Weeks(series)
        check(before == goal - 1 and after == goal, label .. ": taken together, my progress up by one ("
            .. tostring(before) .. " -> " .. tostring(after) .. ")")
        check(printed(what, from) == 1, label .. ": told once")
        local mine = B.Mine().badges[badge]
        check(mine and mine.times == 1, label .. ": my copper tier earned once")
        W.advance(3)                                     -- (the claim goes out)
        check(claimsSent(badge) == claims0 + 1, label .. ": claimed once, to the guild")
        -- Their claims: each on their own board, mine unchanged.
        local m = theirClaim("Thalanor-Oakheart", badge, 1, goal)
        W.fire("CHAT_MSG_ADDON", "MWG1", m, "GUILD", "Thalanor-Oakheart")   -- (the same claim heard twice)
        theirClaim("Thalanor-Oakheart", badge, 1, goal)                   -- (and claimed twice over)
        theirClaim("Caelith-Shade", badge, 1, goal)
        W.advance(1)
        local t, c = B.Of(tha).badges[badge], B.Of(cae).badges[badge]
        check(t and t.times == 1 and c and c.times == 1, label .. ": their copper tiers from their claims, once each")
        local _, still = C.Weeks(series)
        check(still == goal and B.Mine().badges[badge].times == 1, label .. ": their claims don't change mine")
        check(claimsSent(badge) == claims0 + 1, label .. ": no second claim of mine")
    end

    local inZone, onSite
    local node = { id = "ash_forest_song", name = "Forest Song", status = "captured", owner = "Horde", capturedTime = 1 }
    local outpost = { siteKey = "anadora", id = "anadora" }
    local fort = { siteKey = "mulgore", id = "mulgore", isFortress = true }
    _G.OverlordDB = { outposts = {
        anadora = { status = "held", ownerFaction = "Horde", claimedAt = 0 },
        mulgore = { status = "held", ownerFaction = "Horde", claimedAt = 0 },
    } }
    _G.Overlord = {
        PlayerFaction = "Alliance", L = {},
        Fronts = { activeFrontId = "ashenvale", ResolveFrontByMapID = function() return {} end },
        Zones = { GetCurrentPlayerZone = function() return inZone end },
        ZoneDatabase = { node },
        OutpostSites = { anadora = outpost, mulgore = fort },   -- (Overlord lists its forts as outposts too)
        GuildKeepSites = { mulgore = fort },
        Outpost = {
            IsPlayerOnOutpostMap = function() return onSite ~= nil, onSite end,
            IsPlayerInOutpostGeometry = function(_, site) return site == onSite end,
        },
    }

    inZone = node
    together("capture point", "captures", "ol1", node.id, function(ct)
        node.status, node.owner, node.capturedTime = "captured", "Alliance", ct
    end, "Objective taken, with you in it:")
    inZone = nil

    onSite = outpost
    together("outpost", "outposts", "ul1", "anadora", function(ct)
        local st = OverlordDB.outposts.anadora
        st.status, st.ownerFaction, st.claimedAt = "held", "Alliance", ct
    end, "Outpost taken, with you in it:")

    onSite = fort
    together("fort", "forts", "fl1", "mulgore", function(ct)
        local st = OverlordDB.outposts.mulgore
        st.status, st.ownerFaction, st.claimedAt = "held", "Alliance", ct
    end, "Fort taken, with you in it:")
    onSite = nil
    local asOutpost = false
    for _, c in ipairs(ns.db.objectiveCaptures) do
        if c.series == "outposts" and c.zone == "mulgore" then asOutpost = true end
    end
    check(not asOutpost, "a fort taken is a fort, not an outpost")
    -- One kept as an outpost before (Sun Rock Retreat, 0.7.2): a fort again.
    ns.db.objectiveCaptures = { { series = "outposts", zone = "stonetalon", name = "Sun Rock Retreat",
        at = B.FRESH_START + 5000, week = LB.WeekOf(B.FRESH_START + 5000) } }
    local _, nf = C.Weeks("forts")
    local _, no = C.Weeks("outposts")
    check(nf == 1 and no == 0, "a fort kept as an outpost before counts as a fort")

    _G.Overlord, _G.OverlordDB = nil, keepDB
    ns.db.objectiveCaptures, ns.db.badgeClaimed = keepCaps, keepClaimed
end

-- Tor ilisar'thera'nal! (Total Victory on Ashenvale), from Overlord's
-- SetVictoryCooldown (a small Overlord, faked). It counts when I'm in
-- Ashenvale and I, or (in a group) a member of it, was inside the
-- capital, Splintertree Post, as it fell; heard of up to 15 min late; once
-- however many tell it, however often. Tiers by how many in all.
do
    local B, C = ns.Badges, ns.Captures
    local keepCaps, keepGroup, keepMap = ns.db.objectiveCaptures, W.group, W.map
    ns.db.objectiveCaptures = {}
    local inZone
    local st = { id = "ash_splintertree", name = "Splintertree Post", status = "captured", owner = "Horde", capturedTime = 1,
        center = { 50, 50 }, radius = 5 }
    local rn = { id = "ash_raynewood", name = "Raynewood Retreat", status = "captured", owner = "Alliance", capturedTime = 1,
        center = { 20, 20 }, radius = 5 }
    local O = {
        PlayerFaction = "Alliance", L = {},
        Fronts = { activeFrontId = "ashenvale", ResolveFrontByMapID = function() return {} end,
            GetEnemyCapitalId = function() return "ash_splintertree" end, GetMapID = function() return 1440 end },
        Zones = { GetCurrentPlayerZone = function() return inZone end, SetVictoryCooldown = function() end,
            GetMapAspectRatio = function() return 1 end },
        ZoneDatabase = { rn, st },
    }
    _G.Overlord = O
    W.fire("ADDON_LOADED", "Overlord")                     -- (Moonwardens hooks its victories)
    W.map = 1440
    local function victories() local _, n = C.Weeks("victory"); return n end
    local function lastLog() local l = ns.db.victoryLog or {}; return l[#l] and l[#l].result or "" end
    local function partySent()
        local n = 0
        for _, m in ipairs(W.sent) do if m.m:find("^TV|") and m.ch == "PARTY" then n = n + 1 end end
        return n
    end
    local function tv(from, t) W.fire("CHAT_MSG_ADDON", "MWG1", "TV|1|ashenvale|" .. t, "PARTY", from) end
    local function fall()                                  -- (Splintertree taken for us, now)
        local t = time()
        st.status, st.owner, st.capturedTime = "captured", "Alliance", t
        return t
    end
    local function nextVictory() W.advance(1900, 1) end   -- (the next one: well apart)

    -- 1. In a party, inside Splintertree as it falls, then gone; another
    -- point re-stamped after it (a guildmate's sync); Overlord hears of the
    -- victory 3 minutes on, dated by the capital's fall.
    W.group = { "Thalanor Oakheart", "Caelith Shade" }
    W.units.party1 = { name = "Thalanor Oakheart" }
    W.units.party2 = { name = "Caelith Shade" }
    inZone = st
    W.advance(3)
    local ct = fall()
    W.advance(2)
    inZone = nil
    rn.capturedTime = ct + 4
    W.advance(180)
    local tv0 = partySent()
    O.Zones:SetVictoryCooldown("ashenvale", "Alliance", ct)
    W.advance(1)
    check(victories() == 1, "victory: counted when heard 3 min late, another point stamped after the capital")
    check(lastLog():find("^counted %(group%), heard %d+ s late"), "victory: logged as counted: " .. lastLog())
    check(partySent() == tv0 + 1, "victory: told to the party")

    -- 2. The whole party reports it, again and again: Overlord records it
    -- three more times (its paths, a few seconds apart), each groupmate
    -- tells it twice with their own stamps. Still one; told once.
    for _, d in ipairs({ 0, 2, 5 }) do O.Zones:SetVictoryCooldown("ashenvale", "Alliance", ct + d) end
    for _, d in ipairs({ 0, 1, 3, 5 }) do tv("Thalanor-Oakheart", ct + d); tv("Caelith-Shade", ct - d) end
    W.advance(1)
    check(victories() == 1, "victory: reported by the whole party, over and over: counted once")
    check(partySent() == tv0 + 1, "victory: told to the party once, not each time it's heard")

    -- 3. Thalanor inside as it falls, me elsewhere in Ashenvale; heard 1 min late.
    nextVictory()
    W.unitPos = { party1 = { 0.5, 0.5 } }
    W.advance(3)
    local ct2 = fall()
    W.advance(3)
    W.unitPos = nil
    W.advance(60)
    O.Zones:SetVictoryCooldown("ashenvale", "Alliance", ct2)
    W.advance(1)
    check(victories() == 2, "victory: a party member inside as it fell counts it for me (in Ashenvale)")

    -- 4. Thalanor inside a minute before it fell, gone by then: not counted.
    nextVictory()
    W.unitPos = { party1 = { 0.5, 0.5 } }
    W.advance(3)
    W.unitPos = nil
    W.advance(60)
    local ct3 = fall()
    W.advance(2)
    O.Zones:SetVictoryCooldown("ashenvale", "Alliance", ct3)
    W.advance(1)
    check(victories() == 2 and lastLog():find("^not counted: no one in my group"), "victory: inside before, not as it fell: not counted (" .. lastLog() .. ")")

    -- 5. Thalanor inside as it fell, but I'm not in Ashenvale: not counted -
    -- from Overlord, nor from his word.
    nextVictory()
    W.unitPos = { party1 = { 0.5, 0.5 } }
    W.advance(3)
    local ct4 = fall()
    W.advance(2)
    W.unitPos = nil
    W.map = 1439
    O.Zones:SetVictoryCooldown("ashenvale", "Alliance", ct4)
    tv("Thalanor-Oakheart", ct4)
    W.advance(1)
    check(victories() == 2 and lastLog():find("^not counted: not in Ashenvale"), "victory: out of Ashenvale: not counted (" .. lastLog() .. ")")
    W.map = 1440

    -- 6. A groupmate's word alone (Overlord saw nothing here), in Ashenvale: counted.
    nextVictory()
    local ct5 = time() - 20
    tv("Caelith-Shade", ct5)
    W.advance(1)
    check(victories() == 3 and lastLog():find("told by", 1, true), "victory: told by a party member, in Ashenvale: counted")

    -- 7. Solo and never inside it: not counted.
    W.group = {}
    W.units.party1, W.units.party2 = nil, nil
    nextVictory()
    local ct6 = fall()
    W.advance(2)
    O.Zones:SetVictoryCooldown("ashenvale", "Alliance", ct6)
    W.advance(1)
    check(victories() == 3 and lastLog():find("^not counted: not inside Splintertree Post"), "victory: solo, never inside: not counted (" .. lastLog() .. ")")
    -- (one from long ago, replayed: nothing)
    nextVictory()
    O.Zones:SetVictoryCooldown("ashenvale", "Alliance", time() - 1000)
    W.advance(1)
    check(victories() == 3, "victory: an old one replayed doesn't count")

    -- The tiers: 1, 5, 10, 20; copper once at three (no "x3").
    local mine = B.Mine().badges
    check(B.Get("tv").tier == "copper" and B.Get("tv2").goal == 5 and B.Get("tv3").goal == 10 and B.Get("tv4").goal == 20
        and B.Get("tv").track == B.Get("tv4").track, "Tor ilisar'thera'nal!: tiers 1, 5, 10, 20, one track, copper keeps the id tv")
    check(mine.tv.times == 1 and mine.tv2.times == 0 and mine.tv2.value == 3, "three victories: copper once, silver 3/5")
    local printed = #W.prints
    SlashCmdList.MOONWARDENS("test victory")
    check(table.concat(W.prints, "\n", printed + 1):find("counted (group)", 1, true), "/mw test victory lists them")

    _G.Overlord = nil
    W.group, W.map = keepGroup, keepMap
    ns.db.objectiveCaptures = keepCaps
end

-- An officer's Grant Badge: the badge, the tiers under it, and (for one
-- counted toward, patrols) its count at the goal - what's added after
-- counts on top; revoked, all of it goes. (The ledger keeps nothing from
-- before the fresh start: the server clock is moved past it here.)
do
    local B, L = ns.Badges, ns.Ledger
    local realGST = GetServerTime
    GetServerTime = function() return B.FRESH_START + 200000 + W.clock end
    local tha = ns.key("Thalanor-Oakheart")
    local g = L.Award(tha, "pt2", 0, "grant test")
    check(g, "officer grants Owl's Vigilance silver")
    local r = B.Of(tha).badges
    check(r.pt1.times == 1 and r.pt2.times == 1 and r.pt3.times == 0 and r.pt3.value == 15,
        "granted silver: copper too, and gold's progress at silver's goal (" .. tostring(r.pt3.value) .. "/30)")
    W.advance(2)
    local p = L.Award(tha, "pt1", 1, "one more patrol")
    r = B.Of(tha).badges
    check(p and r.pt3.value == 16, "a patrol added after the grant counts on top (" .. tostring(r.pt3.value) .. ")")
    W.advance(2)
    local rv = L.Revoke(g.id, "test: a mistake")
    r = B.Of(tha).badges
    check(rv and r.pt2.times == 0 and r.pt1.times == 0 and r.pt3.value == 1, "the grant revoked: its count goes with it")
    -- A track counted by the addon (kills): granting silver gives copper too.
    local k = L.Award(tha, "lt2", 0, "grant test")
    r = B.Of(tha).badges
    check(k and r.lt1.times == 1 and r.lt2.times == 1 and r.lt3.times == 0, "granted kills silver: copper too")
    -- (the test's events: gone again)
    for _, e in ipairs({ g, p, rv, k }) do if e then ns.db.ledger[e.id] = nil end end
    GetServerTime = realGST
end

-- A fresh start in this week (moved here for the check), its week carried
-- over (FRESH_KEEPS_WEEK): my kills this week, all of them, toward the
-- kills badges, and a guildie's from the board too. Without it, only kills
-- after the fresh start ran here.
do
    local B, LB = ns.Badges, ns.Leaderboard
    local keep = { B.FRESH_START, B.FRESH_KEEPS_WEEK, ns.db.freshStart, ns.db.badgeFreshBase, ns.db.badgeClaimed }
    local cur = LB.Week()
    local mine = LB.Mine(cur)
    B.FRESH_START = LB.WeekStart(cur) + 60
    B.FRESH_KEEPS_WEEK = true
    ns.db.freshStart = nil
    ns.db.movedNoticeSeen, ns.db.badgeTabNew, ns.db.badgeUnseen = true, nil, {}
    B.FreshStartLocal()
    check(mine > 0 and B.MyWeeks()[cur] == mine, "fresh start, week carried over: all " .. mine .. " of my kills this week count")
    check(ns.db.movedNoticeSeen == nil and ns.db.badgeKnown == nil and next(ns.db.badgeNew) == nil,
        "fresh start: the moved notice to show again, the new-badge dots as on a first load")
    ns.BadgesUI.New.Check(); W.advance(1)
    check(ns.db.badgeTabNew and next(ns.db.badgeUnseen) ~= nil, "fresh start: the Badges tab's dot, and the badges not earned new to see")
    local tha = ns.key("Thalanor-Oakheart")
    local onBoard = (ns.db.board[cur] or {})[tha]
    check(onBoard and B.WeeksOf(tha)[cur] == onBoard.c, "fresh start, week carried over: a guildie's kills this week, from the board")
    -- (the week before carried too, FRESH_CARRY_BACK: last week's board, mine and theirs)
    local keepBack = B.FRESH_CARRY_BACK
    B.FRESH_CARRY_BACK = 1
    local lastBoard = (ns.db.board[cur - 1] or {})[tha]
    check(lastBoard and lastBoard.c > 0 and B.WeeksOf(tha)[cur - 1] == lastBoard.c
        and B.MyWeeks()[cur - 1] == (LB.Mine(cur - 1) > 0 and LB.Mine(cur - 1) or nil),
        "the week before carried too: last week's kills, from the board")
    B.FRESH_CARRY_BACK = 0
    check(B.WeeksOf(tha)[cur - 1] == nil and B.MyWeeks()[cur - 1] == nil, "not carried back: last week's don't count")
    B.FRESH_CARRY_BACK = keepBack
    B.FRESH_KEEPS_WEEK = false
    ns.db.freshStart = nil
    B.FreshStartLocal()
    check((B.MyWeeks()[cur] or 0) == 0 and B.WeeksOf(tha)[cur] == nil, "fresh start, week not carried: none of this week's kills before it")
    B.FRESH_START, B.FRESH_KEEPS_WEEK, ns.db.freshStart, ns.db.badgeFreshBase, ns.db.badgeClaimed = unpack(keep)
end

-- Vengeance Abides (the rank of Huntress): only a Huntress's own client
-- files its request, once. An officer (above it), or any other rank,
-- logging in for the first time files none.
do
    local B, L = ns.Badges, ns.Ledger
    local realGST = GetServerTime
    GetServerTime = function() return math.floor(B.FRESH_START + 400000 + W.clock) end   -- (whole seconds, as the game's)
    local keepRank, keepAsked, keepTest = W.roster[1][2], ns.db.rankRequested, ns.db.testMode
    ns.db.testMode = nil
    local function asked(id)
        local n = 0
        for _, m in ipairs(W.sent) do
            if m.m:find("^BL|1|[^|]+|request|%d+|" .. ns.meKey .. "|" .. ns.meKey .. "|" .. (id or "hr") .. "|") then n = n + 1 end
        end
        return n
    end
    local function firstLogin(rank)
        W.roster[1][2] = rank
        ns.Roster.Build()
        ns.db.rankRequested = {}                          -- (as on a first login)
        L.CheckClaims()
        W.advance(5)                                      -- (anything sent goes out)
    end
    local n0, s0 = asked(), asked("sr")
    firstLogin("Warden-General")
    check(asked() == n0 and not ns.db.rankRequested.hr, "an officer's first login: no Vengeance Abides request")
    firstLogin("Council")
    check(asked() == n0, "the guild's top rank: none either")
    firstLogin("Sentinel")
    check(asked() == n0, "a rank below Huntress: none")
    -- Sentinel (Kalimdor Defense): the same, for the rank of Sentinel.
    check(asked("sr") == s0 + 1 and ns.db.rankRequested.sr, "a Sentinel's first login: a Sentinel request")
    check(B.Get("sr").cat == "kalimdor" and B.Get("sr").name == "Sentinel", "Sentinel: on Kalimdor Defense")
    L.CheckClaims(); W.advance(5)
    check(asked("sr") == s0 + 1, "Sentinel: not again")
    firstLogin("Huntress")
    L.CheckClaims(); W.advance(5)
    check(asked() == n0 + 1, "and not again")
    check(asked("sr") == s0 + 1, "a Huntress: no Sentinel request")
    -- (put back: the rank, and the request made here gone from the ledger)
    for id, e in pairs(ns.db.ledger) do if e.kind == "request" and (e.badge == "hr" or e.badge == "sr") and e.who == ns.meKey then ns.db.ledger[id] = nil end end
    W.roster[1][2] = keepRank
    ns.Roster.Build()
    ns.db.rankRequested, ns.db.testMode = keepAsked, keepTest
    GetServerTime = realGST
end

-- The "Moonwardens has moved" notice: shown at login, in a window of its
-- own (not the confirm box); Escape doesn't close it, only Okay - for good.
do
    local n = ns.UI.Notice()
    check(n and n == MoonwardensNotice and n:IsShown(), "the moved notice shown at login")
    local esc = false
    for _, name in ipairs(UISpecialFrames or {}) do if name == "MoonwardensNotice" then esc = true end end
    check(not esc, "Escape doesn't close it")
    n.ok._scripts.OnClick(n.ok)
    check(not n:IsShown() and ns.db.movedNoticeSeen == true, "Okay closes it, for good")
    ns.db.movedNoticeSeen = nil
    SlashCmdList.MOONWARDENS("test notice")
    check(n:IsShown(), "/mw test notice shows it again")
    n.ok._scripts.OnClick(n.ok)
end

-- The guild window's side tabs: their order, dragged and kept (the guild
-- window isn't in the mock: the ordering itself).
do
    local GT = ns.GuildTabs
    local def = { "mw:Leaderboard", "game:ChatTab", "game:RosterTab", "game:GuildInfoTab", "mw:Stats" }
    check(table.concat(GT.OrderIds(def, nil), ",") == table.concat(def, ","), "tab order: none kept, the default")
    local kept = { "game:RosterTab", "mw:Stats", "mw:Leaderboard", "game:ChatTab", "game:GuildInfoTab" }
    check(table.concat(GT.OrderIds(def, kept), ",") == table.concat(kept, ","), "tab order: the kept order")
    check(table.concat(GT.OrderIds({ "mw:Leaderboard", "game:ChatTab", "game:NewTab" }, { "game:ChatTab", "mw:Leaderboard" }), ",")
        == "game:ChatTab,mw:Leaderboard,game:NewTab", "tab order: a tab the kept order doesn't name goes last")
    local m = { 100, 60, 20 }                                    -- (three tabs' middles, top first)
    check(GT.DropAt(m, 120) == 1 and GT.DropAt(m, 80) == 2 and GT.DropAt(m, 40) == 3 and GT.DropAt(m, 0) == 4, "dropped above, between, below")
    local o = { "a", "b", "c", "d" }
    check(table.concat(GT.MoveId(o, "d", 1), "") == "dabc" and table.concat(GT.MoveId(o, "a", 5), "") == "bcda"
        and table.concat(GT.MoveId(o, "a", 3), "") == "bacd" and table.concat(GT.MoveId(o, "c", 3), "") == "abcd",
        "a tab moved up, to the bottom, down one, onto itself")
end

-- Bane of the Horde (Leaders.lua): Thrall, Cairne or Sylvanas slain with me
-- in the raid that killed them, beside them as they fell, or having seen
-- them in the 5 minutes before; each death once, however many tell it.
do
    local B, C = ns.Badges, ns.Captures
    local keepCaps, keepMap, keepPos, keepGroup = ns.db.objectiveCaptures, W.map, W.pos, W.group
    ns.db.objectiveCaptures = {}
    local function kills() local _, n = C.Weeks("leaders"); return n end
    local function guid(npc, spawn) return ("Creature-0-1-1-1-%d-%s"):format(npc, spawn) end
    local function lkSent()
        local n = 0
        for _, m in ipairs(W.sent) do if m.m:find("^LK|") then n = n + 1 end end
        return n
    end
    local function lk(from, npc, spawn, t, how)
        W.fire("CHAT_MSG_ADDON", "MWG1", ("LK|1|%d|%s|%d|%s"):format(npc, spawn, t, how), "GUILD", from)
    end
    W.map = 1440
    -- 1. My raid's killing blow on Thrall: counted, and told to the guild once.
    local lk0 = lkSent()
    W.fire("PARTY_KILL", "Player-1-0001", guid(4949, "00A1"))
    W.advance(1)
    check(kills() == 1 and lkSent() == lk0 + 1, "Thrall slain by my raid: counted, told the guild")
    -- (again, and told back by a guildie: once)
    W.fire("PARTY_KILL", "Player-1-0001", guid(4949, "00A1"))
    lk("Thalanor-Oakheart", 4949, "00A1", time(), "k")
    W.advance(1)
    check(kills() == 1 and lkSent() == lk0 + 1, "the same death again: once")
    -- 2. Cairne seen (my target) in Thunder Bluff; I leave; a guildie sees him
    -- die 2 minutes on: counted. Seen 6 minutes before: not.
    W.map = 1456
    W.units.target = { guid = guid(3057, "00B1") }
    W.fire("PLAYER_TARGET_CHANGED")
    W.units.target = nil
    W.map = 1440
    W.advance(120)
    lk("Caelith-Shade", 3057, "00B1", time(), "s")
    W.advance(1)
    check(kills() == 2, "Cairne seen 2 min before he died: counted")
    W.map = 1456
    W.units.target = { guid = guid(3057, "00B2") }
    W.fire("PLAYER_TARGET_CHANGED")
    W.units.target = nil
    W.map = 1440
    W.advance(360, 1)
    lk("Caelith-Shade", 3057, "00B2", time(), "s")
    W.advance(1)
    check(kills() == 2, "seen 6 min before: not counted")
    -- 3. In Sylvanas's seat as she dies (a guildie saw it): counted.
    W.map = 1458
    W.pos = { 0.578, 0.916 }
    W.advance(3)
    lk("Caelith-Shade", 10181, "00C1", time(), "s")
    W.advance(1)
    check(kills() == 3, "beside Sylvanas as she fell: counted")
    -- (on the High Rise, wherever on it, as Cairne dies: counted)
    W.map, W.pos, W.subzone = 1456, { 0.1, 0.1 }, "High Rise"
    W.advance(3)
    lk("Caelith-Shade", 3057, "00B3", time(), "s")
    W.advance(1)
    W.subzone = ""
    check(kills() == 4, "on the High Rise as Cairne fell: counted")
    -- 4. A groupmate's raid kill of Thrall, me far away: counted; the same
    -- from someone not in my group: not.
    W.map, W.pos = 1440, keepPos
    W.advance(30)
    W.group = { "Thalanor Oakheart" }
    W.fire("GROUP_ROSTER_UPDATE")
    lk("Thalanor-Oakheart", 4949, "00A2", time(), "k")
    lk("Caelith-Shade", 4949, "00A3", time(), "k")
    W.advance(1)
    check(kills() == 5, "a groupmate's raid kill counts; another's group's doesn't")
    -- 5. Thrall seen dead in Orgrimmar (my target): counted, and told.
    W.group = {}
    W.fire("GROUP_ROSTER_UPDATE")
    W.map = 1454
    local lk1 = lkSent()
    W.units.target = { guid = guid(4949, "00A4"), dead = true }
    W.fire("PLAYER_TARGET_CHANGED")
    W.advance(1)
    check(kills() == 6 and lkSent() == lk1 + 1, "Thrall seen dead: counted, told the guild")
    W.units.target = nil
    -- (an old death told: nothing)
    lk("Caelith-Shade", 10181, "00C2", time() - 1000, "s")
    W.advance(1)
    check(kills() == 6, "an old death told: not counted")
    -- The badge: four tiers, its own page.
    check(B.Get("fk1").goal == 1 and B.Get("fk2").goal == 3 and B.Get("fk3").goal == 9 and B.Get("fk4").goal == 15
        and B.Get("fk1").track == B.Get("fk4").track and B.Get("fk1").cat == "kalimdor" and not B.IsPage("capitals")
        and not B.Needs(B.Get("fk1")), "Bane of the Horde: tiers 1, 3, 9, 15, on Kalimdor Defense, no Overlord needed")
    local m = B.Mine().badges
    check(m.fk1.times == 1 and m.fk2.times == 1 and m.fk3.times == 0 and m.fk3.value == 6, "six kills: copper and silver, gold 6/9")
    W.map, W.pos, W.group = keepMap, keepPos, keepGroup
    W.fire("GROUP_ROSTER_UPDATE")
    ns.db.objectiveCaptures = keepCaps
end

-- A badge not earned yet says so in its tooltip ("Not Collected"); an
-- earned one doesn't. The Overview's checkbox: View Only Collected Badges.
do
    local K, B = ns.BadgesUI.Kit, ns.Badges
    local owner = W.new("Frame", nil)
    local function tipFor(id, times)
        K.badgeTooltip(owner, B.Get(id), { times = times, value = 0, goal = B.Get(id).goal })
        return table.concat(GameTooltip.lines, "\n")
    end
    check(tipFor("lt4", 0):find("Not Collected", 1, true), "a badge not earned: Not Collected in its tooltip")
    check(not tipFor("lt1", 1):find("Not Collected", 1, true), "an earned one: no Not Collected")
    GameTooltip:Hide()
    local said = false
    for _, f in pairs(W.frames or {}) do
        if type(f) == "table" and f._text == "View Only Collected Badges" then said = true end
    end
    check(said, "the Overview's checkbox reads View Only Collected Badges")
end

-- November's Huntress Training has ended: its card isn't active (grey for
-- anyone who earned none of it), and its rows are folded away.
do
    local nov = ns.Badges.Get("bh:2026-11")
    check(nov and nov.kind == "parent" and nov.active == false, "November's Huntress Training: ended, not active")
    local ui = ns.db.badgeUI
    check(ui and ui.folded and ui.folded["bh:2026-11"] and not ui.open["bh:2026-11"], "November's Huntress Training: folded")
    -- Not collected: not among the Overview's badges still to get.
    local none = { badges = {} }
    for _, b in ipairs(ns.Badges.LIST) do none.badges[b.id] = { times = 0, value = 0, goal = b.goal } end
    local listed, others = false, 0
    for _, it in ipairs(ns.Badges.Unearned(none)) do
        if it.b.month == "2026-11" then listed = true else others = others + 1 end
    end
    check(not listed and others > 0, "November's Huntress Training: not on the Overview unless collected")
    check(nov.ended == true, "November's Huntress Training: marked ended, for its No Longer Available")
    -- Each of its Hunt Targets says No Longer Available in its tooltip.
    local owner, all = W.new("Frame", nil), true
    for _, cid in ipairs(nov.children) do
        local c = ns.Badges.Get(cid)
        ns.BadgesUI.Kit.badgeTooltip(owner, c, { times = 0, value = 0, goal = 1 })
        if not table.concat(GameTooltip.lines, " | "):find("No Longer Available", 1, true) then all = false end
    end
    GameTooltip:Hide()
    check(#nov.children == 5 and all, "November's Hunt Targets: No Longer Available in their tooltips")
end

-- /mw version: mine (the code's own), then guildies heard, newest first.
do
    W.fire("CHAT_MSG_ADDON", "MWG1", "V|1|0.6.0", "GUILD", "Thalanor-Oakheart")
    W.fire("CHAT_MSG_ADDON", "MWG1", "V|1|" .. ns.VERSION, "GUILD", "Caelith-Shade")
    local printed = #W.prints
    SlashCmdList.MOONWARDENS("version")
    local out = table.concat(W.prints, "\n", printed + 1)
    local a, b = out:find(ns.VERSION, 1, true), out:find("0.6.0", 1, true)
    check(out:find("you: v" .. ns.VERSION, 1, true) and not out:find("commands:", 1, true),
        "/mw version: mine, from the code (not the command list)")
    check(a and b and out:find("Caelith", 1, true) and out:find("Thalanor", 1, true)
        and out:find("Caelith", 1, true) < out:find("Thalanor", 1, true), "/mw version: guildies heard, newest first")
end

-- In a battleground the roster's member details are secret: our member
-- tooltip leaves them alone (never sets, compares or reads one), and reads
-- them again as ever once they aren't.
do
    local SECRET = {}
    local keepIs = _G.issecretvalue
    _G.issecretvalue = function(v) return v == SECRET end
    local row = W.new("Button", "RosterRowTest")
    GameTooltip:SetOwner(nil)
    local ok = pcall(ns.MemberTooltip, row, { name = SECRET, presence = SECRET, classID = SECRET, memberNote = SECRET, guildRank = SECRET })
    check(ok and GameTooltip._owner ~= row and #GameTooltip.lines == 0, "roster tooltip: secret member details left alone")
    _G.issecretvalue = keepIs
    ns.MemberTooltip(row, { name = "Thalanor-Oakheart", guildRank = "Sentinel", memberNote = "" })
    check(GameTooltip._owner == row and GameTooltip.lines[1] == "Thalanor-Oakheart", "roster tooltip: readable details as ever")
    GameTooltip:SetOwner(nil)
end

-- Secret names and roster details (a battleground): a unit's key is nil,
-- not an error; the roster keeps a member's last readable details.
do
    local SECRET = "Thalanor"
    local keepIs = _G.issecretvalue
    local keepGroup = W.group
    W.group = { "Thalanor Oakheart" }
    check(ns.unitKey("party1") == "thalanor oakheart", "unitKey: a readable name")
    _G.issecretvalue = function(v) return v == SECRET end
    check(ns.unitKey("party1") == nil, "unitKey: a secret name gives nil")
    -- (Thalanor's zone secret on a rebuild: his last readable entry stays)
    local before = ns.Roster.Get("thalanor oakheart")
    local row = W.roster[2]
    local keepZone = row[6]
    row[6] = SECRET
    _G.issecretvalue = function(v) return v == SECRET end
    ns.Roster.Build()
    local after = ns.Roster.Get("thalanor oakheart")
    check(after ~= nil and after.zone == before.zone and after.zone ~= SECRET, "roster: a secret field keeps the last readable entry")
    row[6] = keepZone
    _G.issecretvalue = keepIs
    W.group = keepGroup
    ns.Roster.Build()
end

-- An offline guildie's badges: no whisper (the game would say "No player
-- named ..."); what an online one sends is kept for when they're offline
do
    ns.Roster.Build()
    local vel, tha = ns.key("Velanya-Dawnleaf"), ns.key("Thalanor-Oakheart")
    local before = countSent("BQ")
    ns.Badges.Request(vel); W.advance(2)
    check(countSent("BQ") == before, "offline guildie: badges not asked for")
    W.advance(11)
    ns.Badges.Request(tha); W.advance(2)
    check(countSent("BQ") == before + 1, "online guildie: badges asked for")
    W.fire("CHAT_MSG_ADDON", "MWG1", "BS|1|1|1|2900:7", "WHISPER", "Thalanor-Oakheart")
    local c = ns.db.badgeCache and ns.db.badgeCache[tha]
    check(c and c.weeks and c.weeks[2900] == 7 and ns.Badges.SavedAt(tha), "their answer kept between sessions")
end

-- Chosen of Elune: a day after a reset, my place on last week's board is
-- claimed, once. Not for the fresh start's own week or before it (officers
-- granted those by hand); from the week after it, every week.
do
    local B, L, LB = ns.Badges, ns.Ledger, ns.Leaderboard
    local realGST, keepPC, keepBoard = GetServerTime, ns.db.placementClaimed, ns.db.board
    local me, tha = ns.meKey, ns.key("Thalanor-Oakheart")
    local fw = B.FreshWeek()
    local function lbClaims(badge)
        local n = 0
        for _, m in ipairs(W.sent) do
            if m.m:find("^BL|1|[^|]+|claim|%d+|" .. me .. "|" .. me .. "|" .. badge .. "|") then n = n + 1 end
        end
        return n
    end
    local function at(week, secs) GetServerTime = function() return LB.WeekStart(week) + secs end end
    ns.db.placementClaimed, ns.db.board = {}, {}
    ns.db.board[fw] = { [me] = { n = ns.me, c = 50 }, [tha] = { n = "Thalanor Oakheart", c = 20 } }
    ns.db.board[fw + 1] = { [me] = { n = ns.me, c = 50 }, [tha] = { n = "Thalanor Oakheart", c = 80 } }
    local before1, before2 = lbClaims("lb1"), lbClaims("lb2")
    at(fw + 1, 2 * 86400); L.CheckClaims()
    check(lbClaims("lb1") == before1, "Chosen of Elune: the fresh start's own week isn't claimed")
    at(fw + 2, 3600); L.CheckClaims()
    check(lbClaims("lb2") == before2, "Chosen of Elune: not claimed in the first day after the reset")
    at(fw + 2, 86400 + 60); L.CheckClaims(); L.CheckClaims(); W.advance(3)
    check(lbClaims("lb2") == before2 + 1 and lbClaims("lb1") == before1,
        "Chosen of Elune: the week after the fresh start claimed, 2nd place, once")
    GetServerTime, ns.db.placementClaimed, ns.db.board = realGST, keepPC, keepBoard
end

-- The monthly board: calendar months on the realm's clock (here 8 hours
-- behind UTC), turning on the 1st at 12:01am; my month counted from my
-- kill log by the zones that count now; sent on H, the board on HM; This
-- Month and Last Month in the view dropdown (Last Month greyed out until
-- January 2027); Light of the Full Moon claimed by the month's winner.
do
    local B, L, LB = ns.Badges, ns.Ledger, ns.Leaderboard
    local me, tha = ns.meKey, ns.key("Thalanor-Oakheart")
    local realGST = GetServerTime
    local keep = { kills = ns.db.kills[me], mb = ns.db.monthBoard, board = ns.db.board,
        mc = ns.db.monthClaimed, pc = ns.db.placementClaimed }
    local T = 0
    GetServerTime = function() return T end
    GetGameTime = function()
        local t = GetServerTime() - 8 * 3600
        return tonumber(os.date("!%H", t)), tonumber(os.date("!%M", t))
    end
    local DEC, JAN = 2026 * 12 + 11, 2027 * 12
    T = 1796000000                                     -- (any moment: for the offset)
    check(LB.RealmOffset() == -8 * 3600, "realm offset from the realm's clock: " .. LB.RealmOffset())
    local decStart, janStart = LB.MonthStart(DEC), LB.MonthStart(JAN)
    check(os.date("!%Y-%m-%d %H:%M", decStart) == "2026-12-01 08:01" and os.date("!%Y-%m-%d %H:%M", janStart) == "2027-01-01 08:01",
        "months start on the 1st, 12:01am realm time: " .. os.date("!%Y-%m-%d %H:%M", decStart))
    check(LB.MonthOf(decStart) == DEC and LB.MonthOf(decStart - 1) == DEC - 1 and LB.MonthOf(janStart - 1) == DEC
        and LB.MonthOf(janStart) == JAN, "the month a moment is in")
    check(LB.MonthName(DEC) == "December 2026" and LB.MonthName(JAN) == "January 2027", "month names")

    -- My month, from the log: by today's zones (Darkshore counts, even
    -- logged before it did), not the Barrens, an instance, or Stonetalon
    -- off its Peak; 12:00am-12:01am on the 1st is still November.
    ns.db.kills[me] = {
        { t = decStart - 30, m = 1440, k = 1 },
        { t = decStart + 10, m = 1439 },
        { t = decStart + 100, m = 1413 },
        { t = decStart + 200, m = 1440, i = 1 },
        { t = decStart + 300, m = 1442, sz = "Stonetalon Peak" },
        { t = decStart + 400, m = 1442, sz = "Sun Rock Retreat" },
        { t = decStart + 500, z = "Felwood" },
    }
    ns.db.monthBoard, ns.db.board, ns.db.monthClaimed, ns.db.placementClaimed = {}, {}, {}, {}
    T = decStart + 6 * 86400
    LB.Recount()
    check(LB.Month() == DEC and LB.MineMonth() == 3 and LB.MineMonth(DEC - 1) == 1,
        "month recounted from the log: " .. LB.MineMonth() .. " in December, " .. LB.MineMonth(DEC - 1) .. " in November")
    -- Kills now: one more each, and no message per kill - H at most every
    -- 30 s (the first at once, the rest held), carrying both counts.
    W.advance(40)
    local nH = countSent("H")
    W.map, W.instance = 1447, false
    W.fire("PARTY_KILL", "Player-1-0001", "Player-9-0M01"); W.advance(1)
    W.fire("PARTY_KILL", "Player-1-0001", "Player-9-0M02"); W.advance(1)
    check(LB.MineMonth() == 5, "kills in Azshara add to the month: " .. LB.MineMonth())
    W.advance(35)
    local h = lastSent("H")
    check(countSent("H") == nH + 2 and h and h.m:sub(-#("|" .. DEC .. "|5")) == "|" .. DEC .. "|5",
        "two kills in a second: the first H at once, then one held, with the month's count: " .. tostring(h and h.m))

    -- Theirs: on H (older versions send only the week), and the board on HM.
    local wk = LB.Week()
    recv("H|1|" .. wk .. "|3|" .. DEC .. "|9", "Thalanor-Oakheart")
    recv("H|1|" .. wk .. "|4", "Caelith-Shade")
    W.fire("CHAT_MSG_ADDON", "MWG1", "HM|1|" .. DEC .. "|Velanya-Dawnleaf:2,Random-Stranger:70,Thalanor-Oakheart:6", "WHISPER", "Caelith-Shade")
    local rows = LB.MonthRows(DEC)
    check(#rows == 3 and rows[1].key == tha and rows[1].c == 9 and rows[2].key == me and rows[3].c == 2,
        "the month's board from H and HM: highest kept, stranger not shown, no month from an old H")
    local idx
    for i, k in ipairs(LB.Repliers(tha)) do if k == me then idx = i end end
    local nHM = countSent("HM")
    recv("HQ|1|" .. wk .. "|" .. idx, "Thalanor-Oakheart")
    W.advance(15)                                      -- (queued behind the weeks' HS)
    local decHM = false
    for _, m in ipairs(W.sent) do
        if m.m:sub(1, #("HM|1|" .. DEC .. "|")) == "HM|1|" .. DEC .. "|" and m.ch == "WHISPER" and m.to == "Thalanor-Oakheart"
            and m.m:find("Thalanor-Oakheart:9", 1, true) then decHM = true end
    end
    check(countSent("HM") > nHM and decHM, "asked for the board: the month's goes with it, on HM")

    -- The page: the dropdown's This Month; Last Month greyed out in December.
    ns.ToggleWindow(5)
    local pg = LB.page
    pg.SetView("month")
    check(pg.view == "month" and pg.sub:GetText():find("^Horde kills in Northern Kalimdor")
        and pg.reset:GetText():find("^December 2026 standings, Resets January 1  %-  %d+ days? %d+ hours? left$")
        and pg.rows[1].n:GetText() == 9, "This Month: " .. pg.sub:GetText() .. " / " .. pg.reset:GetText())
    pg.SetView("lastmonth")
    check(pg.view == "month" and not LB.ViewEnabled("lastmonth"), "Last Month can't be picked in December")
    local made = {}
    local root = { CreateRadio = function(_, text)
        local d = { text = text, enabled = true }
        function d:SetEnabled(v) self.enabled = v end
        function d:SetTooltip(fn) self.tip = fn end
        made[#made + 1] = d
        return d
    end }
    pg.menu(nil, root)
    local tipLines = {}
    if made[4] and made[4].tip then made[4].tip({ AddLine = function(_, t) tipLines[#tipLines + 1] = t end }) end
    check(#made == 4 and made[1].text == "This Week" and made[3].text == "This Month" and made[3].enabled
        and made[4].text == "Last Month" and made[4].enabled == false and (tipLines[2] or ""):find("Starts in January", 1, true),
        "the dropdown: four views, Last Month greyed out, saying when it starts")

    -- The month turns at 12:01am: a kill a minute before is December's.
    T = janStart - 30
    W.fire("PARTY_KILL", "Player-1-0001", "Player-9-0M03"); W.advance(11)
    check(LB.MineMonth(DEC) == 6, "a kill at 12:00am on the 1st: still December")
    T = janStart + 30
    W.fire("PARTY_KILL", "Player-1-0001", "Player-9-0M04"); W.advance(11)
    check(LB.Month() == JAN and LB.MineMonth() == 1 and LB.MineMonth(DEC) == 6, "12:01am: January, counted afresh")
    check(LB.ViewEnabled("lastmonth"), "Last Month open in January")
    pg.SetView("lastmonth")
    check(pg.view == "lastmonth" and pg.reset:GetText() == "December 2026 final standings" and pg.rows[1].n:GetText() == 9,
        "Last Month: December's final standings")
    pg.SetView("month")
    check(pg.foot:GetText():find("Last month's winner:", 1, true) and pg.foot:GetText():find("(9)", 1, true),
        "This Month's footer: last month's winner")
    pg.SetView("week")
    ns.ToggleWindow()

    -- Light of the Full Moon: the winner's, a day after the month turns, once.
    local lm = B.Get("lm1")
    check(lm and lm.name == "Light of the Full Moon" and lm.cat == "kalimdor" and lm.monthly and lm.place == 1,
        "Light of the Full Moon: on Kalimdor Defense, first place of a month")
    check(B.IconPath("Spell_Nature_MoonGlow") == "Interface\\Icons\\Spell_Nature_MoonGlow" and B.IconPath("item:14155") == nil,
        "icons: a name's path; an item the game doesn't know: the next in the list")
    local function lmClaims()
        local n = 0
        for _, m in ipairs(W.sent) do
            if m.m:find("^BL|1|[^|]+|claim|%d+|" .. me .. "|" .. me .. "|lm1|") then n = n + 1 end
        end
        return n
    end
    local n0 = lmClaims()
    ns.db.monthBoard[DEC][me].c = 12                   -- (first, over Thalanor's 9)
    T = janStart + 3 * 3600 - 60; L.CheckClaims(); W.advance(3)
    check(lmClaims() == n0, "Light of the Full Moon: not in the first 3 hours")
    T = janStart + 3 * 3600 + 60; L.CheckClaims(); L.CheckClaims(); W.advance(3)
    check(lmClaims() == n0 + 1, "Light of the Full Moon: claimed by December's winner, once")
    check(B.Mine().badges.lm1.times == 1, "Light of the Full Moon: earned")
    -- Second place: nothing. (A fresh claim state; Thalanor ahead.)
    ns.db.monthClaimed = {}
    ns.db.monthBoard[DEC][me].c = 1
    L.CheckClaims(); W.advance(3)
    check(lmClaims() == n0 + 1, "Light of the Full Moon: not for second place")
    -- None for November: there's no November board.
    ns.db.monthClaimed = {}
    T = decStart + 2 * 86400
    ns.db.monthBoard[DEC - 1] = { [me] = { n = ns.me, c = 99 } }
    L.CheckClaims(); W.advance(3)
    check(lmClaims() == n0 + 1, "Light of the Full Moon: none for November")

    -- (put back; the claim made here gone from the ledger)
    for id, e in pairs(ns.db.ledger) do if e.badge == "lm1" and e.who == me then ns.db.ledger[id] = nil end end
    GetServerTime, GetGameTime = realGST, nil
    ns.db.kills[me], ns.db.monthBoard, ns.db.board = keep.kills, keep.mb, keep.board
    ns.db.monthClaimed, ns.db.placementClaimed = keep.mc, keep.pc
    W.map = 1440
    LB.Recount()
end

-- Wyld Hunt: players near a bounty are noted only once a bounty has been
-- seen (not every player in a city, each second); from the second it comes
-- into view, so a high-level player already beside it still fails the kill.
do
    local seen, mobs = ns.Hunt.Debug()
    local logged = {}
    local realHunt = ns.Ledger.Hunt
    ns.Ledger.Hunt = function(h) logged[#logged + 1] = h end
    W.units.player = { guid = "Player-me" }
    W.units.nameplate1 = { guid = "Player-9", name = "Bigblade Stranger" }   -- (level 60: the stub's)
    W.advance(3)
    check(next(seen) == nil, "Wyld Hunt: players not noted with no bounty about")
    W.unitNames = W.unitNames or {}
    W.unitNames.nameplate2 = "Vultros"
    W.units.nameplate2 = { guid = "Creature-462" }
    W.advance(1)
    check(mobs["Creature-462"] and seen.Bigblade and seen.Bigblade.level == 60,
        "Wyld Hunt: the bounty seen, and the player beside it noted the same second")
    W.fire("PARTY_KILL", "Player-me", "Creature-462")
    check(#logged == 1 and logged[1].n == 0 and logged[1].note:find("Bigblade (60) near", 1, true),
        "Wyld Hunt: a level 60 beside the bounty fails the kill: " .. tostring(logged[1] and logged[1].note))
    W.units.nameplate2, W.unitNames.nameplate2 = nil, nil
    W.advance(362)                                     -- (5 minutes watching, then a minute to forget)
    check(next(seen) == nil, "Wyld Hunt: players not noted again 5 minutes after the last bounty")
    W.units.player, W.units.nameplate1 = nil, nil
    ns.Ledger.Hunt = realHunt
end

-- Patrols: a session, credit, sign-ups, what's taken from whom
do
    local P = ns.Patrols
    local state = {}
    ns.listen("PATROL_STATE", function(k) state[#state + 1] = k end)
    local base = math.floor((1700000000 + W.clock) / 1800 + 1) * 1800 + 60   -- (a minute into a half hour)
    W.advance(base - (1700000000 + W.clock), 5)
    W.map, W.pos = 1440, { 0.6, 0.5 }
    local n0 = countSent("PE")
    local s = P.Start()
    W.advance(1, 0.5)
    check(s and lastSent("PE") and lastSent("PE").m:find("|live|", 1, true), "patrol: start sends live")
    W.advance(1260, 1)                       -- (21 minutes out)
    local spans = P.Spans(ns.meKey)
    check(#spans == 2 and spans[1].to - spans[1].from >= 595, "patrol: a stretch sent every 10 minutes (" .. #spans .. ")")
    check(math.abs(P.Elapsed() - 1260) <= 6, "patrol: elapsed " .. P.Elapsed())
    check(#P.OutNow() == 1 and P.OutNow()[1].who == ns.meKey, "patrol: I'm out now")
    W.map = 1439                             -- (left Ashenvale)
    W.advance(10, 1)
    check(state[#state] == "pause" and select(2, P.Elapsed()), "patrol: leaving the zone pauses it")
    local pausedAt = GetServerTime()
    W.advance(300, 1)
    check(state[#state] == "ask", "patrol: Still on patrol? after 5 minutes paused")
    W.advance(620, 1)
    check(not P.Session() and state[#state] == "end", "patrol: no answer ends it")
    local last = lastSent("PE"); last = last and last.m
    check(last and last:find("|end|", 1, true), "patrol: end sent")
    local e = P.Find(({ strsplit("|", last) })[3])
    check(e and math.abs(e.to - pausedAt) <= 6, "patrol: it ended when it paused")
    -- Credit: 21 min = the first half hour (29 min of it out) counts; the next has none.
    local cnt = P.Counts(base - 3600, base + 7200)[ns.meKey]
    check(cnt == 1, "patrol: one half hour counts (" .. tostring(cnt) .. ")")
    -- Heard from a guildie: theirs counts; one claiming someone else's doesn't.
    local id = "aa1"
    recv(("PE|1|%s|span|%d|thalanor oakheart|%d|%d|x||"):format(id, base, base, base + 960), "Thalanor-Oakheart")
    recv(("PE|1|bb2|span|%d|caelith shade|%d|%d|x||"):format(base, base, base + 960), "Thalanor-Oakheart")
    check(P.Find("aa1") and not P.Find("bb2"), "patrol: a span only from its own patroller")
    check(P.Counts(base - 3600, base + 7200)["thalanor oakheart"] == 1, "patrol: theirs counts at 16 minutes")
    recv(("PE|1|cc3|strike|%d|thalanor oakheart|||aa1|no||"):format(base), "Thalanor-Oakheart")
    check(not P.Find("cc3"), "patrol: a strike from a non-officer is dropped")
    local st = P.Strike("aa1", "test")
    check(st and P.StrikeOf("aa1") and not P.Counts(base - 3600, base + 7200)["thalanor oakheart"], "patrol: an officer's strike stops it counting")
    check(P.Find("aa1"), "patrol: a struck span is still kept")
    recv(("PE|1|dd4|add|%d|caelith shade|%d|%d|||sanalune silverwind"):format(base, base, base + 1800), "Thalanor-Oakheart")
    check(not P.Find("dd4"), "patrol: an add sent by a non-officer is dropped, whatever by= says")
    -- Sign-ups: future only, cancel keeps it on record.
    local t = GetServerTime()
    local sg, why = P.SignUp(t + 7200, t + 9000)
    check(sg and #P.MySigns() == 1, "patrol: signed up ahead " .. tostring(why))
    check(not P.SignUp(t - 7200, t - 3600), "patrol: not in the past")
    check(P.Cancel(sg.id) and #P.MySigns() == 0 and P.Find(sg.id), "patrol: cancelled, still on record")
    -- Catch-up: asked with nothing heard after; answered by whisper.
    local before = #W.sent
    recv("PEQ|1|0", "Thalanor-Oakheart")
    W.advance(5, 0.25)
    local whispers = 0
    for i = before + 1, #W.sent do if W.sent[i].m:sub(1, 3) == "PE|" and W.sent[i].ch == "WHISPER" then whispers = whispers + 1 end end
    check(whispers >= 5, "patrol: catch-up answered (" .. whispers .. ")")
    W.map, W.pos = nil, nil
end

-- Patrols, 12-29 reports (people "out" long after they ended): an end that
-- never arrives can't keep a session going on chatter; a newer session
-- ends an older one; ends go twice; the catch-up fills a whole gap.
do
    local P = ns.Patrols
    local function outKeys()
        local o = {}
        for _, s in ipairs(P.OutNow()) do o[s.who] = (o[s.who] or 0) + 1 end
        return o
    end
    local t = GetServerTime()
    recv(("PE|1|cs1|live|%d|caelith shade|%d||||"):format(t, t), "Caelith-Shade")
    check(outKeys()["caelith shade"] == 1, "patrol 12-29: a guildie's live puts them out")
    -- (their end lost; they stay online, sending other things)
    for _ = 1, 20 do W.advance(60, 5); recv("ZZ|1|chatter", "Caelith-Shade") end
    check(not outKeys()["caelith shade"], "patrol 12-29: 20 min of other messages, no patrol news: not out")
    -- (patrol news does keep them out)
    local t2 = GetServerTime()
    recv(("PE|1|cs2|live|%d|caelith shade|%d||||"):format(t2, t2), "Caelith-Shade")
    for _ = 1, 4 do W.advance(300, 5); recv("PZ|1|Astranaar", "Caelith-Shade") end
    check(outKeys()["caelith shade"] == 1, "patrol 12-29: 20 min of PZ keeps them out, once (the newer session only)")
    -- (an older session with no end, made out by a newer one)
    recv(("PE|1|cs0|live|%d|caelith shade|%d||||"):format(t - 3600, t - 3600), "Caelith-Shade")
    check(outKeys()["caelith shade"] == 1 and P.OutNow()[1].sid == "cs2", "patrol 12-29: the newest session is the one out")
    recv(("PE|1|cs3|end|%d|caelith shade||%d|cs2||"):format(GetServerTime(), GetServerTime()), "Caelith-Shade")
    check(not outKeys()["caelith shade"], "patrol 12-29: ended")

    -- My end goes now, and again 45 s later.
    W.map, W.pos = 1440, { 0.6, 0.5 }
    local s = P.Start()
    W.advance(5, 0.5)
    local n0 = 0
    local function ends()
        local n = 0
        for _, m in ipairs(W.sent) do if m.m:find("|end|", 1, true) and m.m:find(s.sid, 1, true) then n = n + 1 end end
        return n
    end
    P.End()
    check(ends() == 1, "patrol 12-29: end sent at once (" .. ends() .. ")")
    W.advance(50, 0.5)
    check(ends() == 2, "patrol 12-29: end sent again (" .. ends() .. ")")
    W.map, W.pos = nil, nil

    -- Catch-up: oldest first, a full batch asks again from its end.
    local before = #W.sent
    recv("PEQ|1|0", "Thalanor-Oakheart")
    W.advance(200, 0.25)
    local ats = {}
    for i = before + 1, #W.sent do
        local m = W.sent[i]
        if m.ch == "WHISPER" and m.m:sub(1, 3) == "PE|" then ats[#ats + 1] = tonumber(({ strsplit("|", m.m) })[5]) end
    end
    local sorted = #ats > 1
    for i = 2, #ats do if ats[i] < ats[i - 1] then sorted = false end end
    check(sorted, "patrol 12-29: catch-up sent oldest first (" .. #ats .. ")")
    local function peqs() return countSent("PEQ") end
    local q0 = peqs()
    P.AskCatchUp()
    W.advance(1, 0.25)
    check(peqs() == q0 + 1, "patrol 12-29: asked")
    for i = 1, 400 do
        W.fire("CHAT_MSG_ADDON", "MWG1", ("PE|1|cu%d|span|%d|thalanor oakheart|%d|%d|x||"):format(i, 1000 + i, 1000 + i, 1060 + i), "WHISPER", "Thalanor-Oakheart")
    end
    W.advance(160, 1)
    local last = lastSent("PEQ")
    check(peqs() == q0 + 2 and last and last.m == "PEQ|1|" .. (1400 - 60), "patrol 12-29: a full batch asks again from its end: " .. tostring(last and last.m))
    W.advance(160, 1)
    check(peqs() == q0 + 2, "patrol 12-29: a short batch doesn't ask again")
    for i = 1, 400 do ns.db.patrols["cu" .. i] = nil end
end

-- Ledger catch-up (12-29): asked from 3 days back at least (not from the
-- newest heard), and again while a batch comes full.
do
    local B = ns.Badges
    local function lastBLQ() local m = lastSent("BLQ"); return m and tonumber(({ strsplit("|", m.m) })[3]) end
    local q0 = countSent("BLQ")
    ns.Ledger.AskCatchUp()
    W.advance(1, 0.25)
    local since = lastBLQ()
    check(countSent("BLQ") == q0 + 1 and since and since <= GetServerTime() - 3 * 86400 - 60,
        "ledger 12-29: asked from 3 days back: " .. tostring(since and GetServerTime() - since))
    local top = B.FRESH_START + 90000
    for i = 1, 400 do
        local m = ("BL|1|lq%d|request|%d|%s|thalanor oakheart|sr|1||||x|"):format(i, top - 400 + i, "thalanor oakheart")
        W.fire("CHAT_MSG_ADDON", "MWG1", m, "WHISPER", "Thalanor-Oakheart")
    end
    W.advance(160, 1)
    check(countSent("BLQ") == q0 + 2 and lastBLQ() == top - 60, "ledger 12-29: a full batch asks again from its end: " .. tostring(lastBLQ()))
    W.advance(160, 1)
    check(countSent("BLQ") == q0 + 2, "ledger 12-29: a short batch doesn't ask again")
    for i = 1, 400 do ns.db.ledger["lq" .. i] = nil end
    ns.fire("LEDGER")
end

-- Makers send their own recent events again after a login (12-30): a
-- catch-up from one guildie can't bring what they never had.
do
    local me, t = ns.meKey, GetServerTime()
    local B = ns.Badges
    local L = ns.db.ledger
    local at = math.max(t - 3600, B.FRESH_START + 1)
    L.rm1 = { id = "rm1", kind = "request", at = at, by = me, who = me, badge = "sr", n = 1, note = "x" }
    L.rm2 = { id = "rm2", kind = "request", at = at, by = "thalanor oakheart", who = "thalanor oakheart", badge = "sr", n = 1, note = "x" }
    L.rm3 = { id = "rm3", kind = "request", at = t - 4 * 86400, by = me, who = me, badge = "sr", n = 1, note = "x" }
    local before = #W.sent
    ns.Ledger.ResendMine()
    W.advance(30, 0.25)
    local got = {}
    for i = before + 1, #W.sent do
        local m = W.sent[i]
        if m.ch == "GUILD" and m.m:sub(1, 3) == "BL|" then got[({ strsplit("|", m.m) })[3]] = true end
    end
    check(got.rm1 and not got.rm2 and not got.rm3, "ledger 12-30: my own of the last 3 days sent again, not others', not older")
    L.rm1, L.rm2, L.rm3 = nil, nil, nil

    local P = ns.Patrols
    local ps = ns.db.patrols
    ps.ra1 = { id = "ra1", kind = "sign", at = t - 3600, who = me, from = t + 3600, to = t + 5400 }
    ps.ra2 = { id = "ra2", kind = "cancel", at = t - 3000, who = me, ref = "ra1" }
    ps.ra3 = { id = "ra3", kind = "sign", at = t - 3600, who = "thalanor oakheart", from = t + 3600, to = t + 5400 }
    ps.ra4 = { id = "ra4", kind = "span", at = t - 3600, who = me, from = t - 4000, to = t - 3600, ref = "x" }
    ps.sh9 = { id = "sh9", kind = "sign", at = t - 3600, who = me, from = t + 3600, to = t + 5400 }
    ps.ra5 = { id = "ra5", kind = "sign", at = t - 4 * 86400, who = me, from = t + 3600, to = t + 5400 }
    before = #W.sent
    P.ResendMine()
    W.advance(30, 0.25)
    got = {}
    for i = before + 1, #W.sent do
        local m = W.sent[i]
        if m.ch == "GUILD" and m.m:sub(1, 3) == "PE|" then got[({ strsplit("|", m.m) })[3]] = true end
    end
    check(got.ra1 and got.ra2 and not got.ra3 and not got.ra4 and not got.sh9 and not got.ra5,
        "patrol 12-30: my sign-ups and cancels of the last 3 days sent again; not others', spans, the sheet's, older")
    for _, k in ipairs({ "ra1", "ra2", "ra3", "ra4", "sh9", "ra5" }) do ps[k] = nil end
end

-- The Patrols tab, the tracker, "Still on patrol?", reminders
do
    local P, PUI = ns.Patrols, ns.PatrolsUI
    do   -- an RP colour gives all three numbers (12-26: only r came back, and the Patrols page broke)
        local keep = ns.RP.Color
        ns.RP.Color = function() return 0.1, 0.2, 0.3 end
        local r, g, b = PUI.ColorOf("thalanor oakheart")
        ns.RP.Color = keep
        check(r == 0.1 and g == 0.2 and b == 0.3, "patrols: an RP colour comes back whole")
    end
    local function kindOf(d, b, who)
        for _, e in ipairs((PUI.DayBlocks(d))[b] or {}) do if e.who == who then return e.kind end end
    end
    ns.ToggleWindow(3)
    check(MoonwardensFrame.current == 3, "patrols: the tab opens (our window, in the mock)")
    -- (to the start of a half hour, then out)
    local t0 = GetServerTime()
    W.advance(P.BlockStart(P.BlockOf(t0) + 1) - t0 + 30, 5)
    W.map, W.pos = 1440, { 0.6, 0.5 }
    P.Start()
    W.advance(2, 0.5)
    local tf = PUI.Tracker.Frame()
    check(tf and tf:IsShown(), "patrols: the tracker shows while I'm out")
    local t = GetServerTime()
    local d, b = P.DayOf(t), P.BlockOf(t)
    check(kindOf(d, b, ns.meKey) == "out", "patrols: I'm 'out now' in this half hour")
    PUI.Refresh(); W.advance(0.5, 0.5)
    local top = PUI.Page().top
    check(top.button:GetText() == "End Patrol" and top.line:GetText():find("On patrol", 1, true), "patrols strip: on patrol, timer and End Patrol")
    check(PUI.Hours(3) == "1.5 h" and PUI.Hours(4) == "2 h" and PUI.Hours(0) == "0 h", "patrols strip: hours as 1.5 h")
    W.advance(1000, 2)
    check(kindOf(d, b, ns.meKey) == "out", "patrols: still out (the live row wins over counted)")
    -- Leave: paused, then the box.
    W.map = 1439
    W.advance(320, 2)
    local ask = PUI.AskFrame()
    check(ask and ask:IsShown() and ask.kind == "still", "patrols: Still on patrol? shows after 5 minutes away")
    check(top.line:GetText():find("paused", 1, true), "patrols strip: paused away from Ashenvale")
    ask.yes:GetScript("OnClick")(ask.yes)
    check(P.Session() and not P.Session().asked and not ask:IsShown(), "patrols: I'm heading back keeps it")
    W.advance(320, 2)
    check(ask:IsShown(), "patrols: asked again after another 5 minutes")
    local pausedAt = P.Session().paused
    ask.no:GetScript("OnClick")(ask.no)
    check(not P.Session(), "patrols: End Patrol ends it")
    W.advance(2, 0.5)
    check(not tf:IsShown(), "patrols: the tracker goes when the patrol ends")
    check(kindOf(d, b, ns.meKey) == "done", "patrols: the half hour I was out counts (solid)")
    -- Local time (12-27): the board in my clock; the same half hour, keyed the view's way
    do
        ns.db.patrolLocalTime = true
        PUI.TimeChanged(); W.advance(0.5, 0.5)
        local voff = PUI.ViewOffset()
        local u = os.date("!*t", t); u.isdst = os.date("*t", t).isdst
        local want = t - os.time(u)
        check(voff == want and voff ~= P.Offset(), "local time: the view's offset is my clock's (" .. tostring(voff) .. " vs realm " .. tostring(P.Offset()) .. ")")
        check(kindOf(P.DayOf(t, voff), P.BlockOf(t, voff), ns.meKey) == "done", "local time: my half hour still counts, in my day's rows")
        check(PUI.Page().clock:GetText():find("^your time"), "local time: the clock says your time")
        PUI.Page().clockButton:GetScript("OnClick")(PUI.Page().clockButton)
        W.advance(0.5, 0.5)
        check(ns.db.patrolLocalTime == false and PUI.ViewOffset() == P.Offset() and PUI.Page().clock:GetText():find("^server time"), "local time: clicking the clock goes back to server time")
    end
    PUI.Refresh(); W.advance(0.5, 0.5)
    check(top.button:GetText() == "Start Patrol" and top.weekLine:GetText():find("you |cffffd100", 1, true), "patrols strip: Start Patrol again; the week in hours (" .. tostring(top.weekLine:GetText()) .. ")")
    local last = P.Events()[#P.Events()]
    check(last.kind == "end" and last.to == pausedAt, "patrols: ended when I left")
    -- A sign-up ahead: dashed; the chat line 10 minutes before; the box at the start.
    t = GetServerTime()
    local nb = P.BlockOf(t) + 2
    local sg = P.SignUp(P.BlockStart(nb), P.BlockStart(nb + 1))
    check(sg and kindOf(P.DayOf(sg.from), nb, ns.meKey) == "plan", "patrols: a sign-up shows dashed (plan)")
    local from = #W.prints
    W.advance(sg.from - GetServerTime() - 590, 5)
    check(table.concat(W.prints, "\n", from + 1):find("your patrol starts at", 1, true), "patrols: a chat line 10 minutes before")
    W.advance(610, 5)
    check(ask:IsShown() and ask.kind == "remind", "patrols: the reminder box at the start")
    ask.no:GetScript("OnClick")(ask.no)
    W.advance(1900, 10)
    check(kindOf(P.DayOf(sg.from), nb, ns.meKey) == "noshow", "patrols: signed up and never came (faded)")
    -- An alt on this account doesn't take over the main's patrol.
    W.map = 1440
    P.Start()
    local main = ns.meKey
    ns.meKey = "someone else"
    check(P.Session() == nil, "patrols: the session is per character")
    ns.meKey = main
    P.End()
    W.map, W.pos = nil, nil
    W.advance(1, 0.5)
end

-- Auto-join: one patrol group
do
    local P = ns.Patrols
    W.map, W.pos = 1440, { 0.6, 0.5 }
    W.group, W.leader, W.raid = {}, false, false
    ns.db.patrolAutoJoin = true
    P.Start()
    local mySince = P.Session().since
    W.advance(2, 0.5)
    check(lastSent("PJ") and lastSent("PJ").m:find("|0$"), "auto-join: start sends PJ (not grouped)")
    local function live(id, who, sender, since)
        recv(("PE|1|%s|live|%d|%s|%d||||"):format(id, since, who, since), sender)
    end
    -- Thalanor starts after me; nobody's grouped: I'm first out, so I invite.
    local n = #W.invites
    live("lv1", "thalanor oakheart", "Thalanor-Oakheart", mySince + 60)
    recv("PJ|1|lv1|0", "Thalanor-Oakheart")
    W.advance(4, 0.5)
    check(#W.invites == n + 1 and W.invites[#W.invites] == "Thalanor-Oakheart", "auto-join: the first one out invites")
    recv("PJ|1|lv1|0", "Thalanor-Oakheart")
    W.advance(4, 0.5)
    check(#W.invites == n + 1, "auto-join: one invite per patrol")
    -- Caelith's been out longer (and wants in): she leads, not me.
    live("lv2", "caelith shade", "Caelith-Shade", mySince - 600)
    recv("PJ|1|lv2|0", "Caelith-Shade")
    live("lv3", "velanya dawnleaf", "Velanya-Dawnleaf", mySince + 120)
    recv("PJ|1|lv3|0", "Velanya-Dawnleaf")
    W.advance(4, 0.5)
    check(not P.ShouldInvite("velanya dawnleaf"), "auto-join: the earliest out leads, not me")
    -- In a group: the leader invites; anyone else doesn't.
    W.group = { "caelith shade" }
    check(not P.ShouldInvite("velanya dawnleaf"), "auto-join: grouped, not leader: no invite")
    W.leader = true
    check(P.ShouldInvite("velanya dawnleaf"), "auto-join: grouped and leading: invite")
    check(not P.ShouldInvite("caelith shade"), "auto-join: not someone already in the group")
    -- Accepting: from someone on patrol, while I'm on patrol with the box ticked.
    local a = W.accepted
    W.fire("PARTY_INVITE_REQUEST", "Thalanor-Oakheart")
    check(W.accepted == a + 1, "auto-join: an invite from a patroller is accepted")
    W.fire("PARTY_INVITE_REQUEST", "Nobody-Here")
    check(W.accepted == a + 1, "auto-join: not from someone who isn't on patrol")
    ns.db.patrolAutoJoin = false
    W.fire("PARTY_INVITE_REQUEST", "Thalanor-Oakheart")
    check(W.accepted == a + 1 and not P.ShouldInvite("velanya dawnleaf"), "auto-join: box off, nothing automatic")
    ns.db.patrolAutoJoin = true
    P.End()
    W.group, W.leader = {}, false
    W.map, W.pos = nil, nil
    W.advance(1, 0.5)
end

-- Patrol badges count from the record
do
    local P, B = ns.Patrols, ns.Badges
    local mine = P.BadgeCounts(ns.meKey)
    local total = mine and mine.total or 0
    check(total >= 2, "patrol badges: my half hours counted (" .. total .. ")")
    local r = B.Mine()
    check(r.badges.pt1.value == math.min(total, 5), "patrol badges: lifetime progress is my half hours (" .. tostring(r.badges.pt1.value) .. ")")
    check(B.Get("pt1").cat == "kalimdor" and B.Get("pw1").cat == "kalimdor", "patrol badges: on Kalimdor Defense")
    local ok = ns.Ledger.Request("pt1", GetServerTime() - 600)
    check(not ok, "patrol badges: no more reporting a patrol")
    -- Thalanor's, heard: on his badges too (a struck one not).
    local rt = B.Of("thalanor oakheart")
    local his = P.BadgeCounts("thalanor oakheart")
    check(rt.badges.pt1.value >= (his and his.total or 0), "patrol badges: a guildie's from the record too")
end

-- Patrol mode: sightings, hotspots, quests, the world map
do
    local PM = ns.PatrolMode
    local HD = ns.HotspotData
    W.map, W.subzone, W.instance, W.pos = 1440, "", false, { 0.61, 0.50 }   -- at Raynewood Retreat
    check(ns.db.patrolMode == false and ns.db.shareSightings == true, "patrol mode off, sharing on by default")
    W.unitNames = W.unitNames or {}
    W.unitNames.nameplate7 = "Grukk"; W.players.nameplate7 = { faction = "Horde", class = "WARRIOR", level = 30 }
    W.unitNames.nameplate8 = "Elwyn"; W.players.nameplate8 = { faction = "Alliance", class = "MAGE", level = 40 }
    local nS = countSent("S")
    W.fire("NAME_PLATE_UNIT_ADDED", "nameplate7")
    W.fire("NAME_PLATE_UNIT_ADDED", "nameplate8")
    local seenT = PM.Debug()
    check(seenT["grukk"] and seenT["grukk"].cls == "WARRIOR" and seenT["grukk"].level == 30 and not seenT["elwyn"],
        "sightings: Horde nameplate recorded, Alliance not")
    W.advance(3)
    check(countSent("S") == nS + 1 and lastSent("S").m:find("|1440|0.6100|0.5000|Grukk:WARRIOR:30", 1, true),
        "sightings: sent: " .. tostring(lastSent("S") and lastSent("S").m))
    W.fire("NAME_PLATE_UNIT_ADDED", "nameplate7"); W.advance(3)
    check(countSent("S") == nS + 1, "sightings: same player not sent again within a minute")
    W.map = 1439
    W.unitNames.nameplate9 = "Zug"; W.players.nameplate9 = { faction = "Horde", class = "ROGUE", level = 25 }
    W.fire("NAME_PLATE_UNIT_ADDED", "nameplate9"); W.advance(3)
    check(not PM.Debug()["zug"], "sightings: not recorded outside Ashenvale")
    W.map = 1440
    recv("S|1|1440|0.2670|0.3670|Mok-Ironhide:SHAMAN:28,Bad", "Thalanor-Oakheart")
    local mok = PM.Debug()["mok ironhide"]
    check(mok and mok.by == "thalanor oakheart" and mok.cls == "SHAMAN" and mok.name == "Mok Ironhide", "sightings: a guildie's stored")
    recv("S|1|1440|0.5|0.5|Sanalune-Silverwind:DRUID:60,Caelith-Shade:ROGUE:33", "Thalanor-Oakheart")
    check(not PM.Debug()["caelith shade"] and not PM.Debug()["sanalune silverwind"], "sightings: guildies never stored")
    W.unitNames.nameplate5 = "Mok Ironhide"; W.players.nameplate5 = { faction = "Horde", class = "SHAMAN", level = 28 }
    nS = countSent("S")
    W.fire("NAME_PLATE_UNIT_ADDED", "nameplate5"); W.advance(3)
    check(countSent("S") == nS, "sightings: just reported by a guildie, not sent again")
    check(PM.Debug()["mok ironhide"].by == ns.meKey, "sightings: my newer one replaces the guildie's")
    recv("S|1|1440|0.2670|0.3670|Mok-Ironhide:SHAMAN:28", "Thalanor-Oakheart")   -- (back near Maestra's Post)
    for i = 1, 20 do
        local tok = "nameplate" .. (20 + i)
        W.unitNames[tok] = "Longname" .. i .. " Surnamebloodfist"
        W.players[tok] = { faction = "Horde", class = "WARLOCK", level = 60 }
        W.fire("NAME_PLATE_UNIT_ADDED", tok)
    end
    nS = countSent("S")
    W.advance(4)
    check(countSent("S") >= nS + 2, "sightings: twenty split over several messages")
    local okLen = true
    for _, m in ipairs(W.sent) do if m.m and m.m:sub(1, 2) == "S|" and #m.m > 254 then okLen = false end end
    check(okLen, "sightings: every message under 255 bytes")

    -- A chase: a target held (no new event) still moves the sighting, and
    -- it's sent again once they're well away
    W.unitNames.target = "Fenrok Gorehowl"; W.players.target = { faction = "Horde", class = "DRUID", level = 60 }
    local keepPos = W.pos
    W.pos = { 0.40, 0.40 }
    W.fire("PLAYER_TARGET_CHANGED"); W.advance(3)
    local fen = PM.Debug()["fenrok gorehowl"]
    check(fen and math.abs(fen.x - 0.40) < 1e-6, "chase: first seen where I was")
    local nF = countSent("S")
    W.pos = { 0.40, 0.43 }                 -- (about 100 yd on, target still held)
    W.advance(16)
    fen = PM.Debug()["fenrok gorehowl"]
    check(math.abs(fen.y - 0.43) < 1e-6, "chase: the sighting follows me while I keep him targeted")
    check(countSent("S") > nF, "chase: sent again once he's well away (not after a minute)")
    nF = countSent("S")
    W.advance(12)
    check(countSent("S") == nF, "chase: not sent again while he stays put")
    W.unitNames.target, W.players.target = nil, nil
    PM.Debug()["fenrok gorehowl"] = nil
    W.pos = keepPos

    -- Dead (12-26): a target I kill is sent dead, stays where it fell, gets its own skull spot
    W.unitNames.target = "Brakk Skullsplit"; W.players.target = { faction = "Horde", class = "ROGUE", level = 60 }
    W.pos = { 0.30, 0.30 }
    W.fire("PLAYER_TARGET_CHANGED"); W.advance(3)
    local nD = countSent("S")
    W.players.target.dead = true
    W.advance(6)
    local br = PM.Debug()["brakk skullsplit"]
    check(br and br.dead and countSent("S") == nD + 1 and lastSent("S").m:find("Brakk-Skullsplit:ROGUE:60:D", 1, true),
        "dead: my dead target is sent at once, marked D (" .. tostring(lastSent("S") and lastSent("S").m) .. ")")
    W.pos = { 0.30, 0.34 }; W.advance(6)
    check(math.abs(PM.Debug()["brakk skullsplit"].y - 0.30) < 1e-6 and countSent("S") == nD + 1, "dead: the corpse stays where it fell")
    local dg
    for _, g in ipairs(PM.Groups()) do if g.dead then dg = g end end
    check(dg and #dg.list == 1 and not dg.trail, "dead: a spot of its own, no trail")
    W.unitNames.target, W.players.target = nil, nil
    PM.Debug()["brakk skullsplit"] = nil
    recv("S|1|1440|0.3000|0.3000|Vrog-Ashmane:TAUREN:55:D", "Thalanor-Oakheart")
    check(PM.Debug()["vrog ashmane"] and PM.Debug()["vrog ashmane"].dead, "dead: a guildie's D stored dead")
    recv("S|1|1440|0.3100|0.3000|Vrog-Ashmane:TAUREN:55", "Thalanor-Oakheart")
    check(not PM.Debug()["vrog ashmane"].dead, "dead: seen alive again, alive")
    PM.Debug()["vrog ashmane"] = nil
    W.pos = keepPos

    -- Grouped: one pin per spot
    local groups = PM.Groups()
    table.sort(groups, function(a, b) return #a.list > #b.list end)
    check(#groups == 2 and #groups[1].list == 21 and #groups[2].list == 1, "sightings: grouped into 2 spots ("
        .. #groups .. ", " .. (groups[1] and #groups[1].list or 0) .. ")")

    -- Baked data
    check(#HD.spots == 5 and #HD.quests == 5, "hotspots: 5 areas, 5 quests")
    local okPoly = true
    for _, s in ipairs(HD.spots) do
        if #s.area < 6 or #s.area % 2 ~= 0 then okPoly = false end
        for _, v in ipairs(s.area) do if v <= 0 or v >= 1 then okPoly = false end end
    end
    check(okPoly, "hotspots: polygons are inside the map")
    local byId = {}
    for _, s in ipairs(HD.spots) do byId[s.id] = s end
    check(PM.SpotAt(1440, 0.61, 0.50) == byId.raynewood, "hotspots: Raynewood holds 61,50")
    check(PM.Inside(byId.zoram.area, 0.119, 0.345), "hotspots: Zoram Strand includes Zoram'gar Outpost")
    check(PM.Inside(byId.splintertree.area, 0.735, 0.61) and not PM.Inside(byId.outrunners.area, 0.735, 0.61),
        "hotspots: Splintertree Post is its own area")
    check(PM.SpotAt(1439, 0.61, 0.50) == nil and PM.SpotAt(1440, 0.45, 0.30) == nil, "hotspots: none off the areas")
    local lo, hi = PM.Span({ 0.1, 0.1, 0.3, 0.1, 0.3, 0.3, 0.1, 0.3 }, 0.2)
    check(math.abs(lo - 0.1) < 1e-9 and math.abs(hi - 0.3) < 1e-9, "hotspots: fill span of a square")

    -- The world map: off, then on
    WorldMapFrame:Hide(); W.shownMap = 1440; WorldMapFrame:Show()
    W.advance(0.3)
    local _, PW = PM.Debug()
    local function shown(list) local n = 0; for _, f in ipairs(list) do if f:IsShown() and f.item then n = n + 1 end end return n end
    check(shown(PW.marks) == 0 and shown(PW.pins) == 0, "patrol mode off: nothing drawn")
    local btn
    for _, f in ipairs(W.frames) do if f._kind == "Button" and f.label and f.icon and f._scripts.OnClick and f.label._text and f.label._text:find("Patrol mode") then btn = f end end
    check(btn and btn:IsShown() and btn.label._text == "Patrol mode", "patrol mode: button on the Ashenvale map")
    btn._scripts.OnClick(btn)
    check(ns.db.patrolMode == true and btn.label._text == "Patrol mode: on", "patrol mode: button turns it on")
    W.advance(0.3)
    check(shown(PW.marks) == 5 and shown(PW.quests) == 5 and shown(PW.pins) == 2,
        "patrol mode on: 5 hotspots, 5 quests, 2 sighting pins: " .. shown(PW.marks) .. "/" .. shown(PW.quests) .. "/" .. shown(PW.pins))
    local big
    for _, f in ipairs(PW.pins) do if f.item and #f.item.list == 21 then big = f end end
    check(big and big.count._text == 21 and (big._alpha or 1) > 0.9, "sighting pin: count shown, fresh is opaque")

    -- Hover a hotspot: tooltip, red marker, area drawn
    local rmark
    for _, f in ipairs(PW.marks) do if f.item == byId.raynewood then rmark = f end end
    GameTooltip:Hide()
    W.cursor = { rmark._cx, rmark._cy }
    W.advance(0.1)
    local tip = table.concat(GameTooltip.lines, "\n")
    check(GameTooltip:GetOwner() == rmark and tip:find("Raynewood Retreat", 1, true) and tip:find("Keeper Ordanus, Laughing Sister", 1, true)
        and tip:find("! Ordanus", 1, true) and tip:find("Longname1 Surnamebloodfist", 1, true) and tip:find("+15", 1, true), "hotspot hover: tooltip: " .. tip)
    check(rmark.tex._tex:find("hotspot_hot", 1, true), "hotspot hover: marker turns red")
    local area = PW.areas.raynewood
    check(area and area.frame:IsShown() and #area.lines == #byId.raynewood.area / 2 and area.lines[1]._start,
        "hotspot hover: area outlined")
    local strips = 0
    for _, t in ipairs(area.strips) do if t:IsShown() then strips = strips + 1 end end
    check(strips >= 35, "hotspot hover: area washed (" .. strips .. " strips)")
    -- a quest marker
    local qmark
    for _, f in ipairs(PW.quests) do if f.item.name == "Vorsha the Lasher" then qmark = f end end
    W.cursor = { qmark._cx, qmark._cy }
    W.advance(0.1)
    tip = table.concat(GameTooltip.lines, "\n")
    check(tip:find("! Vorsha the Lasher", 1, true) and tip:find("Keep Muglash safe", 1, true), "quest hover: game text: " .. tip)
    check(not area.frame:IsShown() and not rmark.tex._tex:find("hotspot_hot", 1, true), "quest hover: hotspot area gone")
    -- a sighting pin
    local mpin
    for _, f in ipairs(PW.pins) do if f.item and #f.item.list == 1 then mpin = f end end
    W.cursor = { mpin._cx, mpin._cy }
    W.advance(0.1)
    tip = table.concat(GameTooltip.lines, "\n")
    check(tip:find("Mok Ironhide", 1, true) and tip:find("Shaman", 1, true), "sighting hover: names: " .. tip)
    W.cursor = { 0, 0 }
    W.advance(0.1)
    check(not GameTooltip:IsShown(), "patrol mode: tooltip goes when the cursor leaves")

    -- Pins: one player = class icon, a group = count, no icon
    check(mpin.icon:IsShown() and mpin.icon._tc and math.abs(mpin.icon._tc[1] - 0.265) < 0.01 and mpin.count._text == "",
        "sighting pin: one player shows the class icon")
    check(not big.icon:IsShown() and big.count._text == 21, "sighting pin: a group shows the count, no icon")
    recv("S|1|1440|0.8000|0.8000|Vrog-Ashmane:TAUREN:55:D", "Thalanor-Oakheart")
    W.advance(1, 0.25)
    local dpin
    for _, f in ipairs(PW.pins) do if f:IsShown() and f.item and f.item.dead then dpin = f end end
    check(dpin and dpin.icon:IsShown() and dpin.icon._tex and dpin.icon._tex:find("RaidTargetingIcon_8", 1, true), "sighting pin: a dead one shows a skull")
    PM.Debug()["vrog ashmane"] = nil
    W.advance(1, 0.25)
    check(big.icon._tex == nil or not big.icon._tex:find("RaidTargeting", 1, true), "sighting pin: live pins keep the class texture")

    -- Trails: a guildie follows Drog south; a line through where he was, arrow past the pin
    local function shownLines() local n = 0; for _, sg in ipairs(PW.lines) do if sg.ln:IsShown() then n = n + 1 end end return n end
    local function shownArrows() local n, a1 = 0; for _, a in ipairs(PW.arrows) do if a:IsShown() then n = n + 1; a1 = a1 or a end end return n, a1 end
    check(shownLines() == 0 and shownArrows() == 0, "trails: none while nobody has moved")
    check(#PM.Debug()["mok ironhide"].trail == 1, "trails: a jump across the zone (two far-apart reports) starts over")
    for i, y in ipairs({ 0.70, 0.72, 0.74 }) do
        recv(("S|1|1440|0.7000|%.4f|Drog-Skullcrusher:WARRIOR:30"):format(y), "Thalanor-Oakheart")
        W.advance(12)
    end
    W.advance(0.3)
    local drog = PM.Debug()["drog skullcrusher"]
    check(drog and #drog.trail == 3, "trails: a point per move (" .. (drog and #drog.trail or 0) .. ")")
    local na, a1 = shownArrows()
    check(shownLines() == 2 and na == 1, "trails: 2 segments and an arrow (" .. shownLines() .. ", " .. na .. ")")
    check(a1 and a1._rot and math.abs(a1._rot + math.pi / 2) < 0.01, "trails: the arrow points south (" .. tostring(a1 and a1._rot) .. ")")
    check(PW.lines[1].ln._alpha < PW.lines[2].ln._alpha, "trails: older segments fainter")
    -- two guildies watching from 30 yd apart don't zigzag it
    local r = { key = "z", map = 1440 }
    for i = 1, 6 do PM.AddPoint(r, 1440, 0.5 + (i % 2) * 0.005, 0.5, 1000 + i) end
    check(#r.trail == 2, "trails: two watchers 30 yd apart give 2 points, not a zigzag (" .. #r.trail .. ")")
    for i = 1, 12 do PM.AddPoint(r, 1440, 0.1, 0.1 + i * 0.01, 1000 + i) end
    check(#r.trail == 8, "trails: at most 8 points")
    PM.AddPoint(r, 1440, 0.9, 0.9, 1000 + 400)
    check(#r.trail == 1, "trails: points older than 5 min dropped")
    -- lots of Horde: at most 6 trails
    for k = 1, 9 do
        for i = 0, 2 do recv(("S|1|1440|%.4f|%.4f|Runner%d-Gor:ROGUE:30"):format(0.1 + k * 0.07, 0.2 + i * 0.01, k), "Thalanor-Oakheart") end
    end
    W.advance(0.3)
    check(select(1, shownArrows()) == 6, "trails: at most 6 drawn with lots of Horde (" .. shownArrows() .. ")")
    PM.PlaceWorld(800, 533)
    check(PW.lines[1].ln._start ~= nil, "trails: re-placed after a zoom")

    -- Another map: no button, nothing drawn
    W.shownMap = 1439
    W.advance(0.3)
    check(not btn:IsShown() and shown(PW.marks) == 0, "patrol mode: only on the Ashenvale map")
    W.shownMap = 1440
    W.advance(0.3)
    -- Sightings fade, then go at 15 min
    W.advance(600, 30)
    check(big:IsShown() and big._alpha < 0.6, "sighting pin: fades with age (" .. tostring(big._alpha) .. ")")
    check(shownLines() == 0 and shownArrows() == 0, "trails: gone after 5 min, pins stay")
    W.advance(330, 30)
    check(shown(PW.pins) == 0, "sighting pins: gone after 15 min")
    check(#PM.Recent() > 0, "sightings: still kept after 15 min")
    SlashCmdList.MOONWARDENS("patrol mode")
    check(ns.db.patrolMode == false, "/mw patrol mode toggles it")
    W.advance(0.3)
    check(shown(PW.marks) == 0, "patrol mode off again: hotspots gone")
    WorldMapFrame:Hide()
    W.map, W.pos = nil, nil
end

-- The sheet's sign-ups (ScheduleImport.lua)
do
    local P = ns.Patrols
    check(type(ns.SCHEDULE_IMPORT) == "table" and ns.SCHEDULE_IMPORT_AT, "schedule import file loads")
    local keep = ns.SCHEDULE_IMPORT
    local t0 = GetServerTime()
    local h = 3600
    ns.SCHEDULE_IMPORT = {
        { "Thalanor Oakheart", t0 + 2 * h, t0 + 4 * h },     -- full name
        { "caelith", t0 + 5 * h, t0 + 6 * h },               -- first name only
        { "Velanya Dawnlef", t0 + 7 * h, t0 + 8 * h },       -- one letter off
        { "Nobody Here", t0 + 2 * h, t0 + 3 * h },           -- not a guildie
        { "Thalanor Oakheart", t0 - 3 * h, t0 - 2 * h },     -- over: skipped
    }
    local n = P.ImportSheet()
    check(n == 3, "sheet: 3 sign-ups added, got " .. n)
    local signs = P.Signs(t0, t0 + 9 * h)
    local by = {}
    for _, e in ipairs(signs) do by[e.who] = e end
    check(by["thalanor oakheart"] and by["caelith shade"] and by["velanya dawnleaf"], "sheet: names matched (full, first, near)")
    check(#P.Unmatched() == 1 and P.Unmatched()[1] == "Nobody Here", "sheet: the unmatched name listed")
    check(P.ImportSheet() == 0 and #P.Signs(t0, t0 + 9 * h) == #signs, "sheet: a second import adds nothing")
    check(by["thalanor oakheart"].id:match("^sh%x+$") and #by["thalanor oakheart"].id <= 24, "sheet: a fixed id")
    ns.SCHEDULE_IMPORT = keep
end

-- Battlegrounds: the guild window is left to the game (its member details
-- are secret there); opening our pages says so, each time.
do
    check(not ns.InBattleground(), "not in a battleground out in the world")
    W.instance, W.instanceKind = true, "party"
    check(not ns.InBattleground(), "a dungeon isn't a battleground")
    W.instanceKind = "pvp"
    check(ns.InBattleground(), "Alterac Valley is")
    local n0 = #W.prints
    check(ns.GuildTabs.Toggle(5) == true and ns.GuildTabs.Toggle(5) == true and #W.prints == n0 + 2
        and W.prints[#W.prints]:find("off in battlegrounds", 1, true), "in a battleground: the note, every time")
    W.instance, W.instanceKind = false, nil
    check(not ns.InBattleground(), "out again")
end

-- Locations are only for characters in the Moonwardens: another guild (or an
-- alt logging in after a Moonwarden) sends, takes in and shows none.
do
    W.advance(2)
    recv("P|1|1440|0.5000|0.5000|0|0|60", "Thalanor-Oakheart")
    check(ns.InMoonwardens() and P.All()["thalanor oakheart"] ~= nil, "in the Moonwardens: a guildie's dot")
    W.guildName = "Some Other Guild"
    W.advance(1.5)
    check(not ns.InMoonwardens(), "another guild isn't the Moonwardens")
    check(next(P.All()) == nil and P.Get("thalanor oakheart") == nil, "another guild: no dots, even ones kept from before")
    local sentP = countSent("P")
    W.advance(20)
    check(countSent("P") == sentP, "another guild: my position isn't sent")
    local sentS, sentPZ = countSent("S"), countSent("PZ")
    ns.Comm.Send({ "S", ns.Comm.PROTO, 1440, "0.5", "0.5", "Mok-Ironhide:SHAMAN:28" }, "GUILD")
    ns.Comm.Send({ "PZ", ns.Comm.PROTO, "Astranaar" }, "GUILD")
    W.advance(2)
    check(countSent("S") == sentS and countSent("PZ") == sentPZ, "another guild: no sightings or patrol whereabouts go out")
    local at = ns.Alert.Now()
    recv(("AE|1|mwtest1|raise|%d|thalanor oakheart||1|0|1440|0.5|0.5|Astranaar|help"):format(at), "Thalanor-Oakheart")
    check(ns.Alert.Find("mwtest1") == nil, "another guild: an alert isn't taken in")
    check(#ns.Alert.Calls() == 0, "another guild: no calls shown, even ones kept from before")
    local ok, why = ns.Alert.Raise(1, 0, "help")
    check(ok == nil and why and why:find("only for characters in the Moonwardens", 1, true), "another guild: raising a call says why")
    W.guildName = nil
    W.advance(1.5)
    recv("P|1|1440|0.5000|0.5000|0|0|60", "Thalanor-Oakheart")
    check(P.All()["thalanor oakheart"] ~= nil, "back in the Moonwardens: dots again")
end

-- Seasonal: the last category, two badges officers grant by hand.
do
    local B = ns.Badges
    local pages = B.Pages()
    check(pages[#pages].id == "seasonal" and pages[#pages].name == "Seasonal", "Seasonal is the last badge category")
    check(pages[#pages - 1].id == "wyldhunt" and not B.IsPage("patrols"), "no Patrols category: The Wyld Hunt, then Seasonal")
    local pids = {}
    for _, b in ipairs(B.InCategory("kalimdor")) do pids[b.id] = true end
    check(pids.pw1 and pids.pt1, "Kalimdor Defense lists Sentinel's Watch and Owl's Vigilance")
    local ids = {}
    for _, b in ipairs(B.InCategory("seasonal")) do ids[#ids + 1] = b.id end
    check(#ids == 2 and ids[1] == "thyssmas2026" and ids[2] == "thyssmasspirit", "Seasonal: Merry Thyssmas 2026, then Spirit of Thyssmas")
    local xm, sp = B.Get("thyssmas2026"), B.Get("thyssmasspirit")
    check(xm.name == "Merry Thyssmas 2026" and xm.desc == "Hoe, hoe, hoe! Merry Thyssmas!\n ~ Thyssa Claus"
        and xm.icon[1] == "inv_holiday_christmas_present_02" and xm.kind == "granted", "Merry Thyssmas 2026: granted, its words and icon")
    check(sp.name == "Spirit of Thyssmas" and sp.desc == "Bringer of Thyssmas cheer!"
        and sp.icon[1] == "inv_ability_druid_convokethespirits" and sp.kind == "granted", "Spirit of Thyssmas: granted, its words and icon")
    check(B.Of(ns.meKey).badges.thyssmas2026.times == 0, "Merry Thyssmas 2026: not earned until granted")
    local ok, why = ns.Ledger.Award(ns.meKey, "thyssmas2026", 0, "test")
    check(ok ~= nil, "an officer can grant Merry Thyssmas 2026: " .. tostring(why))
    check(B.Of(ns.meKey).badges.thyssmas2026.times == 1 and B.Of(ns.meKey).badges.thyssmasspirit.times == 0,
        "an officer grants Merry Thyssmas 2026: earned, Spirit of Thyssmas not")
end

local errs = {}
for _, line in ipairs(W.prints) do if line:find("error", 1, true) and not line:find("/mw errors", 1, true) then errs[#errs + 1] = line end end
check(#errs == 0, "no errors printed by the addon:\n  " .. table.concat(errs, "\n  "))
do   -- a patrols message takes the legend's line for a few seconds (12-26: they overlapped)
    local PUI = ns.PatrolsUI
    local pg = select(1, PUI.Page and PUI.Page())
    if pg and pg.legend then
        PUI.Say("Signed up for 1:30 PM - 2:00 PM.")
        check(not pg.legend:IsShown() and pg.msg:GetText() ~= "", "patrols message: legend hidden while it shows")
        W.advance(7)
        check(pg.legend:IsShown() and pg.msg:GetText() == "", "patrols message: legend back after")
    end
end
check(next(ns.errorLog) == nil, "/mw errors: nothing caught")
do
    ns.guard(function() error("boom") end, "test err")()
    ns.guard(function() error("boom2") end, "test err")()
    local np = #W.prints
    SlashCmdList.MOONWARDENS("errors")
    local out = table.concat(W.prints, "\n", np + 1)
    check(ns.errorLog["test err"].n == 2 and out:find("test err (x2", 1, true) and out:find("boom2", 1, true), "/mw errors lists caught errors: " .. out)
end

print(("%d passed, %d failed"):format(passes, fails))
if fails == 0 then print("ALL PASS") else os.exit(1) end
