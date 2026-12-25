require darg
require DagorStdGuiRender
require DagorMath
require DagorDataBlock
require math
require strings
require app
require Unit
require HeroManager
require IGroundModel
require Weapon
require WTCamera
require RadarHud
require hud
require Mission
require ecs

// =========================================================================
// AEGIS INFORMATIONIZED ARTILLERY COMMAND SYSTEM (autonomous_fcs_computer v2.0.0)
// Module 4: 144Hz Hardware Anti-Aliased GPU Canvas (ZERO find_query!)
//   1. draw_afcs_world : World enemy tags + 3D intercept pip + last impact ring
//   2. draw_afcs_mmap  : Full M-Map spotting + turret threat vectors + moving-target
//                        intercept track + live flying shells with ETA + nav route
// =========================================================================

let AFCS_PI = 3.14159265
let AFCS_DEG2RAD = 0.0174532925

let RGB_CORAL  = 0x00FF5A65u
let RGB_VIOLET = 0x00BC92FFu
let RGB_AMBER  = 0x00FFCA4Bu
let RGB_YELLOW = 0x00FFD24Au
let RGB_CYAN   = 0x004AE3FFu
let RGB_MINT   = 0x0038E8A0u
let RGB_WHITE  = 0x00F6F9FCu

let COL_NONE     = E3DCOLOR(0x00000000)
let COL_CORAL    = E3DCOLOR(0xE8E85260)
let COL_AMBER    = E3DCOLOR(0xFFFFCA4B)
let COL_YELLOW   = E3DCOLOR(0xFAFFD24A)
let COL_CYAN     = E3DCOLOR(0xFA48DEF9)
let COL_MINT     = E3DCOLOR(0xFA37E39C)
let COL_WHITE    = E3DCOLOR(0xFAF1F4F7)
let COL_SHADOW   = E3DCOLOR(0xD4000000)
let COL_PILL_BG  = E3DCOLOR(0xD0080B10)
let COL_PILL_RIM = E3DCOLOR(0x1E1E1E1E)

// 100% pure POD struct (only bool/int/float)
struct AfcsCanvasParams
  enabled : bool = true
  mapSpot : bool = true
  worldEsp : bool = true
  lockedEid : int = 0
  aimActive : bool = false
  navActive : bool = false
  fireMode : int = 2
  showAir : bool = true
  arcStatus : int = 0
  aimValid : bool = false
  aimX : float = 0.0
  aimY : float = 0.0
  aimZ : float = 0.0
  leadOffX : float = 0.0
  leadOffY : float = 0.0
  leadOffZ : float = 0.0
  gunErrDeg : float = 99.0
  tableDist : float = 0.0
  tof : float = 0.0
  tgtSpdKmh : float = 0.0
  hasBest : bool = false
  bestX : float = 0.0
  bestZ : float = 0.0
  navGoalX : float = 0.0
  navGoalZ : float = 0.0
  impValid : bool = false
  impX : float = 0.0
  impY : float = 0.0
  impZ : float = 0.0
  impAlongM : float = 0.0
  impCrossM : float = 0.0
  impHit : bool = false
  fly0Valid : bool = false
  fly0X : float = 0.0
  fly0Z : float = 0.0
  fly0Eta : float = 0.0
  fly1Valid : bool = false
  fly1X : float = 0.0
  fly1Z : float = 0.0
  fly1Eta : float = 0.0
  mapValid : bool = false
  mapOx : float = 0.0
  mapOz : float = 0.0
  mapHx : float = 1.0
  mapHz : float = 0.0
  mapVx : float = 0.0
  mapVz : float = 1.0
  liveScan : bool = false
  mmapOpen : bool = false
  scanCnt : int = 0
  scanEid : int[32]
  scanSt : int[32]
  fontId : int = -1
  fontSize : int = 12
  lastEmit : float = -10.0
  lastMapEmit : float = -10.0

