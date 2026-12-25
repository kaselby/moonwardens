# Bakes the patrol-mode hotspot areas (Ashenvale) into Moonwardens/HotspotData.lua.
# Areas are convex hulls of NPC spawns from Questie's Classic DB, padded by
# PAD yards. Needs the DB files (not in the repo):
#   curl -L -o /tmp/qnpc.lua https://raw.githubusercontent.com/Questie/QuestieDB/master/data/Classic/classicNpcDB.lua
#   curl -L -o /tmp/qquest.lua https://raw.githubusercontent.com/Questie/QuestieDB/master/data/Classic/classicQuestDB.lua
# Run: python3 tools_make_hotspots.py
import re, math, os

ZONE = 331                       # Questie's Ashenvale
W, H = 5766.0, 3843.0            # Ashenvale size in yards (x, y), for padding
PAD = 70                         # yards around the outermost spawns
OUT = os.path.join(os.path.dirname(__file__), "Moonwardens", "HotspotData.lua")

npc = {}
for line in open("/tmp/qnpc.lua", encoding="utf-8"):
    m = re.match(r"\[(\d+)\] = \{'((?:[^'\\]|\\.)*)'", line)
    if m: npc[int(m.group(1))] = (m.group(2).replace("\\'", "'"), line)

quest = {}
for line in open("/tmp/qquest.lua", encoding="utf-8"):
    m = re.match(r'\[(\d+)\] = \{"((?:[^"\\]|\\.)*)"', line)
    if m: quest[int(m.group(1))] = line

def balanced(s, i):
    """s[i] == '{': the substring up to its matching '}'."""
    d = 0
    for j in range(i, len(s)):
        if s[j] == "{": d += 1
        elif s[j] == "}":
            d -= 1
            if d == 0: return s[i:j + 1]
    raise ValueError("unbalanced")

def spawns(nid, waypoints=False):
    name, line = npc[nid]
    tag = "[%d]={" % ZONE
    a = line.index(tag) + len(tag) - 1
    pts = [(float(x), float(y)) for x, y in re.findall(r"\{([\d.]+),([\d.]+)\}", balanced(line, a))]
    if waypoints:
        b = line.find(tag, a + 1)          # the waypoints table comes after the spawns
        if b > 0:
            seg = balanced(line, b + len(tag) - 1)
            pts += [(float(x), float(y)) for x, y in re.findall(r"\{([\d.]+),([\d.]+)\}", seg)]
    return name, pts

def near(pts, cx, cy, r):
    return [p for p in pts if math.hypot(p[0] - cx, p[1] - cy) <= r]

def hull(P):
    P = sorted(set(P))
    if len(P) < 3: return P
    def cr(o, a, b): return (a[0] - o[0]) * (b[1] - o[1]) - (a[1] - o[1]) * (b[0] - o[0])
    lo, up = [], []
    for p in P:
        while len(lo) >= 2 and cr(lo[-2], lo[-1], p) <= 0: lo.pop()
        lo.append(p)
    for p in reversed(P):
        while len(up) >= 2 and cr(up[-2], up[-1], p) <= 0: up.pop()
        up.append(p)
    return lo[:-1] + up[:-1]

def padded(P):
    # Minkowski sum with a circle of PAD yards (12 points), in yard space.
    ring = []
    for x, y in P:
        X, Y = x / 100 * W, y / 100 * H
        for k in range(12):
            t = k * math.pi / 6
            ring.append(((X + PAD * math.cos(t)) / W * 100, (Y + PAD * math.sin(t)) / H * 100))
    h = hull(ring)
    # drop near-duplicate corners (under 15 yards apart) to keep the polygon small
    out = []
    for p in h:
        if out and math.hypot((p[0] - out[-1][0]) / 100 * W, (p[1] - out[-1][1]) / 100 * H) < 15: continue
        out.append(p)
    return out

def group(*ids, waypoints=()):
    names, pts = [], []
    for i in ids:
        n, p = spawns(i, i in waypoints)
        names.append(n); pts += p
    return names, pts

