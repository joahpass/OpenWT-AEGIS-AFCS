require darg
require DagorStdGuiRender
require DagorMath
require math
require strings
require app
require Mission

// =========================================================================
// AEGIS AFCS v3 · BALLISTIC PROFILE MONITOR (per-frame animated)
//   - Real 32-pt terrain + structure cross-section along the line of fire
//   - 24-pt RK2 trajectory, morphs smoothly between solutions
//   - Draw-on reveal on new target, glow arc, apex / impact-angle callouts
//   - In-flight shells extrapolated every frame with live ETA countdown
// =========================================================================

let TJ_PI = 3.14159265

struct TjProps
  valid : bool
  seq : int
  shellSeq : int
  horizR : float
  startY : float
  tgtY : float
  apexY : float
  apexRelM : float
  tof : float
  thetaDeg : float
  impactDeg : float
  arcStatus : int
  blockFrac : float
  terr : float[32]
  hard : float[32]
  para : float[24]
  shellCnt : int
  sf : float[4]
  sr : float[4]
  se : float[4]
  stf : float[4]
  sel : float[4]
  sh : bool[4]
  sy : float[4]
  hasSy : bool[4]
  fontId : int
  fontSize : int

struct TjAnim
  inited : bool
  seq : int
  shellSeq : int
  shellAt : float
  lastHorizR : float
  prev : float[24]
  cur : float[24]
  morphAt : float
  revealAt : float
  minY : float
  maxY : float
  lastT : float
  seqAt : float

var private g_tj : TjAnim

[export]
def setup_afcs_traj(props : Properties&; var storage : TjProps&)
  storage.valid = props |> getBool("valid", false)
  storage.seq = props |> getInt("seq", 0)
  storage.shellSeq = props |> getInt("shellSeq", 0)
  storage.horizR = props |> getFloat("horizR", 0.0)
  storage.startY = props |> getFloat("startY", 0.0)
  storage.tgtY = props |> getFloat("tgtY", 0.0)
  storage.apexY = props |> getFloat("apexY", 0.0)
  storage.apexRelM = props |> getFloat("apexRelM", 0.0)
  storage.tof = props |> getFloat("tof", 0.0)
  storage.thetaDeg = props |> getFloat("thetaDeg", 0.0)
  storage.impactDeg = props |> getFloat("impactDeg", 0.0)
  storage.arcStatus = props |> getInt("arcStatus", 0)
  storage.blockFrac = props |> getFloat("blockFrac", 0.0)
  for i in range(32)
    storage.terr[i] = props |> getFloat("t{i}", 0.0)
    storage.hard[i] = props |> getFloat("h{i}", 0.0)
  for i in range(24)
    storage.para[i] = props |> getFloat("p{i}", 0.0)
  storage.shellCnt = clamp(props |> getInt("shellCnt", 0), 0, 4)
  for i in range(4)
    storage.sf[i] = props |> getFloat("sf{i}", 0.0)
    storage.sr[i] = props |> getFloat("sr{i}", 0.0)
    storage.se[i] = props |> getFloat("se{i}", 0.0)
    storage.stf[i] = props |> getFloat("stf{i}", 0.0)
    storage.sel[i] = props |> getFloat("sel{i}", 0.0)
    storage.sh[i] = props |> getBool("sh{i}", false)
    storage.sy[i] = props |> getFloat("sy{i}", 0.0)
    storage.hasSy[i] = props |> getBool("hasSy{i}", false)
  storage.fontId = props |> getFontId()
  storage.fontSize = props |> getInt("fontSize", 11)

def private tj_col(r : float; g : float; b : float; a : float) : E3DCOLOR
  let al = clamp(a, 0.0, 1.0)
  let ri = uint(clamp(r * al, 0.0, 255.0))
  let gi = uint(clamp(g * al, 0.0, 255.0))
  let bi = uint(clamp(b * al, 0.0, 255.0))
  let ai = uint(al * 255.0)
  return E3DCOLOR((ai << 24u) | (ri << 16u) | (gi << 8u) | bi)

