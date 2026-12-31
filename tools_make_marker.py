# Draws the patrol-mode hotspot marker (a crescent in a diamond) as 64x64
# TGA, plain Python (no Pillow). Two files: hotspot.tga (silver edge) and
# hotspot_hot.tga (red edge, for hover). Run: python3 tools_make_marker.py
import math, os, struct

N, SS = 64, 4                      # size, supersampling per axis
OUT = os.path.join(os.path.dirname(__file__), "Moonwardens", "media")

def diamond_d(x, y):
    # "radius" in the diamond metric: 1 at the diamond's edge (corners at the middles of the sides)
    return abs(x - 0.5) * 2 + abs(y - 0.5) * 2

def pixel(x, y, edge):
    d = diamond_d(x, y)
    if d > 0.97: return None
    if d > 0.90: return (0, 0, 0, 255)                       # black outline
    if d > 0.76: return edge                                 # coloured edge
    if d > 0.72: return (0, 0, 0, 255)                       # thin dark line inside the edge
    # crescent: a disc minus an offset disc
    cx, cy, r = 0.5, 0.5, 0.20
    in1 = (x - cx) ** 2 + (y - cy) ** 2 <= r * r
    in2 = (x - (cx + 0.09)) ** 2 + (y - (cy - 0.06)) ** 2 <= (r * 0.86) ** 2
    if in1 and not in2: return (236, 236, 255, 255)
    # body: night blue, lighter toward the upper left
    t = min(1, math.hypot(x - 0.4, y - 0.4) / 0.5)
    return (int(42 - 31 * t), int(40 - 30 * t), int(80 - 52 * t), 255)

def render(edge):
    rows = []
    for py in range(N):
        row = b""
        for px in range(N):
            acc = [0, 0, 0, 0]
            for sy in range(SS):
                for sx in range(SS):
                    c = pixel((px + (sx + 0.5) / SS) / N, (py + (sy + 0.5) / SS) / N, edge)
                    if c:
                        a = c[3]
                        acc[0] += c[0] * a; acc[1] += c[1] * a; acc[2] += c[2] * a; acc[3] += a
            n = SS * SS
            a = acc[3] / n
            if acc[3] > 0:
                r, g, b = (acc[i] / acc[3] for i in range(3))
            else:
                r = g = b = 255
            row += bytes((int(b), int(g), int(r), int(a)))       # BGRA
        rows.append(row)
    return rows

def save(name, rows):
    # uncompressed true-colour, 32 bpp, origin bottom-left (0x08, like the other media)
    head = struct.pack("<BBBHHBHHHHBB", 0, 0, 2, 0, 0, 0, 0, 0, N, N, 32, 0x08)
    with open(os.path.join(OUT, name), "wb") as f:
        f.write(head)
        for r in reversed(rows): f.write(r)

save("hotspot.tga", render((214, 214, 236, 255)))
save("hotspot_hot.tga", render((255, 72, 48, 255)))
print("ok")