[export]
def setup_afcs_data(props : Properties&; var storage : AfcsCanvasParams&)
  storage.enabled = props |> getBool("enabled", true)
  storage.mapSpot = props |> getBool("mapSpot", true)
  storage.worldEsp = props |> getBool("worldEsp", true)
  storage.lockedEid = props |> getInt("lockedEid", 0)
  storage.aimActive = props |> getBool("aimActive", false)
  storage.navActive = props |> getBool("navActive", false)
  storage.fireMode = props |> getInt("fireMode", 2)
  storage.showAir = props |> getBool("showAir", true)
  storage.arcStatus = props |> getInt("arcStatus", 0)
  storage.aimValid = props |> getBool("aimValid", false)
  storage.aimX = props |> getFloat("aimX", 0.0)
  storage.aimY = props |> getFloat("aimY", 0.0)
  storage.aimZ = props |> getFloat("aimZ", 0.0)
  storage.leadOffX = props |> getFloat("leadOffX", 0.0)
  storage.leadOffY = props |> getFloat("leadOffY", 0.0)
  storage.leadOffZ = props |> getFloat("leadOffZ", 0.0)
  storage.gunErrDeg = props |> getFloat("gunErrDeg", 99.0)
  storage.tableDist = props |> getFloat("tableDist", 0.0)
  storage.tof = props |> getFloat("tof", 0.0)
  storage.tgtSpdKmh = props |> getFloat("tgtSpdKmh", 0.0)
  storage.hasBest = props |> getBool("hasBest", false)
  storage.bestX = props |> getFloat("bestX", 0.0)
  storage.bestZ = props |> getFloat("bestZ", 0.0)
  storage.navGoalX = props |> getFloat("navGoalX", 0.0)
  storage.navGoalZ = props |> getFloat("navGoalZ", 0.0)
  storage.impValid = props |> getBool("impValid", false)
  storage.impX = props |> getFloat("impX", 0.0)
  storage.impY = props |> getFloat("impY", 0.0)
  storage.impZ = props |> getFloat("impZ", 0.0)
  storage.impAlongM = props |> getFloat("impAlongM", 0.0)
  storage.impCrossM = props |> getFloat("impCrossM", 0.0)
  storage.impHit = props |> getBool("impHit", false)
  storage.fly0Valid = props |> getBool("fly0Valid", false)
  storage.fly0X = props |> getFloat("fly0X", 0.0)
  storage.fly0Z = props |> getFloat("fly0Z", 0.0)
  storage.fly0Eta = props |> getFloat("fly0Eta", 0.0)
  storage.fly1Valid = props |> getBool("fly1Valid", false)
  storage.fly1X = props |> getFloat("fly1X", 0.0)
  storage.fly1Z = props |> getFloat("fly1Z", 0.0)
  storage.fly1Eta = props |> getFloat("fly1Eta", 0.0)
  storage.mapValid = props |> getBool("mapValid", false)
  storage.mapOx = props |> getFloat("mapOx", 0.0)
  storage.mapOz = props |> getFloat("mapOz", 0.0)
  storage.mapHx = props |> getFloat("mapHx", 1.0)
  storage.mapHz = props |> getFloat("mapHz", 0.0)
  storage.mapVx = props |> getFloat("mapVx", 0.0)
  storage.mapVz = props |> getFloat("mapVz", 1.0)
  storage.liveScan = props |> getBool("liveScan", false)
  storage.mmapOpen = props |> getBool("mmapOpen", false)
  storage.scanCnt = clamp(props |> getInt("scanCnt", 0), 0, 32)
  for i in range(storage.scanCnt)
    storage.scanEid[i] = props |> getInt("se{i}", 0)
    storage.scanSt[i] = props |> getInt("ss{i}", 0)
  storage.fontId = props |> getFontId()
  storage.fontSize = props |> getInt("fontSize", 12)

def private afcs_lookup_scan(data : AfcsCanvasParams& const; eidInt : int) : int
  if !data.liveScan
    return 0
  for i in range(data.scanCnt)
    if data.scanEid[i] == eidInt
      return data.scanSt[i]
  return 0

def private afcs_c_finite3(v : float3) : bool
  return v.x == v.x && v.y == v.y && v.z == v.z && abs(v.x) < 1000000.0 && abs(v.y) < 1000000.0 && abs(v.z) < 1000000.0

def private afcs_world_to_screen(wPos : float3; rpos : float2; scX : float; scY : float; var outSp : float2&) : bool
  var raw = float2(0.0, 0.0)
  if !world_to_screen(wPos, raw)
    return false
  outSp = float2(rpos.x + raw.x * scX, rpos.y + raw.y * scY)
  return true

def private afcs_unit_center_world(u : Unit? const implicit; isAir : bool) : float3
  if u == null
    return float3(0.0, 0.0, 0.0)
  let bb = u.boundingBox
  let bMin = bb.boxMin
  let bMax = bb.boxMax
  if afcs_c_finite3(bMin) && afcs_c_finite3(bMax) && bMax.x > bMin.x + 0.2 && bMax.y > bMin.y + 0.2 && bMax.z > bMin.z + 0.2
    let cx = clamp(0.5 * (bMin.x + bMax.x), -6.0, 6.0)
    let cz = clamp(0.5 * (bMin.z + bMax.z), -6.0, 6.0)
    var cy = 0.0
    if isAir
      if u.isHelicopter
        cy = 0.5 * (clamp(bMin.y, -1.5, 0.5) + clamp(bMax.y, 0.4, 2.8))
      else
        cy = 0.5 * (clamp(bMin.y, -2.5, 0.5) + clamp(bMax.y, 0.2, 2.8))
    else
      cy = 0.5 * (clamp(bMin.y, -0.3, 0.5) + clamp(bMax.y, 1.1, 3.4))
    let wCenter = u.unitTm * float3(cx, cy, cz)
    if afcs_c_finite3(wCenter) && length_sq(wCenter - u.pos) < 100.0
      return wCenter
  let basePos = afcs_c_finite3(u.unitTm[3]) ? u.unitTm[3] : u.pos
  return basePos + float3(0.0, isAir ? 0.0 : 1.35, 0.0)

def private afcs_rgba(rgb : uint; alpha01 : float) : E3DCOLOR
  // premultiplied alpha (daRg GUI blends PREMULTIPLIED)
  let al = clamp(alpha01, 0.0, 1.0)
  let a = uint(al * 255.0)
  let r = uint(float((rgb >> 16u) & 0xFFu) * al)
  let g = uint(float((rgb >> 8u) & 0xFFu) * al)
  let b = uint(float(rgb & 0xFFu) * al)
  return E3DCOLOR((a << 24u) | (r << 16u) | (g << 8u) | b)