def private tj_add(r : float; g : float; b : float; k : float) : E3DCOLOR
  let kk = clamp(k, 0.0, 1.0)
  let ri = uint(clamp(r * kk, 0.0, 255.0))
  let gi = uint(clamp(g * kk, 0.0, 255.0))
  let bi = uint(clamp(b * kk, 0.0, 255.0))
  return E3DCOLOR((ri << 16u) | (gi << 8u) | bi)

def private tj_ease(t : float) : float
  let x = clamp(t, 0.0, 1.0)
  let ix = 1.0 - x
  return 1.0 - ix * ix * ix

def private tj_text(var ctx : GuiContext&; fctx : StdGuiFontContext; x : float; y : float; txt : string;
                    col : E3DCOLOR; alignX : float)
  if length(txt) == 0
    return
  let box = get_str_bbox(txt, length(txt), fctx)
  let w = box.width.x
  let h = box.width.y
  let tx = x - w * alignX
  ctx |> set_color(E3DCOLOR(0xB0000000))
  ctx |> goto_xy(tx + 1.0, y + h + 1.0)
  ctx |> draw_str_scaled(1.0, txt, length(txt))
  ctx |> set_color(col)
  ctx |> goto_xy(tx, y + h)
  ctx |> draw_str_scaled(1.0, txt, length(txt))

