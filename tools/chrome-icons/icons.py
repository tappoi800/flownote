"""Goodnotes tool-bar icons as stroked line art. All numbers are screenshot pixels
(2 px = 1 pt), stroke centre lines; `w` is the stroke width."""
import math
F = lambda v: f"{v:.3f}"
MAP = [0.0, 0.0, 1.0]   # output = (v - origin) * scale (for writing the icons in points)
def X(v): return F((v - MAP[0]) * MAP[2])
def Y(v): return F((v - MAP[1]) * MAP[2])
def S(v): return F(v * MAP[2])
def pt(x, y): return f"{X(x)} {Y(y)}"

def rpoly(pts, radii, closed):
    """A polyline / polygon whose corners are rounded (quadratic curve from r before to r after)."""
    n = len(pts); out = []
    def unit(a, b):
        dx, dy = b[0]-a[0], b[1]-a[1]; l = math.hypot(dx, dy) or 1e-6; return dx/l, dy/l, l
    for i in range(n):
        p = pts[i]; r = radii[i]
        has_prev = closed or i > 0; has_next = closed or i < n-1
        if r > 0.05 and has_prev and has_next:
            a = pts[i-1]; b = pts[(i+1) % n]
            ux, uy, la = unit(p, a); vx, vy, lb = unit(p, b)
            rr = min(r, la/2, lb/2)
            s = (p[0]+ux*rr, p[1]+uy*rr); e = (p[0]+vx*rr, p[1]+vy*rr)
            out.append(("L" if out else "M") + pt(*s) + " Q" + pt(*p) + " " + pt(*e))
        else:
            out.append(("L" if out else "M") + pt(*p))
    return " ".join(out) + (" Z" if closed else "")

def path(d, extra=""): return f'<path d="{d}"{extra}/>'
def line(x1, y1, x2, y2): return path(f"M{pt(x1,y1)} L{pt(x2,y2)}")
def circle(cx, cy, r, fill=False):
    return f'<circle cx="{X(cx)}" cy="{Y(cy)}" r="{S(max(r,0.01))}"' + (' fill="#fff" stroke="none"' if fill else "") + "/>"
def rrect(x0, y0, x1, y1, r): return rpoly([(x0,y0),(x1,y0),(x1,y1),(x0,y1)], [r]*4, True)

def rot(cx, cy, ang, u, v):
    """Point at (u along the axis, v across it) from (cx, cy); axis at `ang` (radians, up-right)."""
    ca, sa = math.cos(ang), -math.sin(ang)
    return (cx + u*ca - v*sa, cy + u*sa + v*ca)

ICONS = {}
def icon(name, **init):
    def deco(f): ICONS[name] = (f, dict(init)); return f
    return deco

@icon("home", w=3.0, xl=56, xr=80, yb=115.3, py=91.8, px=68, ye=101, dl=64, dr=72, dt=104,
      rd=2.5, rb=3.0, re=2.0, rp=2.0, rdb=1.0)
def home(p):
    pts = [(p["dl"], p["yb"]), (p["dl"], p["dt"]), (p["dr"], p["dt"]), (p["dr"], p["yb"]), (p["xr"], p["yb"]),
           (p["xr"], p["ye"]), (p["px"], p["py"]), (p["xl"], p["ye"]), (p["xl"], p["yb"])]
    r = [p["rdb"], p["rd"], p["rd"], p["rdb"], p["rb"], p["re"], p["rp"], p["re"], p["rb"]]
    return path(rpoly(pts, r, True))

@icon("pagelist", w=3.0, x0=24, y0=166, x1=64, y1=202, r=7, dx=46, lx1=30, lx2=40, l1=174, l2=182, l3=190)
def pagelist(p):
    s = path(rrect(p["x0"], p["y0"], p["x1"], p["y1"], p["r"])) + line(p["dx"], p["y0"], p["dx"], p["y1"])
    for k in ("l1", "l2", "l3"): s += line(p["lx1"], p[k], p["lx2"], p[k])
    return s