def private afcs_draw_brackets(var ctx : GuiContext&; var buf3 : array<float2>&; cx : float; cy : float; half : float; lip : float; lw : float; col : E3DCOLOR)
  let l = cx - half
  let r = cx + half
  let t = cy - half
  let b = cy + half
  buf3[0] = float2(l, t + lip)
  buf3[1] = float2(l, t)
  buf3[2] = float2(l + lip, t)
  ctx |> render_line_aa(buf3, false, lw, float2(0.0, 0.0), col)
  buf3[0] = float2(r - lip, t)
  buf3[1] = float2(r, t)
  buf3[2] = float2(r, t + lip)
  ctx |> render_line_aa(buf3, false, lw, float2(0.0, 0.0), col)
  buf3[0] = float2(r, b - lip)
  buf3[1] = float2(r, b)
  buf3[2] = float2(r - lip, b)
  ctx |> render_line_aa(buf3, false, lw, float2(0.0, 0.0), col)
  buf3[0] = float2(l + lip, b)
  buf3[1] = float2(l, b)
  buf3[2] = float2(l, b - lip)
  ctx |> render_line_aa(buf3, false, lw, float2(0.0, 0.0), col)

def private afcs_world_to_uv(wx : float; wz : float;
                             ox : float; oz : float;
                             hx : float; hz : float;
                             vx : float; vz : float;
                             det : float;
                             var outU : float&; var outV : float&) : bool
  let dx = wx - ox
  let dz = wz - oz
  outU = (dx * vz - dz * vx) / det
  outV = (hx * dz - hz * dx) / det
  return outU >= 0.0 && outU <= 1.0 && outV >= 0.0 && outV <= 1.0

def private afcs_draw_seg_ring(var ctx : GuiContext&; center : float2; radius : float;
                               baseAng : float; arcSpan : float; lw : float; col : E3DCOLOR)
  let halfSpan = arcSpan * 0.5
  let rVec = float2(radius, radius)
  for q in range(4)
    let aMid = baseAng + float(q) * (AFCS_PI * 0.5)
    ctx |> render_sector_aa(center, rVec, float2(aMid - halfSpan, aMid + halfSpan), lw, col, COL_NONE)

def private afcs_draw_diamond(var ctx : GuiContext&; var buf4 : array<float2>&; cx : float; cy : float; r : float; lw : float; col : E3DCOLOR)
  buf4[0] = float2(cx, cy - r)
  buf4[1] = float2(cx + r, cy)
  buf4[2] = float2(cx, cy + r)
  buf4[3] = float2(cx - r, cy)
  ctx |> render_line_aa(buf4, true, lw, float2(0.0, 0.0), col)

def private afcs_draw_side_ticks(var ctx : GuiContext&; var buf4 : array<float2>&; cx : float; cy : float;
                                 hw : float; hh : float; lip : float; lw : float; col : E3DCOLOR)
  let l = cx - hw
  let r = cx + hw
  let t = cy - hh
  let b = cy + hh
  buf4[0] = float2(l + lip, t)
  buf4[1] = float2(l, t)
  buf4[2] = float2(l, b)
  buf4[3] = float2(l + lip, b)
  ctx |> render_line_aa(buf4, false, lw, float2(0.0, 0.0), col)
  buf4[0] = float2(r - lip, t)
  buf4[1] = float2(r, t)
  buf4[2] = float2(r, b)
  buf4[3] = float2(r - lip, b)
  ctx |> render_line_aa(buf4, false, lw, float2(0.0, 0.0), col)

def private afcs_draw_hull(var ctx : GuiContext&; var buf4 : array<float2>&; cx : float; cy : float;
                           hx : float; hy : float; halfL : float; halfW : float;
                           lw : float; strokeCol : E3DCOLOR; fillCol : E3DCOLOR)
  let rx = -hy
  let ry = hx
  buf4[0] = float2(cx + hx * halfL - rx * halfW, cy + hy * halfL - ry * halfW)
  buf4[1] = float2(cx + hx * halfL + rx * halfW, cy + hy * halfL + ry * halfW)
  buf4[2] = float2(cx - hx * halfL + rx * halfW, cy - hy * halfL + ry * halfW)
  buf4[3] = float2(cx - hx * halfL - rx * halfW, cy - hy * halfL - ry * halfW)
  ctx |> render_poly(buf4, fillCol)
  ctx |> render_line_aa(buf4, true, lw, float2(0.0, 0.0), strokeCol)

def private afcs_draw_pill(var ctx : GuiContext&; fctx : StdGuiFontContext;
                           cx : float; topY : float; txt : string; col : E3DCOLOR; drawBg : bool)
  if length(txt) == 0
    return
  let box = get_str_bbox(txt, length(txt), fctx)
  let w = box.width.x
  let h = box.width.y
  let x = cx - w * 0.5
  if drawBg
    let padX = ctx |> hdpx(6.0)
    let padY = ctx |> hdpx(2.5)
    let rimW = ctx |> hdpx(0.9)
    ctx |> render_rectangle_aa(float2(x - padX, topY - padY), float2(x + w + padX, topY + h + padY), rimW, COL_PILL_RIM, COL_PILL_BG)
    let barW = ctx |> hdpx(2.0)
    ctx |> render_rectangle_aa(float2(x - padX, topY - padY), float2(x - padX + barW, topY + h + padY), 0.0, COL_NONE, col)
  ctx |> set_color(COL_SHADOW)
  ctx |> goto_xy(x + 1.0, topY + h + 1.0)
  ctx |> draw_str_scaled(1.0, txt, length(txt))
  ctx |> set_color(col)
  ctx |> goto_xy(x, topY + h)
  ctx |> draw_str_scaled(1.0, txt, length(txt))