[export, unused_argument(rstate)]
def draw_afcs_traj(var ctx : GuiContext&; rdata : ElemRenderData& const; rstate : RenderState& const; var data : TjProps&)
  let W = rdata.size.x
  let H = rdata.size.y
  if W < 60.0 || H < 40.0 || !data.valid
    return
  let ox = rdata.pos.x
  let oy = rdata.pos.y
  let now = float(get_total_time())
  var dt = 0.016
  if g_tj.lastT > 0.0 && now < g_tj.lastT - 0.5
    g_tj.seqAt = now
    g_tj.shellAt = now
    g_tj.morphAt = now - 1.0
    g_tj.revealAt = now - 1.0
    g_tj.lastT = now
  elif g_tj.lastT > 0.0
    dt = now - g_tj.lastT
  g_tj.lastT = now
  dt = clamp(dt, 0.0, 0.1)

  ctx |> reset_textures()
  let px1 = ctx |> hdpx(1.0)

  // ---- solution change detection: morph or reveal -------------------------------
  var needSnap = false
  if !g_tj.inited || data.seq != g_tj.seq
    let bigJump = !g_tj.inited || g_tj.lastHorizR <= 1.0 || abs(data.horizR - g_tj.lastHorizR) > max(60.0, g_tj.lastHorizR * 0.22)
    // freeze the currently displayed arc as the morph start
    let e = tj_ease((now - g_tj.morphAt) / 0.32)
    for i in range(24)
      let shown = g_tj.prev[i] + (g_tj.cur[i] - g_tj.prev[i]) * e
      g_tj.prev[i] = bigJump ? data.para[i] : shown
      g_tj.cur[i] = data.para[i]
    g_tj.morphAt = now
    if bigJump
      g_tj.revealAt = now
    g_tj.seq = data.seq
    g_tj.seqAt = now
    g_tj.lastHorizR = data.horizR
    if !g_tj.inited || bigJump
      needSnap = true
    if !g_tj.inited
      g_tj.shellSeq = data.shellSeq
      g_tj.shellAt = now
    g_tj.inited = true
  // Decoupled shell stream sync (20Hz updates never restart parabola morph/reveal!)
  if data.shellSeq != g_tj.shellSeq
    g_tj.shellSeq = data.shellSeq
    g_tj.shellAt = now

  // displayed arc = morph(prev -> cur)
  let me = tj_ease((now - g_tj.morphAt) / 0.32)
  var disp : float[24]
  for i in range(24)
    disp[i] = g_tj.prev[i] + (g_tj.cur[i] - g_tj.prev[i]) * me

  // ---- vertical scale (smoothed) -------------------------------------------------
  let sinceShell = clamp(now - g_tj.shellAt, 0.0, 0.45)
  var lo = min(data.startY, data.tgtY)
  var hi = max(max(data.startY, data.tgtY), data.apexY)
  for i in range(32)
    lo = min(lo, data.terr[i])
    hi = max(hi, max(data.terr[i], data.hard[i]))
  for i in range(24)
    lo = min(lo, disp[i])
    hi = max(hi, disp[i])
  for si in range(data.shellCnt)
    if data.hasSy[si]
      let totT = max(0.05, data.stf[si] > 0.02 ? data.stf[si] : data.tof)
      let etaNow = totT - (data.sel[si] + sinceShell)
      if etaNow > -0.05
        lo = min(lo, data.sy[si])
        hi = max(hi, data.sy[si])
  let span0 = max(10.0, hi - lo)
  let wantMin = lo - span0 * 0.10
  let wantMax = hi + span0 * 0.22
  if needSnap
    g_tj.minY = wantMin
    g_tj.maxY = wantMax
  else
    let ks = 1.0 - exp(-dt * 7.0)
    g_tj.minY += (wantMin - g_tj.minY) * ks
    g_tj.maxY += (wantMax - g_tj.maxY) * ks
  let minY = g_tj.minY
  let spanY = max(10.0, g_tj.maxY - g_tj.minY)

  let x0 = ox + (ctx |> hdpx(12.0))
  let x1 = ox + W - (ctx |> hdpx(14.0))
  let y0 = oy + (ctx |> hdpx(22.0))
  let y1 = oy + H - (ctx |> hdpx(18.0))
  let pw = x1 - x0
  let ph = y1 - y0

  let fontId = data.fontId >= 0 ? data.fontId : get_font_id("hud")
  let fontSz = data.fontSize > 6 ? data.fontSize : 11
  var fctx : StdGuiFontContext
  get_font_context(fctx, fontId, 0, 0, fontSz)
  ctx |> set_font(fontId, 0, 0)
  ctx |> set_font_ht(fontSz)

  var seg : array<float2>
  seg |> resize(2)
  var quad4 : array<float2>
  quad4 |> resize(4)

  // ---- range grid -------------------------------------------------------------------
  let R = max(1.0, data.horizR)
  var stepM = 100.0
  if R > 4500.0
    stepM = 1000.0
  elif R > 2200.0
    stepM = 500.0
  elif R > 1100.0
    stepM = 250.0
  elif R > 550.0
    stepM = 200.0
  let inkFaint = tj_col(150.0, 166.0, 186.0, 0.55)
  var gm = stepM
  while gm < R - stepM * 0.35
    let gx = x0 + pw * (gm / R)
    seg[0] = float2(gx, y0 - (ctx |> hdpx(6.0)))
    seg[1] = float2(gx, y1)
    ctx |> render_line_aa(seg, false, px1, float2(0.0, 0.0), tj_add(255.0, 255.0, 255.0, 0.05))
    tj_text(ctx, fctx, gx, y1 + (ctx |> hdpx(2.0)), "{int(gm)}", inkFaint, 0.5)
    gm += stepM
  // muzzle-altitude datum
  let datumY = y1 - clamp((data.startY - minY) / spanY, 0.0, 1.0) * ph
  ctx |> render_line_dashed(float2(x0, datumY), float2(x1, datumY), px1 * 3.0, px1 * 4.0, px1, tj_add(140.0, 200.0, 255.0, 0.10))

  // ---- terrain cross-section (full 31 segments matching outline) ------------------
  let terrFill = tj_col(30.0, 46.0, 46.0, 0.92)
  let hardFill = tj_col(58.0, 68.0, 86.0, 0.82)
  for ti in range(31)
    let tj = ti + 1
    let fa = float(ti) / 31.0
    let fb = float(tj) / 31.0
    let xa = x0 + pw * fa
    let xb = x0 + pw * fb
    let ya = y1 - clamp((data.terr[ti] - minY) / spanY, 0.0, 1.0) * ph
    let yb = y1 - clamp((data.terr[tj] - minY) / spanY, 0.0, 1.0) * ph
    quad4[0] = float2(xa, ya)
    quad4[1] = float2(xb, yb)
    quad4[2] = float2(xb, y1 + (ctx |> hdpx(2.0)))
    quad4[3] = float2(xa, y1 + (ctx |> hdpx(2.0)))
    ctx |> render_poly(quad4, terrFill)
    let ha = data.hard[ti]
    let hb = data.hard[tj]
    if ha > data.terr[ti] + 0.6 || hb > data.terr[tj] + 0.6
      let yha = y1 - clamp((max(ha, data.terr[ti]) - minY) / spanY, 0.0, 1.0) * ph
      let yhb = y1 - clamp((max(hb, data.terr[tj]) - minY) / spanY, 0.0, 1.0) * ph
      quad4[0] = float2(xa, yha)
      quad4[1] = float2(xb, yhb)
      quad4[2] = float2(xb, yb)
      quad4[3] = float2(xa, ya)
      ctx |> render_poly(quad4, hardFill)
  var edge : array<float2>
  edge |> resize(32)
  for i in range(32)
    edge[i] = float2(x0 + pw * (float(i) / 31.0), y1 - clamp((data.terr[i] - minY) / spanY, 0.0, 1.0) * ph)
  ctx |> render_line_aa(edge, false, px1 * 1.2, float2(0.0, 0.0), tj_col(96.0, 140.0, 124.0, 0.85))
  for i in range(32)
    edge[i] = float2(x0 + pw * (float(i) / 31.0), y1 - clamp((max(data.hard[i], data.terr[i]) - minY) / spanY, 0.0, 1.0) * ph)
  ctx |> render_line_aa(edge, false, px1, float2(0.0, 0.0), tj_col(150.0, 168.0, 196.0, 0.55))

  // ---- trajectory -------------------------------------------------------------------
  let blocked = data.arcStatus == 1 || data.arcStatus == 4 || data.arcStatus == 5 || data.arcStatus == 6
  let arcR = blocked ? 255.0 : 56.0
  let arcG = blocked ? 90.0 : 232.0
  let arcB = blocked ? 101.0 : 160.0
  let reveal = tj_ease((now - g_tj.revealAt) / 0.65)
  let nArc = 32
  var arc : array<float2>
  arc |> resize(nArc + 1)
  for i in range(nArc + 1)
    let f = float(i) / float(nArc)
    let posF = f * 23.0
    let i0 = clamp(int(floor(posF)), 0, 23)
    let i1 = min(23, i0 + 1)
    let fr = posF - float(i0)
    let yv = disp[i0] + (disp[i1] - disp[i0]) * fr
    arc[i] = float2(x0 + pw * f, y1 - clamp((yv - minY) / spanY, 0.0, 1.0) * ph)
  // revealed sub-polyline (reuses single tmpArc buffer; skips copy when reveal >= 1.0)
  let revN = clamp(int(reveal * float(nArc)), 1, nArc)
  let partialReveal = revN < nArc
  var revEndPt = arc[revN]
  if partialReveal
    let rf = reveal * float(nArc) - float(revN)
    revEndPt = arc[revN] + (arc[revN + 1] - arc[revN]) * clamp(rf, 0.0, 1.0)
  var tmpArc : array<float2>
  if partialReveal
    tmpArc |> resize(revN + 1)
    for i in range(revN)
      tmpArc[i] = arc[i]
    tmpArc[revN] = revEndPt
    ctx |> render_line_aa(tmpArc, false, px1 * 7.0, float2(0.0, 0.0), tj_add(arcR, arcG, arcB, 0.10))
    ctx |> render_line_aa(tmpArc, false, px1 * 3.4, float2(0.0, 0.0), tj_add(arcR, arcG, arcB, 0.16))
  else
    ctx |> render_line_aa(arc, false, px1 * 7.0, float2(0.0, 0.0), tj_add(arcR, arcG, arcB, 0.10))
    ctx |> render_line_aa(arc, false, px1 * 3.4, float2(0.0, 0.0), tj_add(arcR, arcG, arcB, 0.16))
  if blocked && data.blockFrac > 0.02 && data.blockFrac < 0.98
    let bIdx = clamp(int(data.blockFrac * float(nArc)), 1, nArc)
    if bIdx < revN
      tmpArc |> resize(bIdx + 1)
      for i in range(bIdx + 1)
        tmpArc[i] = arc[i]
      ctx |> render_line_aa(tmpArc, false, px1 * 1.9, float2(0.0, 0.0), tj_col(arcR, arcG, arcB, 1.0))
      let restLen = revN - bIdx + 1
      tmpArc |> resize(restLen)
      for i in range(bIdx, revN)
        tmpArc[i - bIdx] = arc[i]
      tmpArc[restLen - 1] = revEndPt
      ctx |> render_line_aa(tmpArc, false, px1 * 1.4, float2(0.0, 0.0), tj_col(arcR, arcG, arcB, 0.35))
    elif partialReveal
      ctx |> render_line_aa(tmpArc, false, px1 * 1.9, float2(0.0, 0.0), tj_col(arcR, arcG, arcB, 1.0))
    else
      ctx |> render_line_aa(arc, false, px1 * 1.9, float2(0.0, 0.0), tj_col(arcR, arcG, arcB, 1.0))
  elif partialReveal
    ctx |> render_line_aa(tmpArc, false, px1 * 1.9, float2(0.0, 0.0), tj_col(arcR, arcG, arcB, 1.0))
  else
    ctx |> render_line_aa(arc, false, px1 * 1.9, float2(0.0, 0.0), tj_col(arcR, arcG, arcB, 1.0))
  // reveal head spark
  if reveal < 1.0
    ctx |> render_ellipse_aa(revEndPt, float2(px1 * 5.0, px1 * 5.0), 0.0, E3DCOLOR(0x00000000), tj_add(arcR, arcG, arcB, 0.35))
    ctx |> render_ellipse_aa(revEndPt, float2(px1 * 2.0, px1 * 2.0), 0.0, E3DCOLOR(0x00000000), tj_col(255.0, 255.0, 255.0, 1.0))

  let fade = clamp((reveal - 0.55) / 0.45, 0.0, 1.0)

  // ---- apex callout -------------------------------------------------------------------
  var apexI = 0
  for i in range(nArc + 1)
    if arc[i].y < arc[apexI].y
      apexI = i
  if fade > 0.01 && apexI > 1 && apexI < nArc - 1
    let ap = arc[apexI]
    let chordY = arc[0].y + (arc[nArc].y - arc[0].y) * (float(apexI) / float(nArc))
    let bulgePx = chordY - ap.y
    if bulgePx >= (ctx |> hdpx(8.0)) && data.apexRelM >= 2.0
      let apexBase = min(y1, datumY)
      ctx |> render_line_dashed(float2(ap.x, ap.y + (ctx |> hdpx(4.0))), float2(ap.x, apexBase), px1 * 2.0, px1 * 3.0, px1, tj_add(arcR, arcG, arcB, 0.28 * fade))
      let dr = ctx |> hdpx(3.2)
      quad4[0] = float2(ap.x, ap.y - dr)
      quad4[1] = float2(ap.x + dr, ap.y)
      quad4[2] = float2(ap.x, ap.y + dr)
      quad4[3] = float2(ap.x - dr, ap.y)
      ctx |> render_poly(quad4, tj_col(255.0, 255.0, 255.0, 0.95 * fade))
      let apTxtY = max(oy + px1 * 2.0, ap.y - float(fontSz) - (ctx |> hdpx(6.0)))
      tj_text(ctx, fctx, ap.x, apTxtY, "+{int(floor(data.apexRelM + 0.5))}m", tj_col(210.0, 222.0, 236.0, 0.95 * fade), 0.5)
    else
      let mp = arc[nArc / 2]
      let flatLbl = data.apexRelM >= 1.0 ? "+{int(floor(data.apexRelM + 0.5))}m" : "平射"
      let mpTxtY = max(oy + px1 * 2.0, mp.y - float(fontSz) - (ctx |> hdpx(6.0)))
      tj_text(ctx, fctx, mp.x, mpTxtY, flatLbl, tj_col(196.0, 214.0, 232.0, 0.88 * fade), 0.5)

  // ---- muzzle: hull + barrel aligned with the departure angle ------------------------
  let m0 = arc[0]
  let m1 = arc[1]
  var dx = m1.x - m0.x
  var dy = m1.y - m0.y
  let dl = max(0.001, sqrt(dx * dx + dy * dy))
  dx /= dl
  dy /= dl
  let barrel = ctx |> hdpx(12.0)
  seg[0] = m0
  seg[1] = float2(m0.x + dx * barrel, m0.y + dy * barrel)
  ctx |> render_line_aa(seg, false, px1 * 2.0, float2(0.0, 0.0), tj_col(74.0, 227.0, 255.0, 1.0))
  ctx |> render_rectangle_aa(float2(m0.x - (ctx |> hdpx(6.0)), m0.y - (ctx |> hdpx(1.5))), float2(m0.x + (ctx |> hdpx(6.0)), m0.y + (ctx |> hdpx(3.5))), px1, tj_col(74.0, 227.0, 255.0, 1.0), tj_col(14.0, 46.0, 58.0, 0.95))

  // ---- target + impact angle wedge (guarded for flat/uphill fast shots) --------------
  let tp = arc[nArc]
  let tq = arc[nArc - 2]
  let backAng = atan2(tq.y - tp.y, tq.x - tp.x)
  let wedgeR = ctx |> hdpx(18.0)
  if fade > 0.01
    let lblY = clamp(tp.y - float(fontSz) - (ctx |> hdpx(4.0)), oy + px1 * 2.0, y1 - float(fontSz))
    if data.impactDeg >= 2.0 && tq.y < tp.y - px1
      var fan : array<float2>
      fan |> resize(10)
      fan[0] = tp
      let aStart = -TJ_PI
      let aEnd = clamp(backAng, -TJ_PI, -0.5 * TJ_PI)
      for i in range(9)
        let a = aStart + (aEnd - aStart) * (float(i) / 8.0)
        fan[i + 1] = float2(tp.x + cos(a) * wedgeR, tp.y + sin(a) * wedgeR)
      ctx |> render_poly(fan, tj_col(255.0, 202.0, 75.0, 0.16 * fade))
      seg[0] = tp
      seg[1] = float2(tp.x - wedgeR * 1.25, tp.y)
      ctx |> render_line_aa(seg, false, px1, float2(0.0, 0.0), tj_col(255.0, 202.0, 75.0, 0.55 * fade))
      tj_text(ctx, fctx, tp.x - wedgeR * 1.35, lblY, "{int(floor(data.impactDeg + 0.5))}°", tj_col(255.0, 214.0, 120.0, 0.95 * fade), 1.0)
    else
      tj_text(ctx, fctx, tp.x - (ctx |> hdpx(9.0)), lblY, "平射", tj_col(255.0, 214.0, 120.0, 0.85 * fade), 1.0)
  let tr = ctx |> hdpx(4.6)
  quad4[0] = float2(tp.x, tp.y - tr)
  quad4[1] = float2(tp.x + tr, tp.y)
  quad4[2] = float2(tp.x, tp.y + tr)
  quad4[3] = float2(tp.x - tr, tp.y)
  ctx |> render_poly(quad4, tj_col(255.0, 202.0, 75.0, 1.0))
  ctx |> render_line_aa(quad4, true, px1, float2(0.0, 0.0), tj_col(255.0, 240.0, 200.0, 1.0))

  // ---- obstruction marker --------------------------------------------------------
  if blocked && data.blockFrac > 0.02 && data.blockFrac < 0.98
    let bI = clamp(int(data.blockFrac * float(nArc)), 0, nArc)
    let bp = arc[bI]
    let pul = 0.5 + 0.5 * sin(now * 6.0)
    let br = (ctx |> hdpx(6.0)) + (ctx |> hdpx(3.0)) * pul
    ctx |> render_ellipse_aa(bp, float2(br, br), px1 * 1.4, tj_col(255.0, 90.0, 101.0, 0.5 + 0.5 * pul), E3DCOLOR(0x00000000))
    let xr = ctx |> hdpx(3.5)
    seg[0] = float2(bp.x - xr, bp.y - xr)
    seg[1] = float2(bp.x + xr, bp.y + xr)
    ctx |> render_line_aa(seg, false, px1 * 1.8, float2(0.0, 0.0), tj_col(255.0, 90.0, 101.0, 1.0))
    seg[0] = float2(bp.x - xr, bp.y + xr)
    seg[1] = float2(bp.x + xr, bp.y - xr)
    ctx |> render_line_aa(seg, false, px1 * 1.8, float2(0.0, 0.0), tj_col(255.0, 90.0, 101.0, 1.0))

  // ---- shells in flight: extrapolated at 144Hz via 50ms-lookahead velocity --------
  for si in range(data.shellCnt)
    let totT = max(0.05, data.stf[si] > 0.02 ? data.stf[si] : data.tof)
    let f0 = clamp(data.sf[si], 0.0, 1.0)
    let hit = data.sh[si]
    let elapNow = data.sel[si] + sinceShell
    let etaNow = totT - elapNow
    let f = elapNow >= totT ? 1.0 : clamp(f0 + data.sr[si] * sinceShell, 0.0, 1.0)
    let posF = clamp(f, 0.0, 1.0) * 23.0
    let i0 = clamp(int(floor(posF)), 0, 23)
    let i1 = min(23, i0 + 1)
    let curveYAtF = disp[i0] + (disp[i1] - disp[i0]) * (posF - float(i0))
    let useRealY = data.hasSy[si]
    let dyOff = useRealY ? (data.sy[si] - curveYAtF) : 0.0
    let shellY = useRealY ? data.sy[si] : curveYAtF
    let hx = x0 + pw * f
    let hy = y1 - clamp((shellY - minY) / spanY, 0.0, 1.0) * ph
    let sR = hit ? 56.0 : 255.0
    let sG = hit ? 232.0 : 202.0
    let sB = hit ? 160.0 : 75.0
    if etaNow > -0.05 && f < 0.999
      // speed-scaled fading comet trail (keeps fast <1s APFSDS shells unmistakably readable!)
      let stepF = clamp(0.022 / max(0.35, totT), 0.012, 0.045)
      var prevPt = float2(hx, hy)
      for tk in range(6)
        let tf = max(0.0, f - stepF * float(tk + 1))
        let tPos = clamp(tf, 0.0, 1.0) * 23.0
        let j0 = clamp(int(floor(tPos)), 0, 23)
        let j1 = min(23, j0 + 1)
        let baseTy = disp[j0] + (disp[j1] - disp[j0]) * (tPos - float(j0))
        let offW = (f > 0.02) ? clamp(tf / f, 0.0, 1.0) : 1.0
        let ty = baseTy + dyOff * offW
        let pt = float2(x0 + pw * tf, y1 - clamp((ty - minY) / spanY, 0.0, 1.0) * ph)
        seg[0] = prevPt
        seg[1] = pt
        ctx |> render_line_aa(seg, false, px1 * (2.8 - 0.32 * float(tk)), float2(0.0, 0.0), tj_add(sR, sG, sB, 0.90 - 0.13 * float(tk)))
        prevPt = pt
      ctx |> render_ellipse_aa(float2(hx, hy), float2(px1 * 6.0, px1 * 6.0), 0.0, E3DCOLOR(0x00000000), tj_add(sR, sG, sB, 0.34))
      ctx |> render_ellipse_aa(float2(hx, hy), float2(px1 * 2.6, px1 * 2.6), 0.0, E3DCOLOR(0x00000000), tj_col(255.0, 255.0, 255.0, 1.0))
      let etaTxt = hit ? "命中" : "{int(max(0.0, etaNow))}.{int(max(0.0, etaNow) * 10.0) % 10}s"
      let lblY = max(oy + px1 * 2.0, hy - float(fontSz) - (ctx |> hdpx(7.0)))
      tj_text(ctx, fctx, hx, lblY, etaTxt, tj_col(sR, sG, sB, 1.0), 0.5)
    elif etaNow > -0.60
      // impact burst at the target
      let e = clamp(-etaNow / 0.60, 0.0, 1.0)
      let rad = (ctx |> hdpx(4.0)) + (ctx |> hdpx(16.0)) * tj_ease(e)
      ctx |> render_ellipse_aa(tp, float2(rad, rad), px1 * 1.6, tj_add(sR, sG, sB, 0.9 * (1.0 - e)), E3DCOLOR(0x00000000))