@icon("search", w=3.0, cx=128, cy=180, r=14, a=45, hx=150, hy=201.5)
def search(p):
    a = math.radians(p["a"]); sx, sy = p["cx"] + p["r"]*math.cos(a), p["cy"] + p["r"]*math.sin(a)
    return circle(p["cx"], p["cy"], p["r"]) + line(sx, sy, p["hx"], p["hy"])

@icon("readonly", w=3.0, x0=292, y0=164, x1=320, y1=204, r=7, ry=186.5, bx=302.5,
      lx=299.5, l1=174, e1=316.5, l2=182, e2=312.5, l3=190, e3=304,
      el=312, er=327.5, ec=198, eh=8, ek=4, px=320, py=197.5, pr=1.5)
def readonly(p):
    s = path(rpoly([(p["x1"], p["ry"]), (p["x1"], p["y0"]), (p["x0"], p["y0"]), (p["x0"], p["y1"]), (p["bx"], p["y1"])],
                   [0, p["r"], p["r"], p["r"], 0], False))
    s += line(p["lx"], p["l1"], p["e1"], p["l1"]) + line(p["lx"], p["l2"], p["e2"], p["l2"]) + line(p["lx"], p["l3"], p["e3"], p["l3"])
    l, r, c, h, k = p["el"], p["er"], p["ec"], p["eh"], p["ek"]
    s += path(f"M{pt(l,c)} C{pt(l+k,c-h)} {pt(r-k,c-h)} {pt(r,c)} C{pt(r-k,c+h)} {pt(l+k,c+h)} {pt(l,c)} Z")
    return s + circle(p["px"], p["py"], p["pr"])

LASSO_DASHES = [((662.7,165.1),(656.4,167.8),(659.5,166.5)), ((668.8,167.4),(675.2,169.5),(672.1,168.5)),
                ((681.0,169.7),(688.3,171.0),(684.7,170.3)), ((655.1,173.9),(657.8,180.2),(656.5,177.1)),
                ((690.8,176.0),(691.4,183.0),(691.1,179.7)), ((660.9,185.9),(659.8,192.2),(660.4,188.9)),
                ((654.9,197.0),(657.8,202.2),(656.2,199.4)), ((664.0,202.6),(671.0,202.4),(667.5,202.5))]
_li = dict(w=3.6, tx=672.5, ty=184.5, rx=691.5, ry=190, nx=684.5, ny=194.5, bx=680.5, by=203.5, ra=1.5, rn=1.0)
for i, (a, b, c) in enumerate(LASSO_DASHES):
    cx, cy = 2*c[0] - (a[0]+b[0])/2, 2*c[1] - (a[1]+b[1])/2
    _li.update({f"d{i}ax": a[0], f"d{i}ay": a[1], f"d{i}bx": b[0], f"d{i}by": b[1], f"d{i}cx": cx, f"d{i}cy": cy})
@icon("lasso", **_li)
def lasso(p):
    s = path(rpoly([(p["tx"], p["ty"]), (p["rx"], p["ry"]), (p["nx"], p["ny"]), (p["bx"], p["by"])],
                   [p["ra"], p["ra"], p["rn"], p["ra"]], True))
    for i in range(len(LASSO_DASHES)):
        g = lambda k: (p[f"d{i}{k}x"], p[f"d{i}{k}y"])
        s += path(f"M{pt(*g('a'))} Q{pt(*g('c'))} {pt(*g('b'))}")
    return s

@icon("eraser", w=3.0, tx=905.5, ty=164.5, rx=918.5, ry=177, bx=890, by=202.5, lx=877, ly=190, r=4,
      f=0.38, bl=907, by2=201.5)