// =========================================================================
// 1. 144Hz World Symbology + Live Bullet/Count Probe Emitter
// =========================================================================
[export, unused_argument(rstate)]
def draw_afcs_world(var ctx : GuiContext&; rdata : ElemRenderData& const; rstate : RenderState& const; var data : AfcsCanvasParams&)
  let hero = get_controlled_hero()
  if hero == null || hero.isDelayed || !hero.isAlive
    return
  if as_gm(hero) == null || !afcs_c_finite3(hero.pos)
    return

  let px1  = ctx |> hdpx(1.0)
  let px11 = ctx |> hdpx(1.1)
  let px16 = ctx |> hdpx(1.6)
  let px18 = ctx |> hdpx(1.8)
  let px22 = ctx |> hdpx(2.2)
  let px3  = ctx |> hdpx(3.0)
  let px4  = ctx |> hdpx(4.0)
  let px45 = ctx |> hdpx(4.5)
  let px55 = ctx |> hdpx(5.5)
  let px6  = ctx |> hdpx(6.0)
  let px11b = ctx |> hdpx(11.0)
  let px14b = ctx |> hdpx(14.0)
  let px28 = ctx |> hdpx(28.0)

  let now = float(get_total_time())
  let breathe = sin(now * 2.8)
  let doDraw = data.enabled && data.worldEsp && !data.mmapOpen
  let shouldEmit = (now < data.lastEmit || (now - data.lastEmit) >= 0.20)
  let app = get_app()
  let cam = (app != null && app.flightControlMode != null) ? app.flightControlMode.cameraControl.cur : null
  let isSightCam = cam != null && (cam.camtype == FlightCameraType.FLIGHT_CAMERA_TYPE_TURRET_VIRTUAL_FPS || cam.camtype == FlightCameraType.FLIGHT_CAMERA_TYPE_COMMANDER_VIEW)
  let scrCenter = rdata.pos + rdata.size * 0.5
  let sightFov = isSightCam ? max(0.3, cam.viewData.fov) : 1.0
  let sightMaxCone = clamp(atan(1.0 / sightFov) * 0.55, 0.035, 0.22)
  let sightConePx = isSightCam ? clamp(tan(sightMaxCone) * sightFov * (rdata.size.y * 0.5), 40.0, rdata.size.y * 0.48) : 0.0

  var wtsScaleX = 1.0
  var wtsScaleY = 1.0
  if doDraw
    let camPos = get_camera_orig_pos()
    let rawCamDir = get_camera_orig_dir()
    if afcs_c_finite3(camPos) && afcs_c_finite3(rawCamDir) && length_sq(rawCamDir) > 0.01
      var rawCtr = float2(0.0, 0.0)
      if world_to_screen(camPos + normalize(rawCamDir) * 100000.0, rawCtr) && rawCtr.x > 64.0 && rawCtr.y > 64.0
        let sx = (rdata.size.x * 0.5) / rawCtr.x
        let sy = (rdata.size.y * 0.5) / rawCtr.y
        if sx >= 0.25 && sx <= 4.0 && sy >= 0.25 && sy <= 4.0
          wtsScaleX = sx
          wtsScaleY = sy

  var bName = ""
  var bType = ""
  if shouldEmit && hero.weap != null && hero.curWeapon != null
    let gun = as_gun(hero.curWeapon)
    if gun != null && gun.properties != null && length(gun.properties.bulletSets) > 0 && length(gun.currentBulletSet.bullet) > 0
      let b0 = gun.currentBulletSet.bullet[0]
      if b0 != null
        bName = "{b0.getName}"
        bType = "{b0.getType}"

  let fontId = data.fontId >= 0 ? data.fontId : get_font_id("hud")
  let fontSz = data.fontSize > 6 ? data.fontSize : 12
  var fctx : StdGuiFontContext
  var tick3 : array<float2>
  var tick4 : array<float2>
  var poly4 : array<float2>
  if doDraw
    get_font_context(fctx, fontId, 0, 0, fontSz)
    ctx |> set_font(fontId, 0, 0)
    ctx |> set_font_ht(fontSz)
    tick3 |> resize(3)
    tick4 |> resize(4)
    poly4 |> resize(4)

  let myArmy = int(hero.army)
  let heroEid = hero.eid
  let heroPos = hero.pos
  var enemyCount = 0
  var airCount = 0
  var lockedSp = float2(0.0, 0.0)
  var hasLockedSp = false
  var lockedWorld = float3(0.0, 0.0, 0.0)
  var hasLockedWorld = false
  var candSp = float2(0.0, 0.0)
  var candScore = 999999.0
  var hasCand = false

  if doDraw || shouldEmit
    get_all_units() <| $(units : array<Unit?> const#)
      for u in units
        if u == null || u.eid == heroEid || !u.isAlive || u.isDelayed
          continue
        let uArmy = int(u.army)
        if uArmy == myArmy || (uArmy != 1 && uArmy != 2)
          continue
        let isGround = u.isTank || (as_gm(u) != null && u.weap != null)
        let isAir = !isGround && (u.isHelicopter || u.isFlightModelWrap)
        if !isGround && !(data.showAir && isAir)
          continue
        let upos = u.pos
        if !afcs_c_finite3(upos)
          continue
        let dist = length(upos - heroPos)
        if dist < 2.0 || dist > 12000.0
          continue
        if isGround
          enemyCount++
        else
          airCount++

        if !doDraw
          continue
        let markW = afcs_unit_center_world(u, isAir)
        var sp = float2(0.0, 0.0)
        if !afcs_world_to_screen(markW, rdata.pos, wtsScaleX, wtsScaleY, sp)
          continue
        if sp.x < rdata.pos.x - 50.0 || sp.x > rdata.pos.x + rdata.size.x + 50.0 || sp.y < rdata.pos.y - 50.0 || sp.y > rdata.pos.y + rdata.size.y + 50.0
          continue

        let eidInt = int(uint(u.eid))
        let isLocked = data.lockedEid != 0 && eidInt == data.lockedEid
        let distI = int(floor(dist + 0.5))

        if !isLocked && isSightCam && data.lockedEid == 0 && dist >= 5.0
          let offPx = length(sp - scrCenter)
          if offPx <= sightConePx
            let cScore = isAir ? (offPx * 0.85) : offPx
            if cScore < candScore
              candScore = cScore
              candSp = sp
              hasCand = true

        if isLocked
          hasLockedSp = true
          lockedSp = sp
          hasLockedWorld = true
          lockedWorld = markW
          let blocked = data.arcStatus == 4 || data.arcStatus == 5 || data.arcStatus == 1 || data.arcStatus == 6
          let clearArc = data.arcStatus == 2 || data.arcStatus == 3
          let lockedRgb = blocked ? RGB_CORAL : (clearArc ? RGB_MINT : RGB_YELLOW)
          let rArc = px14b + px1 * breathe
          afcs_draw_brackets(ctx, tick3, sp.x, sp.y, rArc, px6, px18, afcs_rgba(lockedRgb, 0.96))
          ctx |> render_ellipse_aa(sp, float2(px1 * 1.6, px1 * 1.6), px1, afcs_rgba(lockedRgb, 1.0), afcs_rgba(lockedRgb, 1.0))
          afcs_draw_pill(ctx, fctx, sp.x, sp.y + rArc + px45, "{u.fullName} · {distI}m", afcs_rgba(lockedRgb, 0.98), true)
          var topTag = "LOCKED"
          if blocked
            topTag = "弹道受阻 · 开图看热区"
          elif data.aimActive && data.gunErrDeg <= 0.85
            topTag = "对准 {int(floor(data.tableDist + 0.5))}m OK"
          elif data.aimActive
            topTag = "自动瞄准中..."
          afcs_draw_pill(ctx, fctx, sp.x, sp.y - px28, topTag, afcs_rgba(lockedRgb, 0.96), true)
        elif isAir
          afcs_draw_diamond(ctx, poly4, sp.x, sp.y, px45, px11, afcs_rgba(RGB_VIOLET, 0.78))
          afcs_draw_pill(ctx, fctx, sp.x, sp.y + px6, "{distI}m", afcs_rgba(RGB_VIOLET, 0.85), false)
        else
          let st = afcs_lookup_scan(data, eidInt)
          let eRgb = st == 2 ? RGB_MINT : (st == 1 ? RGB_CORAL : RGB_YELLOW)
          let pAlpha = clamp(1.0 - dist / 4500.0, 0.48, 0.84)
          afcs_draw_side_ticks(ctx, tick4, sp.x, sp.y, px55, px45, px22, px11, afcs_rgba(eRgb, pAlpha))
          afcs_draw_pill(ctx, fctx, sp.x, sp.y + px6, "{distI}m", afcs_rgba(eRgb, pAlpha + 0.12), false)

  if doDraw && isSightCam && hasCand
    afcs_draw_brackets(ctx, tick3, candSp.x, candSp.y, px11b, px45, px11, afcs_rgba(RGB_WHITE, 0.78))

  if doDraw && data.lockedEid != 0 && data.aimValid
    let aimW = hasLockedWorld ? (lockedWorld + float3(data.leadOffX, data.leadOffY, data.leadOffZ)) : float3(data.aimX, data.aimY, data.aimZ)
    var asp = float2(0.0, 0.0)
    if afcs_world_to_screen(aimW, rdata.pos, wtsScaleX, wtsScaleY, asp)
      if hasLockedSp && length(asp - lockedSp) > px6
        ctx |> render_line_dashed(lockedSp, asp, px4, px3, px11, afcs_rgba(RGB_CYAN, 0.65))
      afcs_draw_diamond(ctx, poly4, asp.x, asp.y, px6, px16, COL_CYAN)
      ctx |> render_ellipse_aa(asp, float2(px18, px18), px1, COL_WHITE, COL_WHITE)

  if doDraw && data.impValid
    let impW = float3(data.impX, data.impY + 0.4, data.impZ)
    var isp = float2(0.0, 0.0)
    if afcs_world_to_screen(impW, rdata.pos, wtsScaleX, wtsScaleY, isp)
      let iCol = data.impHit ? COL_MINT : COL_AMBER
      ctx |> render_ellipse_aa(isp, float2(px6, px6), px16, iCol, COL_NONE)
      afcs_draw_diamond(ctx, poly4, isp.x, isp.y, px3, px11, COL_WHITE)
      let impLbl = data.impHit ? "命中 OK" : (data.impAlongM >= 0.0 ? "落点 远{int(floor(abs(data.impAlongM)+0.5))}m" : "落点 近{int(floor(abs(data.impAlongM)+0.5))}m")
      afcs_draw_pill(ctx, fctx, isp.x, isp.y + px6 + px3, impLbl, iCol, true)

  if shouldEmit
    data.lastEmit = now
    using() <| $(var blk : DataBlock)
      add(blk, "bulletName", bName)
      add(blk, "bulletType", bType)
      add(blk, "enemyCount", enemyCount)
      add(blk, "airCount", airCount)
      hud_notify_script("wtoffline_afcs_probe", blk)

// =========================================================================
// 2. 144Hz M-Tactical Map Informationized Artillery Command Overlay
// =========================================================================
[export, unused_argument(rstate)]
def draw_afcs_mmap(var ctx : GuiContext&; rdata : ElemRenderData& const; rstate : RenderState& const; var data : AfcsCanvasParams&)
  if !data.enabled
    return
  let hero = get_controlled_hero()
  if hero == null || !hero.isAlive || hero.isDelayed
    return
  let mapX = rdata.pos.x
  let mapY = rdata.pos.y
  let mapW = rdata.size.x
  let mapH = rdata.size.y
  if mapW < 80.0 || mapH < 80.0
    return

  let ox = data.mapOx
  let oz = data.mapOz
  let hx = data.mapHx
  let hz = data.mapHz
  let vx = data.mapVx
  let vz = data.mapVz
  let det = hx * vz - hz * vx
  if !data.mapValid || abs(det) <= 10.0
    return

  let px1  = ctx |> hdpx(1.0)
  let px12 = ctx |> hdpx(1.2)
  let px14 = ctx |> hdpx(1.4)
  let px16 = ctx |> hdpx(1.6)
  let px2  = ctx |> hdpx(2.0)
  let px3  = ctx |> hdpx(3.0)
  let px4  = ctx |> hdpx(4.0)
  let px5  = ctx |> hdpx(5.0)
  let px6  = ctx |> hdpx(6.0)
  let px7  = ctx |> hdpx(7.0)
  let px8  = ctx |> hdpx(8.0)
  let px10 = ctx |> hdpx(10.0)
  let px12b = ctx |> hdpx(12.0)
  let px18 = ctx |> hdpx(18.0)

  let fontId = data.fontId >= 0 ? data.fontId : get_font_id("hud")
  let fontSz = data.fontSize > 6 ? data.fontSize : 11
  var fctx : StdGuiFontContext
  get_font_context(fctx, fontId, 0, 0, fontSz)
  ctx |> set_font(fontId, 0, 0)
  ctx |> set_font_ht(fontSz)

  var seg2 : array<float2>
  seg2 |> resize(2)
  var poly4 : array<float2>
  poly4 |> resize(4)

  let now = float(get_total_time())
  let heroPos = hero.pos
  var heroU = 0.0
  var heroV = 0.0
  let heroOnMap = afcs_world_to_uv(heroPos.x, heroPos.z, ox, oz, hx, hz, vx, vz, det, heroU, heroV)
  let heroPt = float2(mapX + heroU * mapW, mapY + heroV * mapH)

  if data.hasBest
    var bu = 0.0
    var bv = 0.0
    if afcs_world_to_uv(data.bestX, data.bestZ, ox, oz, hx, hz, vx, vz, det, bu, bv)
      let bPt = float2(mapX + bu * mapW, mapY + bv * mapH)
      let pulseR = px8 + px2 * sin(now * 4.0)
      afcs_draw_seg_ring(ctx, bPt, pulseR, now * 0.8, 0.85, px16, COL_MINT)
      ctx |> render_ellipse_aa(bPt, float2(px3, px3), px1, COL_WHITE, COL_MINT)
      afcs_draw_pill(ctx, fctx, bPt.x, bPt.y + pulseR + px3, "推荐阵位(右键前往)", COL_MINT, true)

  if data.navActive
    var nu = 0.0
    var nv = 0.0
    if afcs_world_to_uv(data.navGoalX, data.navGoalZ, ox, oz, hx, hz, vx, vz, det, nu, nv)
      let nPt = float2(mapX + nu * mapW, mapY + nv * mapH)
      ctx |> render_ellipse_aa(nPt, float2(px7, px7), px16, COL_CYAN, afcs_rgba(RGB_CYAN, 0.16))
      afcs_draw_diamond(ctx, poly4, nPt.x, nPt.y, px4, px14, COL_WHITE)
      afcs_draw_pill(ctx, fctx, nPt.x, nPt.y + px10, "自动驾驶目标", COL_CYAN, true)

  if data.impValid
    var iu = 0.0
    var iv = 0.0
    if afcs_world_to_uv(data.impX, data.impZ, ox, oz, hx, hz, vx, vz, det, iu, iv)
      let iPt = float2(mapX + iu * mapW, mapY + iv * mapH)
      let iCol = data.impHit ? COL_MINT : COL_AMBER
      ctx |> render_ellipse_aa(iPt, float2(px6, px6), px14, iCol, afcs_rgba(data.impHit ? RGB_MINT : RGB_AMBER, 0.18))
      let iLbl = data.impHit ? "命中" : "落点"
      afcs_draw_pill(ctx, fctx, iPt.x, iPt.y + px7, iLbl, iCol, true)

  let shouldEmitEnemies = (now < data.lastMapEmit || (now - data.lastMapEmit) >= 0.15)
  var lockedPt = float2(0.0, 0.0)
  var hasLockedPt = false
  let myArmy = int(hero.army)
  let heroEid = hero.eid

  get_all_units() <| $(units : array<Unit?> const#)
    for u in units
      if u == null || u.eid == heroEid || !u.isAlive || u.isDelayed
        continue
      let uArmy = int(u.army)
      if uArmy == myArmy || (uArmy != 1 && uArmy != 2)
        continue
      let isGround = u.isTank || (as_gm(u) != null && u.weap != null)
      let isAir = !isGround && (u.isHelicopter || u.isFlightModelWrap)
      if !isGround && !(data.showAir && isAir)
        continue
      let up = u.pos
      if !afcs_c_finite3(up)
        continue

      var uNorm = 0.0
      var vNorm = 0.0
      if !afcs_world_to_uv(up.x, up.z, ox, oz, hx, hz, vx, vz, det, uNorm, vNorm)
        continue

      let eidInt = int(uint(u.eid))
      let sx = mapX + uNorm * mapW
      let sy = mapY + vNorm * mapH
      let isLocked = data.lockedEid != 0 && eidInt == data.lockedEid
      if !data.mapSpot && !isLocked
        continue

      let uFwd = u.unitTm[0]
      let fDx = ((uFwd.x * vz - uFwd.z * vx) / det) * mapW
      let fDy = ((hx * uFwd.z - hz * uFwd.x) / det) * mapH
      let fLen = sqrt(fDx * fDx + fDy * fDy)
      let dirX = fLen > 1.0e-5 ? (fDx / fLen) : 0.0
      let dirY = fLen > 1.0e-5 ? (fDy / fLen) : -1.0

      // Enemy turret-facing barrel vector + aiming-at-us threat alert!
      var turDirX = dirX
      var turDirY = dirY
      var aimingAtUs = false
      if isGround && u.weap != null && length(u.weap.turret) > 0
        let yawRad = -u.weap.turret[0].currentState.yaw * AFCS_DEG2RAD
        let uRight = normalize(cross(uFwd, u.unitTm[1]))
        let tWorld = normalize(uFwd * cos(yawRad) + uRight * sin(yawRad))
        let tDx = ((tWorld.x * vz - tWorld.z * vx) / det) * mapW
        let tDy = ((hx * tWorld.z - hz * tWorld.x) / det) * mapH
        let tLen = sqrt(tDx * tDx + tDy * tDy)
        if tLen > 1.0e-5
          turDirX = tDx / tLen
          turDirY = tDy / tLen
        let toUs = heroPos - up
        let toUsDist = length(toUs)
        if toUsDist > 15.0 && toUsDist < 1600.0
          let dotUs = dot(normalize(float3(toUs.x, 0.0, toUs.z)), normalize(float3(tWorld.x, 0.0, tWorld.z)))
          if dotUs > 0.96
            aimingAtUs = true

      if isLocked
        hasLockedPt = true
        lockedPt = float2(sx, sy)
        let blocked = data.arcStatus == 4 || data.arcStatus == 5 || data.arcStatus == 1 || data.arcStatus == 6
        let clearArc = data.arcStatus == 2 || data.arcStatus == 3
        let lRgb = blocked ? RGB_CORAL : (clearArc ? RGB_MINT : RGB_YELLOW)
        let lCol = blocked ? COL_CORAL : (clearArc ? COL_MINT : COL_YELLOW)
        afcs_draw_seg_ring(ctx, lockedPt, px12b + px1 * sin(now * 3.5), now * 0.5, 0.82, px16, afcs_rgba(lRgb, 0.96))
        if isAir
          afcs_draw_diamond(ctx, poly4, sx, sy, px6, px16, lCol)
        else
          afcs_draw_hull(ctx, poly4, sx, sy, dirX, dirY, px6, px3, px16, lCol, afcs_rgba(lRgb, 0.35))
          if aimingAtUs
            ctx |> render_line_dashed(float2(sx, sy), float2(sx + turDirX * px18, sy + turDirY * px18), px3, px2, px16, COL_CORAL)
          else
            seg2[0] = float2(sx, sy)
            seg2[1] = float2(sx + turDirX * px12b, sy + turDirY * px12b)
            ctx |> render_line_aa(seg2, false, px16, float2(0.0, 0.0), COL_WHITE)
        let dI = int(floor(length(up - heroPos) + 0.5))
        let spdI = int(floor(data.tgtSpdKmh + 0.5))
        let warnTag = aimingAtUs ? " !" : ""
        let lbl = spdI >= 4 ? "{u.fullName} · {dI}m ({spdI}km/h){warnTag}" : "{u.fullName} · {dI}m{warnTag}"
        afcs_draw_pill(ctx, fctx, sx, sy + px12b + px2, lbl, aimingAtUs ? COL_CORAL : afcs_rgba(lRgb, 0.98), true)
      elif isAir
        afcs_draw_diamond(ctx, poly4, sx, sy, px4, px12, afcs_rgba(RGB_VIOLET, 0.88))
      else
        let st = afcs_lookup_scan(data, eidInt)
        let eRgb = st == 2 ? RGB_MINT : (st == 1 ? RGB_CORAL : RGB_YELLOW)
        let eCol = st == 2 ? COL_MINT : (st == 1 ? COL_CORAL : COL_YELLOW)
        afcs_draw_hull(ctx, poly4, sx, sy, dirX, dirY, px5, px3, px14, eCol, afcs_rgba(eRgb, 0.36))
        if aimingAtUs
          ctx |> render_line_dashed(float2(sx, sy), float2(sx + turDirX * px18, sy + turDirY * px18), px3, px2, px14, COL_CORAL)
        else
          seg2[0] = float2(sx, sy)
          seg2[1] = float2(sx + turDirX * px8, sy + turDirY * px8)
          ctx |> render_line_aa(seg2, false, px12, float2(0.0, 0.0), eCol)
        let dI = int(floor(length(up - heroPos) + 0.5))
        let dLbl = aimingAtUs ? "{dI}m !" : "{dI}m"
        afcs_draw_pill(ctx, fctx, sx, sy + px7, dLbl, aimingAtUs ? COL_AMBER : afcs_rgba(eRgb, 0.92), aimingAtUs)

  if shouldEmitEnemies
    data.lastMapEmit = now
    using() <| $(var mb : DataBlock)
      var snapCount = 0
      if data.mapSpot
        get_all_units() <| $(units : array<Unit?> const#)
          for u in units
            if snapCount >= 128
              break
            if u == null || u.eid == heroEid || !u.isAlive || u.isDelayed
              continue
            let uArmy = int(u.army)
            if uArmy == myArmy || (uArmy != 1 && uArmy != 2)
              continue
            let isGround = u.isTank || (as_gm(u) != null && u.weap != null)
            let isAir = !isGround && (u.isHelicopter || u.isFlightModelWrap)
            if !isGround && !(data.showAir && isAir)
              continue
            let up = u.pos
            if !afcs_c_finite3(up)
              continue
            var uNorm = 0.0
            var vNorm = 0.0
            if !afcs_world_to_uv(up.x, up.z, ox, oz, hx, hz, vx, vz, det, uNorm, vNorm)
              continue
            add(mb, "e{snapCount}", int(uint(u.eid)))
            add(mb, "x{snapCount}", up.x)
            add(mb, "z{snapCount}", up.z)
            add(mb, "n{snapCount}", "{u.fullName}")
            add(mb, "a{snapCount}", isAir)
            snapCount++
      add(mb, "enemyCnt", snapCount)
      hud_notify_script("wtoffline_afcs_map_enemies", mb)

  // Draw Moving-Target Predicted Movement Track + Cyan Intercept Point + Hero Firing Line!
  var interceptPt = lockedPt
  var hasIntercept = hasLockedPt
  if hasLockedPt && data.aimValid
    var au = 0.0
    var av = 0.0
    if afcs_world_to_uv(data.aimX, data.aimZ, ox, oz, hx, hz, vx, vz, det, au, av)
      let aPt = float2(mapX + au * mapW, mapY + av * mapH)
      if length(aPt - lockedPt) > px6
        ctx |> render_line_dashed(lockedPt, aPt, px3, px3, px14, afcs_rgba(RGB_AMBER, 0.82))
        afcs_draw_diamond(ctx, poly4, aPt.x, aPt.y, px5, px16, COL_CYAN)
        afcs_draw_pill(ctx, fctx, aPt.x, aPt.y - px18, "交会点", COL_CYAN, true)
        interceptPt = aPt

  if hasIntercept && heroOnMap
    let blocked = data.arcStatus == 4 || data.arcStatus == 5 || data.arcStatus == 1 || data.arcStatus == 6
    let lineCol = blocked ? afcs_rgba(RGB_CORAL, 0.72) : afcs_rgba(RGB_MINT, 0.84)
    ctx |> render_line_dashed(heroPt, interceptPt, px5, px4, px14, lineCol)

  // Draw LIVE Flying Shells gliding along the M-map with real-time ETA countdowns!
  if data.fly0Valid
    var fu = 0.0
    var fv = 0.0
    if afcs_world_to_uv(data.fly0X, data.fly0Z, ox, oz, hx, hz, vx, vz, det, fu, fv)
      let fPt = float2(mapX + fu * mapW, mapY + fv * mapH)
      ctx |> render_ellipse_aa(fPt, float2(px4, px4), px14, COL_WHITE, COL_AMBER)
      let eta10 = int(floor(data.fly0Eta * 10.0 + 0.5))
      afcs_draw_pill(ctx, fctx, fPt.x, fPt.y - px18, "{eta10 / 10}.{eta10 % 10}s", COL_AMBER, true)
  if data.fly1Valid
    var fu = 0.0
    var fv = 0.0
    if afcs_world_to_uv(data.fly1X, data.fly1Z, ox, oz, hx, hz, vx, vz, det, fu, fv)
      let fPt = float2(mapX + fu * mapW, mapY + fv * mapH)
      ctx |> render_ellipse_aa(fPt, float2(px3, px3), px12, COL_WHITE, COL_CYAN)
      let eta10 = int(floor(data.fly1Eta * 10.0 + 0.5))
      afcs_draw_pill(ctx, fctx, fPt.x, fPt.y + px6, "{eta10 / 10}.{eta10 % 10}s", COL_CYAN, true)