# --- the areas --------------------------------------------------------------
spots = []
# Raynewood Retreat: Keeper Ordanus and the Laughing Sisters.
n, p = group(4273, 4054)
spots.append(("raynewood", "Raynewood Retreat", (63.6, 49.0), n, p))
# Silverwing Outpost: its Sentinels and Warriors.
n, p = group(12896, 12897)
spots.append(("silverwing", "Silverwing Outpost", (65.0, 72.0), n, p))
# Splintertree Post: its guards (the ones at the post, not the southern camp) and its quest givers.
n, p = group(12903, 12696, 12737, 12877)
p = near(p, 73.5, 61.0, 5)
spots.append(("splintertree", "Splintertree Post", (79.4, 58.2), ["Splintertree Guard"], p))
# South of Splintertree: Ashenvale Outrunners and Sharptalon's route.
n, p = group(12856, 12676, waypoints=(12676,))
spots.append(("outrunners", None, (77.6, 67.0), n, p))
# Zoram Strand: the Wrathtail naga coast, Vorsha's brazier (9.6, 27.7: escort
# waypoint, AzerothCore) and Zoram'gar Outpost (its NPCs within 2.5 of 11.9, 34.5).
n, p = group(3711, 3712, 3713, 3715, 3717, 3944)
outpost = []
for nid, (nm, line) in npc.items():
    if "[%d]={" % ZONE not in line or '"H"' not in line: continue
    try: _, q = spawns(nid)
    except ValueError: continue
    outpost += near(q, 11.9, 34.5, 2.5)
p = p + [(9.6, 27.7)] + outpost
spots.append(("zoram", "Zoram Strand", (12.6, 18.5), n, p))

# --- quests: name, level, objective text, from the DB; spot from an NPC/object --
def qinfo(qid, obj_qid=None):
    line = quest[qid]
    name = re.match(r'\[\d+\] = \{"((?:[^"\\]|\\.)*)"', line).group(1)
    f = re.match(r'\[\d+\] = \{"(?:[^"\\]|\\.)*",(\{.*?\}|nil),(\{.*?\}|nil),(\d+|nil),(\d+|nil)', line)
    level = int(f.group(4))
    src = quest[obj_qid] if obj_qid else line
    m = re.search(r'\d+,\d+,\d+,(?:nil|\d+),\{"((?:[^"\\]|\\.)*)"', src)
    return name, level, m.group(1) if m else None

QUESTS = [
    # (quest id, objective from quest id, x, y, where the marker stands)
    (6544, None, 68.34, 75.30),     # Torek (start of the escort)
    (6383, 2, 74.98, 70.06),        # Sharptalon (The Ashenvale Hunt; objective of Sharptalon's Claw)
    (1088, None, 62.05, 51.37),     # Keeper Ordanus
    (6641, None, 9.60, 27.70),      # the naga brazier
    (6621, None, 56.37, 63.49),     # Foulweald Totem Mound (object 178206)
]

def lua_str(s): return '"' + s.replace("\\", "\\\\").replace('"', '\\"') + '"'

lines = [
    "-- GENERATED by tools_make_hotspots.py from Questie's Classic DB. Do not edit by hand.",
    "-- Ashenvale map fractions (0-1). `area`: padded convex hull of the NPC spawns in `npcs`.",
    "local _, ns = ...",
    "ns.HotspotData = {",
    "    spots = {",
]
for sid, name, (mx, my), names, pts in spots:
    poly = padded(hull(pts))
    print(sid, len(pts), "spawns ->", len(poly), "corners")
    lines.append("        { id = %s, name = %s, x = %.4f, y = %.4f," % (lua_str(sid), lua_str(name) if name else "nil", mx / 100, my / 100))
    lines.append("          npcs = { %s }," % ", ".join(lua_str(n) for n in dict.fromkeys(names)))
    lines.append("          area = { %s } }," % ", ".join("%.4f, %.4f" % (x / 100, y / 100) for x, y in poly))
lines.append("    },")
lines.append("    quests = {")
for qid, oq, x, y in QUESTS:
    name, level, text = qinfo(qid, oq)
    sub = None
    if oq:
        sub = re.match(r'\[\d+\] = \{"((?:[^"\\]|\\.)*)"', quest[oq]).group(1)
    print(qid, name, level, "|", sub, "|", text)
    lines.append("        { id = %d, name = %s, level = %d, x = %.4f, y = %.4f,%s text = %s }," % (
        qid, lua_str(name), level, x / 100, y / 100, (" sub = %s," % lua_str(sub)) if sub else "", lua_str(text)))
lines.append("    },")
lines.append("}")
open(OUT, "w").write("\n".join(lines) + "\n")
print("wrote", OUT)