def eraser(p):
    T, R, B, L = (p["tx"], p["ty"]), (p["rx"], p["ry"]), (p["bx"], p["by"]), (p["lx"], p["ly"])
    s = path(rpoly([T, R, B, L], [p["r"], p["r"], p.get("rb", p["r"]), p["r"]], True))
    f = p["f"]; a = (L[0] + (T[0]-L[0])*f, L[1] + (T[1]-L[1])*f); b = (B[0] + (R[0]-B[0])*f, B[1] + (R[1]-B[1])*f)
    s += line(*a, *b) + line(p["bx"] , p["by2"], p["bl"], p["by2"])
    return s

@icon("textbox", w=3.0, x0=979, y0=167.5, x1=1017, y1=200.5, cr=2.5,
      tl=989.5, tr=1003.5, tt=176, ts=179, trr=2.0, sx=996.5, sb=191.5, bh=3.0)
def textbox(p):
    x0, y0, x1, y1, cr = p["x0"], p["y0"], p["x1"], p["y1"], p["cr"]
    g = cr + 0.0
    s = "".join(circle(x, y, cr) for x in (x0, x1) for y in (y0, y1))
    s += line(x0+g, y0, x1-g, y0) + line(x0+g, y1, x1-g, y1) + line(x0, y0+g, x0, y1-g) + line(x1, y0+g, x1, y1-g)
    s += path(rpoly([(p["tl"], p["ts"]), (p["tl"], p["tt"]), (p["tr"], p["tt"]), (p["tr"], p["ts"])], [0, p["trr"], p["trr"], 0], False))
    s += line(p["sx"], p["tt"], p["sx"], p["sb"]) + line(p["sx"]-p["bh"], p["sb"], p["sx"]+p["bh"], p["sb"])
    return s

@icon("image", w=3.0, x0=1078, y0=166, x1=1118, y1=202, r=7, sx=1090, sy=178, sr=4,
      ax=1080, ay=201, bx=1097.5, by=187, cx=1109, cy=202, dx=1101.5, dy=190.5, ex=1109.5, ey=183, fx=1118, fy=191.5, rj=1.0)
def image(p):
    s = path(rrect(p["x0"], p["y0"], p["x1"], p["y1"], p["r"])) + circle(p["sx"], p["sy"], p["sr"])
    s += path(rpoly([(p["ax"], p["ay"]), (p["bx"], p["by"]), (p["cx"], p["cy"])], [0, p["rj"], 0], False))
    s += path(rpoly([(p["dx"], p["dy"]), (p["ex"], p["ey"]), (p["fx"], p["fy"])], [0, p["rj"], 0], False))
    return s

@icon("laser", w=3.0, cx=1191.5, cy=191.5, ang=47, L=34, W=15, r=6, kx=1188.5, ky=195, kr=4.5,
      sx=1211.75, sy=169.5, sr=2.5, d1=6.8, d2=8.3, e1=7.0, e2=7.8)
def laser(p):
    a = math.radians(p["ang"]); h, wd = p["L"]/2, p["W"]/2
    cs = [rot(p["cx"], p["cy"], a, u, v) for u, v in ((h, -wd), (h, wd), (-h, wd), (-h, -wd))]
    s = path(rpoly(cs, [p["r"]]*4, True)) + circle(p["kx"], p["ky"], p["kr"]) + circle(p["sx"], p["sy"], p["sr"])
    for k in range(8):
        t = k * math.pi / 4; d1, d2 = (p["d1"], p["d2"]) if k % 2 == 0 else (p["e1"], p["e2"])
        c, si = math.cos(t), math.sin(t)
        s += line(p["sx"]+c*d1, p["sy"]+si*d1, p["sx"]+c*d2, p["sy"]+si*d2)
    return s

@icon("sticker", w=3.0, cx=1297.75, cy=183.75, R=19.75, at=-91, ar=2, f0x=1297.5, f1y=180, f2x=1302, f2y=184, ex=1291.5, ey=177.5, er=1.5,
      sl=1288.5, sr=1305.5, sy=188.5, sh=6, sk=3)
