# packs the game's map (roads, water, woods, railways, buildings) into zaznamy/mapa.bin for the replay page. Coordinates in half metres, 16 bit.
# File: magic 'UMP1', then for every layer: u8 id, u8 class, u32 number of shapes, u32 number of points, u16 lengths, i16 x,y as differences within a shape
import json, struct, array, os
H = os.path.dirname(os.path.abspath(__file__)); D = json.load(open(os.path.join(H, '../../usti-pizza/data.json')))
def rdp(P, e):
    if len(P) < 3: return P
    keep = [False]*len(P); keep[0] = keep[-1] = True; st = [(0, len(P)-1)]
    while st:
        a, b = st.pop(); ax, ay = P[a]; dx, dy = P[b][0]-ax, P[b][1]-ay; L = dx*dx+dy*dy; m, k = e*e, -1
        for i in range(a+1, b):
            px, py = P[i][0]-ax, P[i][1]-ay; t = max(0, min(1, (px*dx+py*dy)/L)) if L else 0; d = (px-t*dx)**2+(py-t*dy)**2
            if d > m: m, k = d, i
        if k >= 0: keep[k] = True; st += [(a, k), (k, b)]
    return [p for p, q in zip(P, keep) if q]
def ring(p, e):
    P = list(zip(p[::2], p[1::2])); 
    if len(P) < 3: return P
    far = max(range(len(P)), key=lambda i: (P[i][0]-P[0][0])**2+(P[i][1]-P[0][1])**2)
    return rdp(P[:far+1], e)[:-1] + rdp(P[far:]+[P[0]], e)[:-1]
line = lambda p, e: rdp(list(zip(p[::2], p[1::2])), e)
area = lambda P: abs(sum(P[i-1][0]*P[i][1]-P[i][0]*P[i-1][1] for i in range(len(P))))/2
L = {}
gk = D['greenK']
for p, k in zip(D['green'], gk):
    P = ring(p, 4)
    if len(P) > 2 and area(P) > 1500: L.setdefault((1, int(k) if isinstance(k, (int, float)) else 0), []).append(P)
for p in D['water']:
    P = ring(p, 1.5)
    if len(P) > 2: L.setdefault((2, 0), []).append(P)
for b in D['buildings']:
    P = ring(b['p'], .7)
    if len(P) > 2 and area(P) > 14: L.setdefault((3, 0), []).append(P)
for r in D['rails']: L.setdefault((4, 0), []).append(line(r['p'], 1))
for r in D['roads']:
    if r.get('hide') : continue
    c = r['c']; L.setdefault((5, c), []).append(line(r['p'], .8 if c <= 8 else 1.5))
out = bytearray(b'UMP1')
for (i, c), S in sorted(L.items()):
    n = array.array('H', [len(s) for s in S]); xy = array.array('h')
    for s in S:
        px = py = 0
        for x, y in s:
            X, Y = round(x*2), round(y*2); xy += array.array('h', [X-px, Y-py]); px, py = X, Y
    if len(out) % 2: out += b'\0'
    out += struct.pack('<BBHII', i, c, 0, len(S), len(xy)//2) + n.tobytes() + xy.tobytes()
    print(i, c, len(S), len(xy)//2)
open(os.path.join(H, '../zaznamy/mapa.bin'), 'wb').write(out)
json.dump([[n, k, round(x), round(z)] for n, k, x, z in D['places']], open(os.path.join(H, '../zaznamy/mista.json'), 'w'), ensure_ascii=False, separators=(',', ':'))
