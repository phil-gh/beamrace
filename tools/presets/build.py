"""Builds the routes BeamRace ships (server/presets.json) from OpenStreetMap, checked against OSRM's car profile, the
router BeamNG.Earth's GPS uses. Usage: python3 tools/presets/build.py [name ...]   (no names: all of them)

A route's points: spawn point (60 m before the start line), start line, checkpoints, finish (a loop's: its start line).
Three ways to build one:
- gps:    an OSM course relation on public roads, retraced by OSRM through anchors every 300 m (its gaps filled by real
          roads), checkpoints along that; checked 10 stops at a time (BeamRace hands the GPS a window of 10)
- gates:  an OSM course relation the GPS cannot drive (raceway, private) or detours on: its own geometry, no GPS route
          in game (gps = false), the gates show the way
- scenic: a road between anchors, routed by OSRM (kind = scenic: the routes menu's Scenic tab)
Checkpoints every 600 m, a short lap at least 11, 64 points at most (server/main.lua MAX_GATES). A route changed after
it shipped gets rev=N (above its last): a server replaces its copy then, its times and ghosts with it.
Course geometry (c) OpenStreetMap contributors, ODbL (the note in presets.json)."""
import json, math, os, re, sys, time, urllib.error, urllib.parse, urllib.request

UA = {'User-Agent': 'beamrace-preset-build/1.0'}
OUT = os.path.join(os.path.dirname(__file__), '..', '..', 'server', 'presets.json')

ROUTES = [  # name, how, OSM relation or anchors, options
  ('nordschleife', 'gates', 38566, dict(start=(50.342039, 6.957754))),        # (160 m after Döttinger Höhe)
  # bridge to gantry: BeamNG.Earth builds the bridge after Döttinger Höhe (way 41395668) with a gap, so from the
  # straight 1150 m after the line to 540 m into the next lap (150 m before that bridge)
  ('nordschleife-btg', 'gates', 38566, dict(start=(50.342039, 6.957754), section=(1150, 540))),
  ('pikes-peak', 'gps', 21180239, dict(loop=False)),
  ('snaefell-mountain', 'gps', 188240, dict(start=(54.16810, -4.48190), hint=(54.2000, -4.6300))),  # (Glencrutchery Rd)
  ('mount-panorama', 'gps', 6942508, dict(start='Pit Straight', hint=(-33.43926, 149.55566))),     # (Mountain Straight)
  ('montjuic', 'gps', 1147249, {}),
  ('solitude', 'gps', 18565834, {}),
  ('monaco', 'gates', 148194, {}),                    # (the GPS detours: the pit straight is a raceway)
  ('guia', 'gates', 8877949, {}),                     # (the GPS detours on its dual carriageways)
  ('spa', 'gates', 284560, {}),                       # (all raceway)
  # (from past Grand Canyon Village's turning loop: from the village, OSRM turned round 130 m after the start line)
  ('grand-canyon', 'scenic', [(36.05150, -112.10390), (36.03912, -111.82958)], dict(rev=2)),  # East Rim Drive, AZ 64
  ('stelvio', 'scenic', [(46.6183, 10.5895), (46.5286, 10.4530)], {}),                    # SS38 from Prad
  ('transfagarasan', 'scenic', [(45.762744, 24.571120), (45.605157, 24.615929), (45.48, 24.5928), (45.42, 24.6272),
                                (45.3663, 24.63797)], {}),                                # DN7C, on its west shore
]