def sticker(p):
    cx, cy, R = p["cx"], p["cy"], p["R"]
    T = (cx + R*math.cos(math.radians(p["at"])), cy + R*math.sin(math.radians(p["at"])))
    Rt = (cx + R*math.cos(math.radians(p["ar"])), cy + R*math.sin(math.radians(p["ar"])))
    s = path(f"M{pt(*Rt)} A{S(R)} {S(R)} 0 1 1 {pt(*T)} L{pt(*Rt)}")
    s += path(f"M{pt(*T)} C{pt(p['f0x'], p['f1y'])} {pt(p['f2x'], p['f2y'])} {pt(*Rt)}")
    s += circle(p["ex"], p["ey"], p["er"])
    l, r, y, h, k = p["sl"], p["sr"], p["sy"], p["sh"], p["sk"]
    s += path(f"M{pt(l,y)} C{pt(l+k,y+h)} {pt(r-k,y+h)} {pt(r,y)}")
    return s

@icon("ruler", w=3.0, tx=1606.5, ty=165.5, rx=1616, ry=175, bx=1586.5, by=202.5, lx=1577.5, ly=193.5, r=2.5,
      t1=0.84, t2=0.62, t3=0.40, t4=0.18, tl=6.5)
def ruler(p):
    T, R, B, L = (p["tx"], p["ty"]), (p["rx"], p["ry"]), (p["bx"], p["by"]), (p["lx"], p["ly"])
    s = path(rpoly([T, R, B, L], [p["r"]]*4, True))
    dx, dy = R[0]-T[0], R[1]-T[1]; l = math.hypot(dx, dy); ux, uy = dx/l, dy/l
    for k in ("t1", "t2", "t3", "t4"):
        f = p[k]; a = (L[0] + (T[0]-L[0])*f, L[1] + (T[1]-L[1])*f)
        s += line(*a, a[0]+ux*p["tl"], a[1]+uy*p["tl"])
    return s

@icon("addpage", w=3.0, x0=2184, y0=164, x1=2212, y1=204, r=7, fx=2197.5, fy=175.5, cr=1.5, fr=2.0, px=2199.5, py=190, ph=6)
def addpage(p):
    x0, y0, x1, y1, fx, fy = p["x0"], p["y0"], p["x1"], p["y1"], p["fx"], p["fy"]
    s = path(rpoly([(fx, y0), (x1, y0 + (x1 - fx)), (x1, y1), (x0, y1), (x0, y0)], [p["cr"], p["cr"], p["r"], p["r"], p["r"]], True))
    s += path(rpoly([(fx, y0), (fx, fy), (x1, fy)], [0, p["fr"], 0], False))
    s += line(p["px"], p["py"]-p["ph"], p["px"], p["py"]+p["ph"]) + line(p["px"]-p["ph"], p["py"], p["px"]+p["ph"], p["py"])
    return s

@icon("export", w=3.0, ax=2288, at=166, ab=189.5, hw=8, hh=8, x0=2270, x1=2302, yt=184, y1=202, r=7, rt=1.0)
def export(p):
    s = line(p["ax"], p["at"], p["ax"], p["ab"])
    s += path(rpoly([(p["ax"]-p["hw"], p["at"]+p["hh"]), (p["ax"], p["at"]), (p["ax"]+p["hw"], p["at"]+p["hh"])], [0, p["rt"], 0], False))
    s += path(rpoly([(p["x0"], p["yt"]), (p["x0"], p["y1"]), (p["x1"], p["y1"]), (p["x1"], p["yt"])], [0, p["r"], p["r"], 0], False))
    return s

@icon("more", w=3.0, cx=2375.5, cy=184, r=20.5, d1=2364, d2=2375, d3=2386, dy=184, dr=3.7)
def more(p):
    return circle(p["cx"], p["cy"], p["r"]) + "".join(circle(p[k], p["dy"], p["dr"], fill=True) for k in ("d1", "d2", "d3"))