DESC = {  # shown in the app's route overview (500 characters at most)
  'nordschleife': 'The Green Hell: one full lap of the Nürburgring Nordschleife through the Eifel forest, from just past Döttinger Höhe.',
  'nordschleife-btg': 'Bridge to gantry: the Nordschleife as tourist drivers time it, from the start of Döttinger Höhe around to just before the bridge.',
  'pikes-peak': 'The Race to the Clouds: the hill climb up Pikes Peak, Colorado, finishing high above the tree line.',
  'snaefell-mountain': 'The Isle of Man TT course: a lap on public roads through villages and over Snaefell Mountain.',
  'mount-panorama': 'Bathurst: up and over Mount Panorama, then the long run down Conrod Straight.',
  'montjuic': 'The old Grand Prix street circuit on Montjuïc hill in Barcelona.',
  'solitude': 'The Solitude circuit in the woods outside Stuttgart: fast, flowing public roads.',
  'monaco': 'The Grand Prix streets of Monte Carlo. Gates only, no GPS: tight, narrow and unforgiving.',
  'guia': "Macau's Guia circuit: long flat-out straights and a very narrow climb through the old town. Gates only.",
  'spa': 'Spa-Francorchamps in the Ardennes, with Eau Rouge and Raidillon. Gates only.',
  'grand-canyon': 'A scenic run along East Rim Drive (AZ 64) on the south rim of the Grand Canyon.',
  'stelvio': 'The Stelvio Pass from Prad: hairpin after hairpin up into the Italian Alps.',
  'transfagarasan': "The Transfăgărășan, Romania's mountain road across the Carpathians, along its west shore.",
}
TITLE = {  # shown in the app instead of the name (the route's id: its times, ghosts and /race NAME)
  'nordschleife': "Nordschleife",
  'nordschleife-btg': "Nordschleife BTG",
  'pikes-peak': "Pikes Peak",
  'snaefell-mountain': "Snaefell Mountain",
  'mount-panorama': "Mount Panorama",
  'montjuic': "Montjuïc",
  'solitude': "Solitude",
  'monaco': "Monaco",
  'guia': "Guia",
  'spa': "Spa-Francorchamps",
  'grand-canyon': "Grand Canyon",
  'stelvio': "Stelvio Pass",
  'transfagarasan': "Transfăgărășan",
}
LINE_MAX = 400                                      # points of a course's road line (server/main.lua MAX_LINE)

# geometry ---------------------------------------------------------------------------------------------------------
def dist(a, b):
    la1, lo1, la2, lo2 = map(math.radians, (a[0], a[1], b[0], b[1]))
    return 6371000.0 * math.hypot((lo2 - lo1) * math.cos((la1 + la2) / 2), la2 - la1)
def length(pl): return sum(dist(pl[i], pl[i + 1]) for i in range(len(pl) - 1))
def at(pl, s):                                      # the point s metres along pl
    for i in range(len(pl) - 1):
        d = dist(pl[i], pl[i + 1])
        if s <= d and d > 0:
            k = s / d
            return (pl[i][0] + k * (pl[i + 1][0] - pl[i][0]), pl[i][1] + k * (pl[i + 1][1] - pl[i][1]))
        s -= d
    return pl[-1]
def off(p, pl):                                     # metres from p to the polyline
    kx, ky = math.cos(math.radians(p[0])) * 111320, 110540
    best = 1e18
    for a, b in zip(pl, pl[1:]):
        ax, ay, bx, by = (a[1] - p[1]) * kx, (a[0] - p[0]) * ky, (b[1] - p[1]) * kx, (b[0] - p[0]) * ky
        dx, dy = bx - ax, by - ay
        t = 0 if dx == dy == 0 else max(0, min(1, -(ax * dx + ay * dy) / (dx * dx + dy * dy)))
        best = min(best, math.hypot(ax + t * dx, ay + t * dy))
    return best
def stray(pl, s):                                   # m the 120 m before s stray from their chord (a grid's straightness)
    a, b = at(pl, s - 120), at(pl, s)
    xy = lambda p: ((p[1] - a[1]) * 111320 * math.cos(math.radians(a[0])), (p[0] - a[0]) * 111320)
    bx, by = xy(b); n = math.hypot(bx, by) or 1
    return max(abs(xy(at(pl, s - 120 + k * 10))[0] * by - xy(at(pl, s - 120 + k * 10))[1] * bx) / n for k in range(13))
def part(pl, s0, s1):                               # pl from s0 to s1 metres along it
    out, s = [at(pl, s0)], 0
    for i in range(1, len(pl)):
        s += dist(pl[i - 1], pl[i])
        if s0 < s < s1: out.append(pl[i])
    return out + [at(pl, s1)]
def thin(pl, tol=4):                                # Douglas-Peucker, coarser till it fits LINE_MAX
    keep, todo = {0, len(pl) - 1}, [(0, len(pl) - 1)]
    while todo:
        a, b = todo.pop()
        far = max(range(a + 1, b), key=lambda i: off(pl[i], [pl[a], pl[b]]), default=None)
        if far is not None and off(pl[far], [pl[a], pl[b]]) > tol: keep.add(far); todo += [(a, far), (far, b)]
    out = [[round(pl[i][0], 6), round(pl[i][1], 6)] for i in sorted(keep)]
    return out if len(out) <= LINE_MAX else thin(pl, tol * 2)
def nearest(pl, p): return min(range(len(pl)), key=lambda k: dist(pl[k], p))

# services ---------------------------------------------------------------------------------------------------------
def fetch(url, data=None):
    for tries in range(4):                          # (public servers: a 502 / 504 now and then)
        try:
            req = urllib.request.Request(url, data=data and data.encode(), headers=UA)
            return json.load(urllib.request.urlopen(req, timeout=180))
        except urllib.error.HTTPError:
            if tries == 3: raise
            time.sleep(15 * (tries + 1))

def osrm(pts):                                      # the car route through pts: [(lat, lon)]
    coords = ';'.join(f'{lon:.6f},{lat:.6f}' for lat, lon in pts)
    r = fetch(f'https://routing.openstreetmap.de/routed-car/route/v1/driving/{coords}?overview=full&geometries=geojson')
    time.sleep(1)
    return [(c[1], c[0]) for c in r['routes'][0]['geometry']['coordinates']]

def osrm_through(pts, n):                           # in chunks of n stops, sharing their ends
    out = []
    for i in range(0, len(pts) - 1, n - 1):
        g = osrm(pts[i:i + n]); out += g if not out else g[1:]
    return out

def relations(ids):                                 # {id: relation with member geometry}, {way id: tags}
    q = f'[out:json][timeout:180]; relation(id:{",".join(map(str, ids))}); out geom; way(r); out tags;'
    els = fetch('https://overpass-api.de/api/interpreter', 'data=' + urllib.parse.quote(q))['elements']
    return ({e['id']: e for e in els if e['type'] == 'relation'},
            {e['id']: e.get('tags', {}) for e in els if e['type'] == 'way'})

# a course relation -> its line, in the direction of travel ---------------------------------------------------------
def chain(rel, tags):
    """The longest line its ways join into (end to end, greedy), and whether it runs along their oneway tags (+/-)."""
    segs = [([(p['lat'], p['lon']) for p in m['geometry']], m['ref']) for m in rel['members']
            if m['type'] == 'way' and m.get('role', '') in ('', 'circuit', 'forward', 'route') and m.get('geometry')]
    key = lambda p: (round(p[0], 6), round(p[1], 6))
    used, best = set(), None
    for s0 in range(len(segs)):
        if s0 in used: continue
        pl, refs, u = list(segs[s0][0]), [(segs[s0][1], 1)], {s0}
        for _ in range(2):                          # (grown at its end, turned round, grown at the other)
            grow = True
            while grow:
                grow = False
                for j, (g, ref) in enumerate(segs):
                    if j in u: continue
                    if key(g[0]) == key(pl[-1]): pl += g[1:]; refs.append((ref, 1)); u.add(j); grow = True
                    elif key(g[-1]) == key(pl[-1]): pl += g[::-1][1:]; refs.append((ref, -1)); u.add(j); grow = True
            pl.reverse(); refs = [(r, -d) for r, d in reversed(refs)]
        used |= u
        if best is None or length(pl) > length(best[0]): best = (pl, refs)
    pl, refs = best
    vote = sum(d if tags.get(r, {}).get('oneway') in ('yes', '1') else -d if tags.get(r, {}).get('oneway') == '-1'
               else 0 for r, d in refs)
    return pl, vote

def course(rel, tags, o):
    pl, vote = chain(rel, tags)
    if vote < 0: pl.reverse()
    if o.get('hint'):                               # (a place it passes in its first half)
        i = nearest(pl, o['hint'])
        if length(pl[:i + 1]) > length(pl) / 2: pl.reverse()
    node = next(((m['lat'], m['lon']) for m in rel['members'] if m['type'] == 'node'
                 and m.get('role') in ('start', 'start-finish')), None)
    if not o.get('loop', True) and node and dist(pl[-1], node) < dist(pl[0], node): pl.reverse()
    start = o.get('start')
    if isinstance(start, str):                      # (a named way's middle)
        w = next(m for m in rel['members'] if m['type'] == 'way' and tags.get(m['ref'], {}).get('name') == start)
        g = [(p['lat'], p['lon']) for p in w['geometry']]
        start = at(g, length(g) / 2)
    return pl, start or node

def from_start(T, start, loop):                     # the line from its start line on (a loop rotated: back round to it)
    if loop:
        if start: i = nearest(T, start)
        else: i = nearest(T, at(T, min((stray(T, s), s) for s in range(200, int(length(T)) - 10, 50))[1]))
        return T[i:] + T[1:i + 1]
    return T[nearest(T, start):] if start else T

def points(T, loop, section=None, scenic=False):
    """[spawn, start, checkpoints..., finish] along T, and the length raced. The spawn point 60 m before the start:
    on the lap for a loop or a part of it, on the road for a scenic route (its start 60 m on), else 60 m back along
    the first metres' line (a sprint from an official start line, nothing of the course before it)."""
    L = length(T)
    if section: line, s0, s1 = T + T[1:], section[0], L + section[1]
    else: line, s0, s1 = T, 60 if scenic else 0, L
    if section or loop: spawn = at(line, (s0 or L) - 60)
    elif scenic: spawn = T[0]
    else: a, b = T[0], at(T, 60); spawn = (2 * a[0] - b[0], 2 * a[1] - b[1])
    D = s1 - s0
    n = min(61, round(D / min(600, D / 12)) - 1)
    pts = [spawn] + [at(line, s0 + D * k / (n + 1)) for k in range(n + 2)]
    return [[round(p[0], 6), round(p[1], 6)] for p in pts], D, thin(part(line, s0, s1))

# build ----------------------------------------------------------------------------------------------------------------
def build(name, how, src, o, rels, tags):
    loop = o.get('loop', True) and how != 'scenic'
    if how == 'scenic':
        T = osrm(src)
    else:
        pl, start = course(rels[src], tags, o)
        if how == 'gates':
            T = pl + [pl[0]] if loop and dist(pl[0], pl[-1]) > 1 else pl
        else:
            anchors = [at(pl, k * 300.0) for k in range(int(length(pl) // 300) + 1)] + [pl[-1]]
            T = osrm_through(anchors + ([anchors[0]] if loop else []), 25)
        T = from_start(T, start, loop)
    pts, L, road = points(T, loop, o.get('section'), how == 'scenic')
    r = {'dist': round(L), 'title': TITLE[name], 'desc': DESC[name]}
    if how == 'scenic': r['kind'] = 'scenic'
    if o.get('rev'): r['rev'] = o['rev']
    if how == 'gates':
        r['gps'] = False
        print(f'{name}: {L / 1000:.2f} km, {len(pts) - 3} checkpoints, gates only')
    else:
        g = osrm_through(pts[1:], 10)               # (as the GPS gets them: 10 stops at a time)
        worst = max(off(p, T) for p in g[::2])
        print(f'{name}: {L / 1000:.2f} km, {len(pts) - 3} checkpoints; the GPS 10 stops at a time: '
              f'{length(g) / 1000:.2f} km, at most {worst:.0f} m off' + ('  <-- CHECK' if worst > 40 else ''))
    r['points'] = pts
    r['line'] = road
    return r

if __name__ == '__main__':
    todo = [r for r in ROUTES if not sys.argv[1:] or r[0] in sys.argv[1:]]
    ids = sorted({r[2] for r in todo if r[1] != 'scenic'})
    rels, tags = relations(ids) if ids else ({}, {})
    data = json.load(open(OUT, encoding='utf-8'))
    for name, how, src, o in todo:
        data['routes'][name] = build(name, how, src, o, rels, tags)
    text = re.sub(r'\[\s+(-?[\d.]+),\s+(-?[\d.]+)\s+\]', r'[\1, \2]', json.dumps(data, indent=1, ensure_ascii=False))   # (a point a line; BeamNG reads no \u)
    with open(OUT, 'w', encoding='utf-8', newline='\n') as f: f.write(text + '\n')
