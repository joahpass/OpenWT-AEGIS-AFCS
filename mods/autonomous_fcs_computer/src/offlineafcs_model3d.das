require darg
require DagorStdGuiRender
require DagorMath
require DagorDataBlock
require %gameLibs.das.math.base
require math
require strings
require app
require Mission
require ecs
require Unit
require MPlayer
require HeroManager
require hud
require CollRes
require GeomNodeTree
require WTDamageModel
require dm

// =========================================================================
// AEGIS AFCS v4.0 - PROGRESSIVE HD NATIVE-BVH RAYCASTER + CAD EDGE SHADER
//   Uses native engine collres_traceray (exact hardware-like Z-buffer,
//   zero painter's sort shattering, zero triangle truncation, zero holes):
//   - 160x112 internal dual-layer G-buffer (exterior armor + X-ray modules)
//   - Fast 4x4 coarse preview while orbiting -> smooth HD scanline settle
//   - 4-neighbor silhouette, depth-contour & crease CAD edge highlighting
//   - Integer-snapped horizontal RLE render_box blitter (0.15ms static!)
//   - Up to 512 DM nodes, live turret rotation auto-refresh, HP polling
//   - Exact single-ray collres_traceray click picking on the live camera
//   State lives in fixed-size globals (daRg-safe: zero heap in globals).
// =========================================================================

let M3_DEG2RAD = 0.0174532925
let M3_RAD2DEG = 57.2957795
let M3_PI = 3.14159265

let M3_W = 160
let M3_H = 112
let M3_N = 17920
let M3_COARSE_STEP = 4
let M3_MAX_NODES = 512
let M3_MAX_SPANS = 3600
let M3_RAYS_PER_FRAME = 260
let M3_MAX_TUR_NODES = 16

// ---- per-element props (POD, refilled on every element rebuild) ----------
struct M3Props
  eid : int
  lockGen : int
  xray : bool
  camMode : int
  camYaw : float
  camPitch : float
  camZoom : float
  selIdx : int
  selUseLocal : bool
  selLx : float
  selLy : float
  selLz : float
  pickSeq : int
  pickU : float
  pickV : float
  fontId : int
  fontSize : int

// ---- persistent scalar state (zero is a valid initial state) -------------
struct M3Scalars
  inited : bool
  eid : int
  lockGen : int
  nodeReady : bool
  spaceMode : int
  triedNullFallback : bool
  usePhysFallback : bool
  nodeCount : int
  turCount : int
  bMin : float3
  bMax : float3
  camInit : bool
  camYaw : float
  camPitch : float
  camScale : float
  camC : float3
  lastT : float
  pickSynced : bool
  lastPickSeq : int
  lastHpAt : float
  lastTurAt : float
  lastRleAt : float
  settledSince : float
  pickFlashAt : float
  pickFlashPos : float3
  // Progressive scan state: 0=none, 1=coarse, 2=hd, 3=done
  stage : int
  coarseDone : bool
  r0 : int
  r1 : int
  c0 : int
  c1 : int
  curR : int
  curC : int
  hdDoneRow : int
  scanYaw : float
  scanPitch : float
  scanScale : float
  scanW : float
  scanH : float
  scanCamC : float3
  scanHits : int
  minET : float
  maxET : float
  rleDirty : bool
  lastXray : bool
  lastSelIdx : int
  spCount : int

var private g_s : M3Scalars

// Dual-layer G-buffer (exterior armor + closest internal X-ray module)
var private g_eT : float[17920]
var private g_eN : float3[17920]
var private g_eNode : int[17920]

var private g_mT : float[17920]
var private g_mN : float3[17920]
var private g_mNode : int[17920]

// Per-node metadata (512 cap prevents truncation on ERA-heavy MBTs)
var private g_ncat : int[512]
var private g_npid : int[512]
var private g_nhp : float[512]

// Live turret/barrel rotation tracker
var private g_turIdx : int[16]
var private g_turTm : float3x4[16]

// Integer-snapped horizontal RLE span cache
var private g_spX0 : int[3600]
var private g_spX1 : int[3600]
var private g_spY0 : int[3600]
var private g_spY1 : int[3600]
var private g_spCol : uint[3600]

[export]
def setup_afcs_model3d(props : Properties&; var storage : M3Props&)
  storage.eid = props |> getInt("eid", 0)
  storage.lockGen = props |> getInt("lockGen", 0)
  storage.xray = props |> getBool("xray", true)
  storage.camMode = props |> getInt("camMode", 0)
  storage.camYaw = props |> getFloat("camYaw", 0.0)
  storage.camPitch = props |> getFloat("camPitch", 22.0)
  storage.camZoom = clamp(props |> getFloat("camZoom", 1.0), 0.65, 2.80)
  storage.selIdx = props |> getInt("selIdx", -1)
  storage.selUseLocal = props |> getBool("selUseLocal", false)
  storage.selLx = props |> getFloat("selLx", 0.0)
  storage.selLy = props |> getFloat("selLy", 1.4)
  storage.selLz = props |> getFloat("selLz", 0.0)
  storage.pickSeq = props |> getInt("pickSeq", 0)
  storage.pickU = props |> getFloat("pickU", 0.5)
  storage.pickV = props |> getFloat("pickV", 0.5)
  storage.fontId = props |> getFontId()
  storage.fontSize = props |> getInt("fontSize", 11)

// =========================================================================
// Small helpers
// =========================================================================
def private m3_finite3(v : float3) : bool
  return v.x == v.x && v.y == v.y && v.z == v.z && abs(v.x) < 100000.0 && abs(v.y) < 100000.0 && abs(v.z) < 100000.0

def private m3_wrap_deg(a : float) : float
  if !(a == a) || abs(a) > 100000.0
    return 0.0
  var r = a
  while r > 180.0
    r -= 360.0
  while r < -180.0
    r += 360.0
  return r

// premultiplied-alpha packing (daRg GUI blends PREMULTIPLIED)
def private m3_col(r : float; g : float; b : float; a : float) : uint
  let al = clamp(a, 0.0, 1.0)
  let ri = uint(clamp(r * al, 0.0, 255.0))
  let gi = uint(clamp(g * al, 0.0, 255.0))
  let bi = uint(clamp(b * al, 0.0, 255.0))
  let ai = uint(al * 255.0)
  return (ai << 24u) | (ri << 16u) | (gi << 8u) | bi

def private m3_e3d(r : float; g : float; b : float; a : float) : E3DCOLOR
  return E3DCOLOR(m3_col(r, g, b, a))

// additive light (alpha = 0 in premultiplied space)
def private m3_add(r : float; g : float; b : float; k : float) : E3DCOLOR
  let kk = clamp(k, 0.0, 1.0)
  let ri = uint(clamp(r * kk, 0.0, 255.0))
  let gi = uint(clamp(g * kk, 0.0, 255.0))
  let bi = uint(clamp(b * kk, 0.0, 255.0))
  return E3DCOLOR((ri << 16u) | (gi << 8u) | bi)

def private m3_col_diff(a : uint; b : uint) : int
  let da = abs(int((a >> 24u) & 255u) - int((b >> 24u) & 255u))
  let dr = abs(int((a >> 16u) & 255u) - int((b >> 16u) & 255u))
  let dg = abs(int((a >> 8u) & 255u) - int((b >> 8u) & 255u))
  let db = abs(int(a & 255u) - int(b & 255u))
  return da + dr + dg + db

def private m3_cam_basis(yawDeg : float; pitchDeg : float;
                         var right : float3&; var up : float3&; var fwd : float3&)
  let yr = yawDeg * M3_DEG2RAD
  let pr = pitchDeg * M3_DEG2RAD
  let sny = sin(yr)
  let csy = cos(yr)
  let snp = sin(pr)
  let csp = cos(pr)
  fwd = float3(-sny * csp, -snp, -csy * csp)
  right = float3(csy, 0.0, -sny)
  up = float3(-sny * snp, csp, -csy * snp)

def private m3_to_cam_n(n : float3; camR : float3; camU : float3; camF : float3) : float3
  let nLenSq = length_sq(n)
  if nLenSq < 0.000001
    return float3(0.0, 0.0, -1.0)
  var nn = n / sqrt(nLenSq)
  if dot(nn, camF) > 0.0
    nn = -nn
  return float3(dot(nn, camR), dot(nn, camU), dot(nn, camF))

def private m3_classify(lowName : string; forPick : bool;
                        var outCat : int&; var outLabel : string&) : bool
  // -1 skip draw (when !forPick)
  // 0 hull/ERA, 1 turret/mantlet/cupola, 2 gun barrel, 3 tracks/wheels
  // 4 ammo, 5 breech/drive, 6 crew, 7 engine/trans/fuel/radiator
  if find(lowName, "ammo") >= 0
    outCat = 4
    outLabel = "弹药架"
    return true
  if find(lowName, "breech") >= 0
    outCat = 5
    outLabel = "炮闩"
    return true
  if find(lowName, "drive_turret") >= 0 || find(lowName, "turret_ring") >= 0
    outCat = forPick ? 5 : -1
    outLabel = "方向机"
    return forPick
  if find(lowName, "gunner") >= 0
    outCat = 6
    outLabel = "炮手"
    return true
  if find(lowName, "driver") >= 0
    outCat = 6
    outLabel = "驾驶员"
    return true
  if find(lowName, "commander") >= 0 && find(lowName, "cupola") < 0 && find(lowName, "hatch") < 0
    outCat = 6
    outLabel = "车长"
    return true
  if find(lowName, "loader") >= 0
    outCat = 6
    outLabel = "装填手"
    return true
  if find(lowName, "engine") >= 0
    outCat = 7
    outLabel = "发动机"
    return true
  if find(lowName, "transmission") >= 0
    outCat = 7
    outLabel = "变速箱"
    return true
  if find(lowName, "fuel") >= 0
    outCat = 7
    outLabel = "油箱"
    return true
  if find(lowName, "radiator") >= 0
    outCat = 7
    outLabel = "散热器"
    return true
  if !forPick
    if (find(lowName, "optic") >= 0 || find(lowName, "antenna") >= 0 || find(lowName, "smoke") >= 0 ||
        find(lowName, "lantern") >= 0 || find(lowName, "headlight") >= 0 || find(lowName, "decor") >= 0 ||
        find(lowName, "radio") >= 0 || find(lowName, "fire_ext") >= 0 || find(lowName, "tow_") >= 0 ||
        find(lowName, "spare_track") >= 0)
      outCat = -1
      outLabel = ""
      return false
  if find(lowName, "gun_barrel") >= 0 || find(lowName, "cannon") >= 0
    outCat = 2
    outLabel = "炮管"
    return true
  if (find(lowName, "track") >= 0 || find(lowName, "wheel") >= 0 || find(lowName, "suspension") >= 0 ||
      find(lowName, "roller") >= 0 || find(lowName, "idler") >= 0 || find(lowName, "sprocket") >= 0 ||
      find(lowName, "fender") >= 0 || find(lowName, "mudguard") >= 0)
    outCat = 3
    outLabel = "履带/负重轮"
    return true
  if find(lowName, "turret") >= 0 || find(lowName, "gun_mask") >= 0 || find(lowName, "cupola") >= 0 || find(lowName, "mantlet") >= 0
    outCat = 1
    outLabel = (find(lowName, "top") >= 0 || find(lowName, "roof") >= 0 || find(lowName, "cupola") >= 0) ? "炮塔顶甲" : "炮塔"
    return true
  outCat = 0
  if find(lowName, "top") >= 0 || find(lowName, "roof") >= 0
    outLabel = "车体顶甲"
  elif find(lowName, "front") >= 0
    outLabel = "车体首甲"
  elif find(lowName, "side") >= 0
    outLabel = "车体侧甲"
  elif find(lowName, "rear") >= 0 || find(lowName, "back") >= 0
    outLabel = "车体尾甲"
  else
    outLabel = "装甲部件"
  return false

def private m3_detect_space(tUnit : Unit const?; cr : CollisionResource; nodeTree : GeomNodeTree const?) : int
  if nodeTree == null || collres_get_nodesCount(cr) <= 0
    return 2
  var probeTm : float3x4
  collres_get_collision_node_tm(cr, 0, IDENT_TM, nodeTree, probeTm)
  if m3_finite3(probeTm[3]) && length_sq(probeTm[3]) <= 400.0
    return 0
  if m3_finite3(probeTm[3]) && length_sq(probeTm[3] - tUnit.pos) <= 400.0
    return 1
  return 2

def private m3_node_local_tm(tUnit : Unit const?; cr : CollisionResource; nodeTree : GeomNodeTree const?;
                             spaceMode : int; idx : int; var outLocalTm : float3x4&) : bool
  if spaceMode == 0
    collres_get_collision_node_tm(cr, idx, IDENT_TM, nodeTree, outLocalTm)
  elif spaceMode == 1
    var wTm : float3x4
    collres_get_collision_node_tm(cr, idx, tUnit.unitTm, nodeTree, wTm)
    outLocalTm = inverse(tUnit.unitTm) * wTm
  else
    collres_get_collision_node_tm(cr, idx, IDENT_TM, null, outLocalTm)
  if m3_finite3(outLocalTm[3]) && length_sq(outLocalTm[3]) <= 400.0
    return true
  collres_get_collision_node_tm(cr, idx, IDENT_TM, null, outLocalTm)
  return m3_finite3(outLocalTm[3]) && length_sq(outLocalTm[3]) <= 400.0

// =========================================================================
// Node table prep & live turret tracking
// =========================================================================
def private m3_clear_buffers(clearSpans : bool = true)
  for k in range(M3_N)
    g_eT[k] = -1.0
    g_eN[k] = float3(0.0, 0.0, -1.0)
    g_eNode[k] = -1
    g_mT[k] = -1.0
    g_mN[k] = float3(0.0, 0.0, -1.0)
    g_mNode[k] = -1
  if clearSpans
    g_s.spCount = 0

def private m3_reset(tUnit : Unit const?; eid : int; lockGen : int)
  g_s.inited = true
  g_s.eid = eid
  g_s.lockGen = lockGen
  g_s.nodeReady = false
  g_s.triedNullFallback = false
  g_s.usePhysFallback = false
  g_s.nodeCount = 0
  g_s.turCount = 0
  g_s.stage = 0
  g_s.coarseDone = false
  g_s.r0 = 0
  g_s.r1 = M3_H - 1
  g_s.c0 = 0
  g_s.c1 = M3_W - 1
  g_s.curR = 0
  g_s.curC = 0
  g_s.hdDoneRow = 0
  g_s.scanHits = 0
  g_s.minET = 100000.0
  g_s.maxET = 0.0
  g_s.rleDirty = false
  g_s.lastRleAt = -10.0
  g_s.settledSince = -10.0
  g_s.spCount = 0
  g_s.lastXray = true
  g_s.lastSelIdx = -1
  m3_clear_buffers()
  for i in range(M3_MAX_NODES)
    g_ncat[i] = -1
    g_npid[i] = -1
    g_nhp[i] = 1.0
  for i in range(M3_MAX_TUR_NODES)
    g_turIdx[i] = -1
    g_turTm[i] = IDENT_TM
  if tUnit == null || tUnit.visual == null || tUnit.visual.collisionResource == null
    return
  assume vis = *tUnit.visual
  assume cr = *vis.collisionResource
  g_s.spaceMode = m3_detect_space(tUnit, cr, vis.collNodeTree)
  g_s.nodeCount = min(M3_MAX_NODES, collres_get_nodesCount(cr))
  let bb = tUnit.boundingBox
  g_s.bMin = float3(clamp(bb.boxMin.x, -7.5, -0.8), clamp(bb.boxMin.y, -0.6, 0.5), clamp(bb.boxMin.z, -4.0, -0.6))
  g_s.bMax = float3(clamp(bb.boxMax.x, 0.8, 7.5), clamp(bb.boxMax.y, 1.0, 5.0), clamp(bb.boxMax.z, 0.6, 4.0))

def private m3_prep_nodes(tUnit : Unit const?)
  if tUnit.visual == null || tUnit.visual.collisionResource == null
    return
  assume vis = *tUnit.visual
  assume cr = *vis.collisionResource
  if g_s.nodeCount <= 0
    g_s.spaceMode = m3_detect_space(tUnit, cr, vis.collNodeTree)
    let bb = tUnit.boundingBox
    g_s.bMin = float3(clamp(bb.boxMin.x, -7.5, -0.8), clamp(bb.boxMin.y, -0.6, 0.5), clamp(bb.boxMin.z, -4.0, -0.6))
    g_s.bMax = float3(clamp(bb.boxMax.x, 0.8, 7.5), clamp(bb.boxMax.y, 1.0, 5.0), clamp(bb.boxMax.z, 0.6, 4.0))
  g_s.nodeCount = min(M3_MAX_NODES, collres_get_nodesCount(cr))
  if g_s.nodeCount <= 0
    return
  let traceBit = uint(BehaviorFlag.TRACEABLE)
  var traceableCount = 0
  g_s.turCount = 0

  for i in range(g_s.nodeCount)
    let node = collres_get_node(cr, i)
    if node == null
      g_ncat[i] = -1
      continue
    let rawName = collres_get_node_name(cr, i)
    var cat = 0
    var lbl = ""
    m3_classify(to_lower(rawName), false, cat, lbl)
    g_ncat[i] = cat
    if cat < 0
      continue
    let nIdx = int(node.nodeIndex)
    let liveFlags = uint(collres_get_node_behavior_flags(cr, nIdx))
    if (liveFlags & traceBit) != 0u
      traceableCount++
    if cat >= 4
      let pid = find_part_id(tUnit.dmData, rawName)
      g_npid[i] = pid.valid ? int(pid.id) : -1
      g_nhp[i] = pid.valid ? (vis |> dm_get_rel_hp(int(pid.id))) : 1.0
    else
      g_npid[i] = -1
      g_nhp[i] = 1.0
    if (cat == 1 || cat == 2) && g_s.turCount < M3_MAX_TUR_NODES
      var tm : float3x4 = IDENT_TM
      if m3_node_local_tm(tUnit, cr, vis.collNodeTree, g_s.spaceMode, i, tm)
        let ti = g_s.turCount
        g_turIdx[ti] = i
        g_turTm[ti] = tm
        g_s.turCount = ti + 1

  g_s.usePhysFallback = (traceableCount < 3)
  g_s.nodeReady = true

def private m3_update_hp(tUnit : Unit const?)
  if tUnit.visual == null
    return
  assume vis = *tUnit.visual
  var changed = false
  for i in range(g_s.nodeCount)
    if g_ncat[i] >= 4 && g_npid[i] >= 0
      let hp = vis |> dm_get_rel_hp(g_npid[i])
      if abs(hp - g_nhp[i]) > 0.04
        g_nhp[i] = hp
        changed = true
  if changed
    g_s.rleDirty = true

def private m3_check_turret_moved(tUnit : Unit const?) : bool
  if g_s.spaceMode == 2 || g_s.turCount <= 0 || tUnit.visual == null || tUnit.visual.collisionResource == null
    return false
  assume vis = *tUnit.visual
  assume cr = *vis.collisionResource
  // cos(3 deg) = 0.99863
  for k in range(g_s.turCount)
    let ni = g_turIdx[k]
    if ni < 0 || ni >= g_s.nodeCount
      continue
    var tm : float3x4 = IDENT_TM
    if !m3_node_local_tm(tUnit, cr, vis.collNodeTree, g_s.spaceMode, ni, tm)
      continue
    let oldTm = g_turTm[k]
    if dot(tm[0], oldTm[0]) < 0.99863 || dot(tm[1], oldTm[1]) < 0.99863 || dot(tm[2], oldTm[2]) < 0.99863
      return true
  return false

def private m3_snapshot_turret(tUnit : Unit const?)
  if g_s.turCount <= 0 || tUnit.visual == null || tUnit.visual.collisionResource == null
    return
  assume vis = *tUnit.visual
  assume cr = *vis.collisionResource
  for k in range(g_s.turCount)
    let ni = g_turIdx[k]
    if ni < 0 || ni >= g_s.nodeCount
      continue
    var tm : float3x4 = IDENT_TM
    if m3_node_local_tm(tUnit, cr, vis.collNodeTree, g_s.spaceMode, ni, tm)
      g_turTm[k] = tm

// =========================================================================
// Two-tier progressive native-BVH raycaster
// =========================================================================
def private m3_begin_scan(stage : int; yaw : float; pitch : float; sc : float;
                          camC : float3; W : float; H : float)
  var right = float3()
  var up = float3()
  var fwd = float3()
  m3_cam_basis(yaw, pitch, right, up, fwd)

  let lo = g_s.bMin - float3(0.45, 0.30, 0.45)
  let hi = g_s.bMax + float3(0.45, 0.45, 0.45)
  var minU = 1.0
  var maxU = 0.0
  var minV = 1.0
  var maxV = 0.0
  let invW = sc / max(1.0, W)
  let invH = sc / max(1.0, H)
  for cxB in range(2)
    let px = cxB == 0 ? lo.x : hi.x
    for cyB in range(2)
      let py = cyB == 0 ? lo.y : hi.y
      for czB in range(2)
        let pz = czB == 0 ? lo.z : hi.z
        let rel = float3(px, py, pz) - camC
        let u = 0.5 + dot(rel, right) * invW
        let v = 0.54 - dot(rel, up) * invH
        if u < minU
          minU = u
        if u > maxU
          maxU = u
        if v < minV
          minV = v
        if v > maxV
          maxV = v

  let c0 = clamp(int(floor(minU * float(M3_W))) - 2, 0, M3_W - 1)
  let c1 = clamp(int(ceil(maxU * float(M3_W))) + 2, 0, M3_W - 1)
  let r0 = clamp(int(floor(minV * float(M3_H))) - 2, 0, M3_H - 1)
  let r1 = clamp(int(ceil(maxV * float(M3_H))) + 2, 0, M3_H - 1)

  if stage == 1
    m3_clear_buffers(g_s.spCount <= 0)
    g_s.hdDoneRow = r0
    g_s.coarseDone = false
  else
    // Keep existing coarse pixels in rows >= hdDoneRow so there is zero blanking!
    for r in range(M3_H)
      let rowBase = r * M3_W
      if r < r0 || r > r1
        for c in range(M3_W)
          let idx = rowBase + c
          g_eT[idx] = -1.0
          g_mT[idx] = -1.0
          g_eNode[idx] = -1
          g_mNode[idx] = -1
      else
        for c in range(0, c0)
          let idx = rowBase + c
          g_eT[idx] = -1.0
          g_mT[idx] = -1.0
          g_eNode[idx] = -1
          g_mNode[idx] = -1
        for c in range(c1 + 1, M3_W)
          let idx = rowBase + c
          g_eT[idx] = -1.0
          g_mT[idx] = -1.0
          g_eNode[idx] = -1
          g_mNode[idx] = -1
    g_s.hdDoneRow = r0

  g_s.stage = stage
  g_s.r0 = r0
  g_s.r1 = r1
  g_s.c0 = c0
  g_s.c1 = c1
  g_s.curR = r0
  g_s.curC = c0
  g_s.scanYaw = yaw
  g_s.scanPitch = pitch
  g_s.scanScale = sc
  g_s.scanW = W
  g_s.scanH = H
  g_s.scanCamC = camC
  g_s.scanHits = 0
  g_s.minET = 100000.0
  g_s.maxET = 0.0
  g_s.rleDirty = true

def private m3_step_scan(tUnit : Unit const?; rayBudget : int)
  if tUnit.visual == null || tUnit.visual.collisionResource == null
    return
  if g_s.stage == 1 && g_s.coarseDone
    return
  if g_s.stage != 1 && g_s.stage != 2
    return
  if g_s.scanScale <= 0.001
    return

  assume vis = *tUnit.visual
  assume cr = *vis.collisionResource
  let uTm = tUnit.unitTm
  let isWorld = (g_s.spaceMode == 1)
  let useTree = g_s.spaceMode == 2 ? null : vis.collNodeTree
  let traceTm = isWorld ? uTm : IDENT_TM
  let behFlag = uint8(g_s.usePhysFallback ? BehaviorFlag.PHYS_COLLIDABLE : BehaviorFlag.TRACEABLE)

  var right = float3()
  var up = float3()
  var fwd = float3()
  m3_cam_basis(g_s.scanYaw, g_s.scanPitch, right, up, fwd)
  let camR = isWorld ? normalize(rotate(uTm, right)) : right
  let camU = isWorld ? normalize(rotate(uTm, up)) : up
  let camF = isWorld ? normalize(rotate(uTm, fwd)) : fwd

  let isCoarse = (g_s.stage == 1)
  let step = isCoarse ? M3_COARSE_STEP : 1
  let invSc = 1.0 / g_s.scanScale
  let invMW = 1.0 / float(M3_W)
  let invMH = 1.0 / float(M3_H)
  let halfStep = 0.5 * float(step)
  let maxRow = g_s.r1
  let maxCol = g_s.c1
  let minCol = g_s.c0

  var budget = rayBudget
  var row = g_s.curR
  var col = g_s.curC
  var anyWrote = false
  var hdRowDirty = false

  while budget > 0 && row <= maxRow
    let u = min(0.9999, (float(col) + halfStep) * invMW)
    let v = min(0.9999, (float(row) + halfStep) * invMH)
    let dxPx = (u - 0.5) * g_s.scanW
    let dyPx = (0.54 - v) * g_s.scanH
    let origLoc = g_s.scanCamC + right * (dxPx * invSc) + up * (dyPx * invSc) - fwd * 22.0
    let rayOrig = isWorld ? (uTm * origLoc) : origLoc

    var bestET = -1.0
    var bestENode = -1
    var bestEN = float3(0.0, 0.0, -1.0)
    var bestMT = -1.0
    var bestMNode = -1
    var bestMN = float3(0.0, 0.0, -1.0)
    var bestMAlive = false

    var maxT = 44.0
    cr |> collres_traceray(traceTm, useTree, rayOrig, camF, maxT, true, behFlag) <| $(is_hit : bool; isects : CollResIntersectionsType#)
      if !is_hit
        return
      let cnt = length(isects)
      for k in range(cnt)
        let nid = int(isects[k].collisionNodeId)
        if nid < 0 || nid >= g_s.nodeCount
          continue
        let cat = g_ncat[nid]
        if cat < 0
          continue
        let t = isects[k].intersectionT
        if cat <= 3
          if bestET < 0.0 || t < bestET
            bestET = t
            bestENode = nid
            bestEN = isects[k].normal
        else
          let alive = g_nhp[nid] > 0.05
          if bestMT < 0.0
            bestMT = t
            bestMNode = nid
            bestMN = isects[k].normal
            bestMAlive = alive
          elif t < bestMT - 0.12
            bestMT = t
            bestMNode = nid
            bestMN = isects[k].normal
            bestMAlive = alive
          elif alive && !bestMAlive && abs(t - bestMT) <= 0.12
            bestMT = t
            bestMNode = nid
            bestMN = isects[k].normal
            bestMAlive = true

    if bestET >= 0.0
      bestEN = m3_to_cam_n(bestEN, camR, camU, camF)
      g_s.scanHits++
      if bestET < g_s.minET
        g_s.minET = bestET
      if bestET > g_s.maxET
        g_s.maxET = bestET
    elif bestMT >= 0.0
      g_s.scanHits++

    if bestMT >= 0.0
      bestMN = m3_to_cam_n(bestMN, camR, camU, camF)

    if isCoarse
      let rEnd = min(row + step - 1, maxRow)
      let cEnd = min(col + step - 1, maxCol)
      var rr = row
      while rr <= rEnd
        let rBase = rr * M3_W
        var cc = col
        while cc <= cEnd
          let idx = rBase + cc
          g_eT[idx] = bestET
          g_eN[idx] = bestEN
          g_eNode[idx] = bestENode
          g_mT[idx] = bestMT
          g_mN[idx] = bestMN
          g_mNode[idx] = bestMNode
          cc++
        rr++
    else
      let idx = row * M3_W + col
      g_eT[idx] = bestET
      g_eN[idx] = bestEN
      g_eNode[idx] = bestENode
      g_mT[idx] = bestMT
      g_mN[idx] = bestMN
      g_mNode[idx] = bestMNode

    anyWrote = true
    budget--
    col += step
    if col > maxCol
      col = minCol
      row += step
      if !isCoarse
        g_s.hdDoneRow = row
        if (row % 3) == 0
          hdRowDirty = true

  g_s.curR = row
  g_s.curC = col
  if isCoarse
    if anyWrote
      g_s.rleDirty = true
  elif hdRowDirty || row > maxRow
    g_s.rleDirty = true

  if row > maxRow
    if isCoarse
      if g_s.scanHits < 10
        if g_s.spaceMode != 2 && !g_s.triedNullFallback
          g_s.spaceMode = 2
          g_s.triedNullFallback = true
          g_s.nodeReady = false
          m3_begin_scan(1, g_s.scanYaw, g_s.scanPitch, g_s.scanScale, g_s.scanCamC, g_s.scanW, g_s.scanH)
          return
        if !g_s.usePhysFallback
          g_s.usePhysFallback = true
          m3_begin_scan(1, g_s.scanYaw, g_s.scanPitch, g_s.scanScale, g_s.scanCamC, g_s.scanW, g_s.scanH)
          return
      g_s.coarseDone = true
      g_s.rleDirty = true
    else
      g_s.stage = 3
      g_s.hdDoneRow = M3_H
      g_s.rleDirty = true
      m3_snapshot_turret(tUnit)

// =========================================================================
// CAD shading + 4-neighbor silhouette/crease edge detection + RLE packer
// =========================================================================
def private m3_shade_pixel(c : int; r : int; st : int; xray : bool; selIdx : int;
                           L1 : float3; L2 : float3; H1 : float3;
                           invDepthSpan : float) : uint
  let idx = r * M3_W + c
  let eT = g_eT[idx]
  let mT = g_mT[idx]
  if eT < 0.0 && mT < 0.0
    return 0u

  let eNode = g_eNode[idx]
  let mNode = g_mNode[idx]
  let eCat = (eNode >= 0 && eNode < M3_MAX_NODES) ? g_ncat[eNode] : 0
  let mCat = (mNode >= 0 && mNode < M3_MAX_NODES) ? g_ncat[mNode] : -1
  let eN = g_eN[idx]
  let mN = g_mN[idx]

  let hasL = (c - st) >= 0
  let hasR = (c + st) < M3_W
  let hasU = (r - st) >= 0
  let hasD = (r + st) < M3_H

  var silEdge = false
  var depthEdge = false
  var creaseEdge = false
  if eT >= 0.0
    let cL = hasL ? (idx - st) : -1
    let cR = hasR ? (idx + st) : -1
    let cU = hasU ? (idx - st * M3_W) : -1
    let cD = hasD ? (idx + st * M3_W) : -1
    if cL < 0 || g_eT[cL] < 0.0 || cR < 0 || g_eT[cR] < 0.0 || cU < 0 || g_eT[cU] < 0.0 || cD < 0 || g_eT[cD] < 0.0
      silEdge = true
    else
      if abs(g_eT[cL] - eT) > 0.28 || abs(g_eT[cR] - eT) > 0.28 || abs(g_eT[cU] - eT) > 0.28 || abs(g_eT[cD] - eT) > 0.28
        depthEdge = true
      let nL = g_eN[cL]
      let nR = g_eN[cR]
      let nU = g_eN[cU]
      let nD = g_eN[cD]
      if dot(eN, nL) < 0.76 || dot(eN, nR) < 0.76 || dot(eN, nU) < 0.76 || dot(eN, nD) < 0.76
        creaseEdge = true
      elif eCat <= 2
        let catL = (g_eNode[cL] >= 0 && g_eNode[cL] < M3_MAX_NODES) ? g_ncat[g_eNode[cL]] : -1
        let catR = (g_eNode[cR] >= 0 && g_eNode[cR] < M3_MAX_NODES) ? g_ncat[g_eNode[cR]] : -1
        let catU = (g_eNode[cU] >= 0 && g_eNode[cU] < M3_MAX_NODES) ? g_ncat[g_eNode[cU]] : -1
        let catD = (g_eNode[cD] >= 0 && g_eNode[cD] < M3_MAX_NODES) ? g_ncat[g_eNode[cD]] : -1
        if catL != eCat || catR != eCat || catU != eCat || catD != eCat
          creaseEdge = true

  var cr = 0.0
  var cg = 0.0
  var cb = 0.0
  var ca = 1.0

  if xray && mT >= 0.0
    var mEdge = false
    let cL = hasL ? (idx - st) : -1
    let cR = hasR ? (idx + st) : -1
    let cU = hasU ? (idx - st * M3_W) : -1
    let cD = hasD ? (idx + st * M3_W) : -1
    if cL < 0 || g_mT[cL] < 0.0 || cR < 0 || g_mT[cR] < 0.0 || cU < 0 || g_mT[cU] < 0.0 || cD < 0 || g_mT[cD] < 0.0
      mEdge = true
    elif (g_mNode[cL] != mNode || g_mNode[cR] != mNode || g_mNode[cU] != mNode || g_mNode[cD] != mNode ||
          abs(g_mT[cL] - mT) > 0.22 || abs(g_mT[cR] - mT) > 0.22 || abs(g_mT[cU] - mT) > 0.22 || abs(g_mT[cD] - mT) > 0.22 ||
          dot(mN, g_mN[cL]) < 0.74 || dot(mN, g_mN[cR]) < 0.74 || dot(mN, g_mN[cU]) < 0.74 || dot(mN, g_mN[cD]) < 0.74)
      mEdge = true

    var br = 255.0
    var bg = 196.0
    var bb = 68.0
    if mCat == 5
      br = 72.0
      bg = 214.0
      bb = 255.0
    elif mCat == 6
      br = 64.0
      bg = 228.0
      bb = 160.0
    elif mCat == 7
      br = 242.0
      bg = 98.0
      bb = 108.0

    let hp = (mNode >= 0 && mNode < M3_MAX_NODES) ? g_nhp[mNode] : 1.0
    if hp <= 0.05
      br = 68.0
      bg = 64.0
      bb = 72.0
    elif hp < 0.5
      br = br * 0.52 + 255.0 * 0.48
      bg = bg * 0.52 + 126.0 * 0.48
      bb = bb * 0.52 + 40.0 * 0.48

    let dif1 = max(0.0, dot(mN, L1))
    let dif2 = max(0.0, dot(mN, L2))
    let rim = 1.0 - min(1.0, abs(mN.z))
    let rim2 = rim * rim
    let shd = 0.46 + 0.54 * dif1 + 0.16 * dif2
    cr = br * shd + 36.0 * rim2
    cg = bg * shd + 36.0 * rim2
    cb = bb * shd + 36.0 * rim2

    if mEdge
      cr += 30.0
      cg += 30.0
      cb += 30.0
    if eT >= 0.0 && eT < mT
      // Subtle translucent blue-glass armor tint in front of internal module
      cr = cr * 0.86 + 74.0 * 0.14
      cg = cg * 0.86 + 154.0 * 0.14
      cb = cb * 0.86 + 218.0 * 0.14
      if silEdge || depthEdge || creaseEdge
        cr = cr * 0.72 + 126.0 * 0.28
        cg = cg * 0.72 + 228.0 * 0.28
        cb = cb * 0.72 + 255.0 * 0.28
    ca = 0.96
    if selIdx >= 0 && mNode == selIdx
      cr = cr * 0.62 + 56.0 * 0.38
      cg = cg * 0.62 + 236.0 * 0.38
      cb = cb * 0.62 + 168.0 * 0.38
    return m3_col(cr, cg, cb, ca)

  if eT < 0.0
    return 0u

  let dif1 = max(0.0, dot(eN, L1))
  let dif2 = max(0.0, dot(eN, L2))
  let rim = 1.0 - min(1.0, abs(eN.z))
  let rim2 = rim * rim

  if xray
    let shd = 0.68 + 0.40 * dif1 + 0.12 * dif2
    cr = 74.0 * shd
    cg = 154.0 * shd
    cb = 218.0 * shd
    ca = 0.14 + 0.28 * rim2
    if silEdge
      cr = 126.0
      cg = 228.0
      cb = 255.0
      ca = 0.86
    elif depthEdge
      cr = 104.0
      cg = 206.0
      cb = 248.0
      ca = 0.62
    elif creaseEdge
      cr = 94.0
      cg = 194.0
      cb = 240.0
      ca = 0.42
    if selIdx >= 0 && eNode == selIdx
      cr = cr * 0.62 + 56.0 * 0.38
      cg = cg * 0.62 + 236.0 * 0.38
      cb = cb * 0.62 + 168.0 * 0.38
      ca = max(ca, 0.56)
    return m3_col(cr, cg, cb, ca)

  // Solid CAD armor shading
  var br = 96.0
  var bg = 114.0
  var bb = 134.0
  if eCat == 1
    br = 122.0
    bg = 142.0
    bb = 166.0
  elif eCat == 2
    br = 148.0
    bg = 168.0
    bb = 192.0
  elif eCat == 3
    br = 58.0
    bg = 66.0
    bb = 78.0

  let ndh = max(0.0, dot(eN, H1))
  let s2 = ndh * ndh
  let s4 = s2 * s2
  let s8 = s4 * s4
  let spec = s8 * s4
  let dN = clamp((eT - g_s.minET) * invDepthSpan, 0.0, 1.0)
  let shd = (0.28 + 0.68 * dif1 + 0.22 * dif2) * (1.06 - 0.24 * dN)
  cr = br * shd + 46.0 * spec + 26.0 * rim2
  cg = bg * shd + 54.0 * spec + 62.0 * rim2
  cb = bb * shd + 66.0 * spec + 84.0 * rim2
  ca = 0.98

  if silEdge
    cr = cr * 0.45 + 110.0 * 0.55
    cg = cg * 0.45 + 218.0 * 0.55
    cb = cb * 0.45 + 252.0 * 0.55
  elif depthEdge
    cr = cr * 0.62 + 94.0 * 0.38
    cg = cg * 0.62 + 196.0 * 0.38
    cb = cb * 0.62 + 236.0 * 0.38
  elif creaseEdge
    cr = cr * 0.78 + 148.0 * 0.22
    cg = cg * 0.78 + 206.0 * 0.22
    cb = cb * 0.78 + 232.0 * 0.22

  if selIdx >= 0 && eNode == selIdx
    cr = cr * 0.62 + 56.0 * 0.38
    cg = cg * 0.62 + 236.0 * 0.38
    cb = cb * 0.62 + 168.0 * 0.38
  return m3_col(cr, cg, cb, ca)

def private m3_pack_rle_pass(xray : bool; selIdx : int; mergeTol : int;
                             L1 : float3; L2 : float3; H1 : float3;
                             invDepthSpan : float) : bool
  let maxRow = g_s.r1
  let maxCol = g_s.c1
  let minCol = g_s.c0
  let stage = g_s.stage
  let hdDone = g_s.hdDoneRow
  var spCnt = 0
  var r = g_s.r0

  while r <= maxRow
    let isHdRow = (stage == 3) || (stage == 2 && r < hdDone)
    let st = isHdRow ? 1 : M3_COARSE_STEP
    let y1 = min(r + st, M3_H)
    var c = minCol
    var runOpen = false
    var runX0 = 0
    var runCol = 0u

    while c <= maxCol
      let col = m3_shade_pixel(c, r, st, xray, selIdx, L1, L2, H1, invDepthSpan)
      if col == 0u
        if runOpen
          if spCnt >= M3_MAX_SPANS
            return false
          g_spX0[spCnt] = runX0
          g_spX1[spCnt] = min(c, M3_W)
          g_spY0[spCnt] = r
          g_spY1[spCnt] = y1
          g_spCol[spCnt] = runCol
          spCnt++
          runOpen = false
      else
        if !runOpen
          runOpen = true
          runX0 = c
          runCol = col
        elif m3_col_diff(runCol, col) > mergeTol
          if spCnt >= M3_MAX_SPANS
            return false
          g_spX0[spCnt] = runX0
          g_spX1[spCnt] = min(c, M3_W)
          g_spY0[spCnt] = r
          g_spY1[spCnt] = y1
          g_spCol[spCnt] = runCol
          spCnt++
          runX0 = c
          runCol = col
      c += st

    if runOpen
      if spCnt >= M3_MAX_SPANS
        return false
      g_spX0[spCnt] = runX0
      g_spX1[spCnt] = min(c, M3_W)
      g_spY0[spCnt] = r
      g_spY1[spCnt] = y1
      g_spCol[spCnt] = runCol
      spCnt++

    r += st

  g_s.spCount = spCnt
  return true

def private m3_rebuild_rle(xray : bool; selIdx : int)
  g_s.rleDirty = false
  g_s.lastXray = xray
  g_s.lastSelIdx = selIdx
  if g_s.stage == 0
    g_s.spCount = 0
    return

  let L1 = normalize(float3(-0.42, 0.78, -0.46))
  let L2 = normalize(float3(0.58, 0.22, -0.30))
  let H1 = normalize(L1 + float3(0.0, 0.0, -1.0))
  let depthSpan = max(0.5, g_s.maxET - g_s.minET)
  let invDepthSpan = 1.0 / depthSpan

  if m3_pack_rle_pass(xray, selIdx, 28, L1, L2, H1, invDepthSpan)
    if g_s.spCount <= 2600
      return
  if m3_pack_rle_pass(xray, selIdx, 52, L1, L2, H1, invDepthSpan)
    return
  if !m3_pack_rle_pass(xray, selIdx, 96, L1, L2, H1, invDepthSpan)
    g_s.spCount = 0

// =========================================================================
// Exact single-ray click picking against the real collision mesh
// =========================================================================
def private m3_pick_try(tUnit : Unit const?; cr : CollisionResource; origL : float3; dirL : float3;
                        behFlag : uint8; xray : bool; eid : int; lockGen : int; now : float) : bool
  assume vis = *tUnit.visual
  let isWorld = g_s.spaceMode == 1
  let useTree = g_s.spaceMode == 2 ? null : vis.collNodeTree
  let traceTm = isWorld ? tUnit.unitTm : IDENT_TM
  let invTm = inverse(tUnit.unitTm)
  let rayOrig = isWorld ? (tUnit.unitTm * origL) : origL
  let rayDir = isWorld ? normalize(rotate(tUnit.unitTm, dirL)) : dirL
  var picked = false
  var maxT = 80.0
  cr |> collres_traceray(traceTm, useTree, rayOrig, rayDir, maxT, true, behFlag) <| $(is_hit : bool; isects : CollResIntersectionsType#)
    if !is_hit || length(isects) <= 0
      return
    var bestK = -1
    var bestT = 100000.0
    for k in range(length(isects))
      let nid = int(isects[k].collisionNodeId)
      var rc = -1
      if nid >= 0 && nid < g_s.nodeCount
        rc = g_ncat[nid]
      else
        let rName = collres_get_node_name(cr, nid)
        var rLbl = ""
        m3_classify(to_lower(rName), false, rc, rLbl)
      if rc < 0
        continue
      if isects[k].intersectionT < bestT
        bestT = isects[k].intersectionT
        bestK = k
    if xray
      var bestModT = 100000.0
      for k in range(length(isects))
        let nid = int(isects[k].collisionNodeId)
        if nid >= 0 && nid < g_s.nodeCount && g_ncat[nid] < 0
          continue
        let rName = collres_get_node_name(cr, nid)
        var pc = 0
        var pLbl = ""
        m3_classify(to_lower(rName), true, pc, pLbl)
        if pc >= 4
          let hp = (nid >= 0 && nid < M3_MAX_NODES) ? g_nhp[nid] : 1.0
          if hp > 0.05 && isects[k].intersectionT < bestModT
            bestModT = isects[k].intersectionT
            bestK = k
    if bestK < 0
      return
    picked = true
    let hitId = int(isects[bestK].collisionNodeId)
    let hitName = collres_get_node_name(cr, hitId)
    var cOut = 0
    var lblOut = ""
    m3_classify(to_lower(hitName), true, cOut, lblOut)
    let hitPt = rayOrig + rayDir * isects[bestK].intersectionT
    let hitLoc = isWorld ? (invTm * hitPt) : hitPt
    var outIdx = -1
    var outLoc = hitLoc
    var nLocTm : float3x4 = IDENT_TM
    if m3_node_local_tm(tUnit, cr, vis.collNodeTree, g_s.spaceMode, hitId, nLocTm)
      outIdx = hitId
      outLoc = inverse(nLocTm) * hitLoc
    g_s.pickFlashAt = now
    g_s.pickFlashPos = hitLoc
    using() <| $(var pb : DataBlock)
      add(pb, "eid", eid)
      add(pb, "lockGen", lockGen)
      add(pb, "partIdx", outIdx)
      add(pb, "useLocal", true)
      add(pb, "lx", outLoc.x)
      add(pb, "ly", outLoc.y)
      add(pb, "lz", outLoc.z)
      add(pb, "dx", hitLoc.x)
      add(pb, "dy", hitLoc.y)
      add(pb, "dz", hitLoc.z)
      add(pb, "label", lblOut)
      hud_notify_script("wtoffline_afcs_part_picked", pb)
  return picked

def private m3_pick(tUnit : Unit const?; origL : float3; dirL : float3; xray : bool; eid : int; lockGen : int; now : float)
  if tUnit.visual == null || tUnit.visual.collisionResource == null
    return
  assume vis = *tUnit.visual
  assume cr = *vis.collisionResource
  if m3_pick_try(tUnit, cr, origL, dirL, uint8(BehaviorFlag.TRACEABLE), xray, eid, lockGen, now)
    return
  m3_pick_try(tUnit, cr, origL, dirL, uint8(BehaviorFlag.PHYS_COLLIDABLE), xray, eid, lockGen, now)

def private m3_resolve_sel(tUnit : Unit const?; data : M3Props; var outP : float3&) : bool
  if data.selIdx >= 0 && tUnit.visual != null && tUnit.visual.collisionResource != null
    assume vis = *tUnit.visual
    assume cr = *vis.collisionResource
    if data.selIdx < collres_get_nodesCount(cr)
      var tm : float3x4 = IDENT_TM
      if m3_node_local_tm(tUnit, cr, vis.collNodeTree, g_s.spaceMode, data.selIdx, tm)
        let lp = float3(data.selLx, data.selLy, data.selLz)
        let pt = (data.selUseLocal && m3_finite3(lp) && length_sq(lp) <= 100.0) ? lp : collres_get_node_bbox(cr, data.selIdx).center
        let p = tm * pt
        if m3_finite3(p) && length_sq(p) <= 144.0
          outP = p
          return true
  if data.selUseLocal
    let lp = float3(data.selLx, data.selLy, data.selLz)
    if m3_finite3(lp) && length_sq(lp) <= 100.0
      outP = lp
      return true
  return false

// =========================================================================
// Text
// =========================================================================
def private m3_text(var ctx : GuiContext&; fctx : StdGuiFontContext; x : float; y : float; txt : string;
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

// =========================================================================
// Main draw
// =========================================================================
[export, unused_argument(rstate)]
def draw_afcs_model3d(var ctx : GuiContext&; rdata : ElemRenderData& const; rstate : RenderState& const; var data : M3Props&)
  let W = rdata.size.x
  let H = rdata.size.y
  if W < 40.0 || H < 40.0
    return
  let ox = rdata.pos.x
  let oy = rdata.pos.y

  let now = float(get_total_time())
  var dt = 0.016
  if g_s.lastT > 0.0 && now < g_s.lastT - 0.5
    g_s.lastHpAt = -10.0
    g_s.lastTurAt = -10.0
    g_s.lastRleAt = -10.0
    g_s.settledSince = -10.0
    g_s.pickFlashAt = -10.0
  elif g_s.lastT > 0.0
    dt = now - g_s.lastT
  g_s.lastT = now
  dt = clamp(dt, 0.0, 0.1)

  ctx |> reset_textures()
  let px1 = ctx |> hdpx(1.0)

  var tUnit : Unit const? = null
  if data.eid != 0
    tUnit = get_unit_by_eid(EntityId(uint(data.eid)))
    if tUnit != null && (tUnit.visual == null || tUnit.visual.collisionResource == null)
      tUnit = null

  if tUnit != null && (!g_s.inited || g_s.eid != data.eid || g_s.lockGen != data.lockGen)
    m3_reset(tUnit, data.eid, data.lockGen)
    g_s.lastPickSeq = data.pickSeq
    g_s.pickSynced = true
    g_s.camInit = false
    g_s.camScale = 0.0
  elif tUnit == null && (!g_s.inited || g_s.eid != data.eid || g_s.lockGen != data.lockGen)
    m3_reset(null, data.eid, data.lockGen)
    g_s.lastPickSeq = data.pickSeq
    g_s.pickSynced = true
    g_s.camInit = false
    g_s.camScale = 0.0

  if !g_s.pickSynced
    g_s.pickSynced = true
    g_s.lastPickSeq = data.pickSeq

  if tUnit != null && !g_s.nodeReady
    m3_prep_nodes(tUnit)

  // ---- smooth orbit camera --------------------------------------------------
  var losYaw = g_s.camYaw
  var hasLos = false
  var losX = 0.0
  var losZ = 1.0
  let hero = get_controlled_hero()
  if tUnit != null && hero != null
    let toH = hero.pos - tUnit.pos
    let lx = dot(toH, tUnit.unitTm[0])
    let lz = dot(toH, tUnit.unitTm[2])
    if abs(lx) + abs(lz) > 0.5
      losYaw = atan2(lx, lz) * M3_RAD2DEG
      hasLos = true
      let ll = sqrt(lx * lx + lz * lz)
      losX = lx / ll
      losZ = lz / ll
  let wantYaw = m3_wrap_deg(data.camMode == 0 ? (losYaw + data.camYaw) : data.camYaw)
  let wantPitch = clamp(data.camPitch, -8.0, 86.0)
  let k = 1.0 - exp(-dt * 9.0)
  if !g_s.camInit
    g_s.camInit = true
    g_s.camYaw = wantYaw
    g_s.camPitch = wantPitch
  else
    g_s.camYaw = m3_wrap_deg(g_s.camYaw + m3_wrap_deg(wantYaw - g_s.camYaw) * k)
    g_s.camPitch += (wantPitch - g_s.camPitch) * k

  let yawErr = abs(m3_wrap_deg(wantYaw - g_s.camYaw))
  let pitchErr = abs(wantPitch - g_s.camPitch)
  let camMoving = (yawErr >= 0.35) || (pitchErr >= 0.35)

  var right = float3()
  var up = float3()
  var fwd = float3()
  m3_cam_basis(g_s.camYaw, g_s.camPitch, right, up, fwd)

  let bmin = g_s.bMin
  let bmax = g_s.bMax
  let wantC = (bmin + bmax) * 0.5
  let ext = bmax - bmin
  let rxz = max(0.8, 0.5 * sqrt(ext.x * ext.x + ext.z * ext.z))
  let snp = sin(g_s.camPitch * M3_DEG2RAD)
  let csp = cos(g_s.camPitch * M3_DEG2RAD)
  let projH = 2.0 * rxz * abs(snp) * 0.82 + max(0.6, ext.y) * csp
  let wantS = min((W * 0.90) / (2.0 * rxz), (H * 0.82) / max(0.6, projH)) * clamp(data.camZoom, 0.65, 2.80)
  let scaleMoving = g_s.camScale > 0.0 && (abs(wantS - g_s.camScale) / max(1.0, wantS) >= 0.015)
  let isMoving = camMoving || scaleMoving
  if isMoving
    g_s.settledSince = -10.0
  elif g_s.settledSince < 0.0
    g_s.settledSince = now
  let isSettled = !isMoving && g_s.settledSince >= 0.0 && (now - g_s.settledSince) >= 0.10
  if g_s.camScale <= 0.0
    g_s.camScale = wantS
    g_s.camC = wantC
  else
    let k2 = 1.0 - exp(-dt * 6.5)
    g_s.camScale += (wantS - g_s.camScale) * k2
    g_s.camC = g_s.camC + (wantC - g_s.camC) * k2
  let sc = g_s.camScale
  let camC = g_s.camC
  let cx = ox + W * 0.5
  let cyS = oy + H * 0.54

  // ---- progressive scan scheduling ------------------------------------------
  let xray = data.xray
  let selNode = data.selIdx
  if tUnit != null && g_s.nodeReady
    if (now < g_s.lastHpAt || (now - g_s.lastHpAt) >= 0.30)
      g_s.lastHpAt = now
      m3_update_hp(tUnit)

    let scanYawDiff = abs(m3_wrap_deg(g_s.camYaw - g_s.scanYaw))
    let scanPitchDiff = abs(g_s.camPitch - g_s.scanPitch)
    let scanScaleDiff = g_s.scanScale > 0.0 ? (abs(sc - g_s.scanScale) / max(1.0, g_s.scanScale)) : 1.0
    let aspectCur = W / max(1.0, H)
    let aspectScan = g_s.scanW / max(1.0, g_s.scanH)
    let yawTrig = data.camMode == 0 ? 5.0 : 2.2
    let pitchTrig = data.camMode == 0 ? 4.0 : 2.2
    let needCoarse = (g_s.stage == 0 || scanYawDiff > yawTrig || scanPitchDiff > pitchTrig ||
                      scanScaleDiff > 0.035 || abs(aspectCur - aspectScan) > 0.04)

    if needCoarse
      m3_begin_scan(1, g_s.camYaw, g_s.camPitch, sc, camC, W, H)
    elif g_s.stage == 1 && g_s.coarseDone && isSettled
      m3_begin_scan(2, g_s.camYaw, g_s.camPitch, sc, camC, W, H)
    elif g_s.stage == 3 && isSettled && (now < g_s.lastTurAt || (now - g_s.lastTurAt) >= 0.60)
      g_s.lastTurAt = now
      if m3_check_turret_moved(tUnit)
        m3_begin_scan(2, g_s.camYaw, g_s.camPitch, sc, camC, W, H)

    let prevStage = g_s.stage
    let prevCoarseDone = g_s.coarseDone
    let rayBudget = isMoving ? 180 : M3_RAYS_PER_FRAME
    if g_s.stage == 1 && !g_s.coarseDone
      m3_step_scan(tUnit, rayBudget)
    elif g_s.stage == 2
      m3_step_scan(tUnit, rayBudget)

    let stateChanged = (xray != g_s.lastXray) || (selNode != g_s.lastSelIdx)
    let justFinished = (prevStage != 3 && g_s.stage == 3) || (!prevCoarseDone && g_s.coarseDone)
    let rleDue = (now < g_s.lastRleAt) || ((now - g_s.lastRleAt) >= 0.06)
    let scanning = (g_s.stage == 1 && !g_s.coarseDone) || (g_s.stage == 2)
    let keepOldRle = (g_s.stage == 1 && !g_s.coarseDone && g_s.spCount > 0)
    if stateChanged || justFinished || (!keepOldRle && g_s.rleDirty && (!scanning || rleDue))
      m3_rebuild_rle(xray, selNode)
      g_s.lastRleAt = now

  // ---- font ------------------------------------------------------------------
  let fontId = data.fontId >= 0 ? data.fontId : get_font_id("hud")
  let fontSz = data.fontSize > 6 ? data.fontSize : 11
  var fctx : StdGuiFontContext
  get_font_context(fctx, fontId, 0, 0, fontSz)
  ctx |> set_font(fontId, 0, 0)
  ctx |> set_font_ht(fontSz)

  var seg : array<float2>
  seg |> resize(2)
  var poly : array<float2>
  poly |> resize(24)
  var tri : array<float2>
  tri |> resize(3)

  // ---- turntable ground: soft shadow, radial grid, compass ring --------------
  let gy = bmin.y
  let gC = float3(camC.x, gy, camC.z)
  let gRel = gC - camC
  let gcx = cx + dot(gRel, right) * sc
  let gcy = cyS - dot(gRel, up) * sc

  for layer in range(2)
    let grow = layer == 0 ? 1.28 : 1.04
    let ax = max(0.8, ext.x * 0.5 * grow)
    let az = max(0.6, ext.z * 0.5 * grow)
    for j in range(24)
      let th = float(j) * (2.0 * M3_PI / 24.0)
      let pw = float3(camC.x + ax * cos(th), gy, camC.z + az * sin(th)) - camC
      poly[j] = float2(cx + dot(pw, right) * sc, cyS - dot(pw, up) * sc)
    ctx |> render_poly(poly, m3_e3d(0.0, 0.0, 0.0, layer == 0 ? 0.20 : 0.34))

  let ringR = rxz * 1.12
  let gStep = ringR > 3.5 ? 1.5 : 0.75
  let nG = int(ringR / gStep)
  for gi in range(-nG, nG + 1)
    let off = float(gi) * gStep
    let half = sqrt(max(0.0, ringR * ringR - off * off))
    let fade = 1.0 - abs(off) / max(0.1, ringR)
    let colG = m3_add(90.0, 190.0, 230.0, 0.04 + 0.08 * fade * fade)
    let p0 = float3(camC.x + off, gy, camC.z - half) - camC
    let p1 = float3(camC.x + off, gy, camC.z + half) - camC
    seg[0] = float2(cx + dot(p0, right) * sc, cyS - dot(p0, up) * sc)
    seg[1] = float2(cx + dot(p1, right) * sc, cyS - dot(p1, up) * sc)
    ctx |> render_line_aa(seg, false, px1, float2(0.0, 0.0), colG)
    let q0 = float3(camC.x - half, gy, camC.z + off) - camC
    let q1 = float3(camC.x + half, gy, camC.z + off) - camC
    seg[0] = float2(cx + dot(q0, right) * sc, cyS - dot(q0, up) * sc)
    seg[1] = float2(cx + dot(q1, right) * sc, cyS - dot(q1, up) * sc)
    ctx |> render_line_aa(seg, false, px1, float2(0.0, 0.0), colG)

  let ringRy = max(1.0, ringR * sc * abs(snp))
  ctx |> render_ellipse_aa(float2(gcx, gcy), float2(ringR * sc, ringRy), px1 * 1.2, m3_add(110.0, 210.0, 245.0, 0.36), E3DCOLOR(0x00000000))
  for ti in range(18)
    let th = float(ti) * (M3_PI / 9.0)
    let major = (ti % 3) == 0
    let r1 = ringR * (major ? 1.06 : 1.03)
    let a0 = float3(camC.x + ringR * cos(th), gy, camC.z + ringR * sin(th)) - camC
    let a1 = float3(camC.x + r1 * cos(th), gy, camC.z + r1 * sin(th)) - camC
    seg[0] = float2(cx + dot(a0, right) * sc, cyS - dot(a0, up) * sc)
    seg[1] = float2(cx + dot(a1, right) * sc, cyS - dot(a1, up) * sc)
    ctx |> render_line_aa(seg, false, px1, float2(0.0, 0.0), m3_add(110.0, 210.0, 245.0, major ? 0.48 : 0.24))

  if hasLos
    let rr = ringR * 1.14
    let tip = float3(camC.x + losX * ringR * 1.03, gy, camC.z + losZ * ringR * 1.03) - camC
    let sideX = -losZ
    let sideZ = losX
    let b0 = float3(camC.x + losX * rr + sideX * 0.22, gy, camC.z + losZ * rr + sideZ * 0.22) - camC
    let b1 = float3(camC.x + losX * rr - sideX * 0.22, gy, camC.z + losZ * rr - sideZ * 0.22) - camC
    tri[0] = float2(cx + dot(tip, right) * sc, cyS - dot(tip, up) * sc)
    tri[1] = float2(cx + dot(b0, right) * sc, cyS - dot(b0, up) * sc)
    tri[2] = float2(cx + dot(b1, right) * sc, cyS - dot(b1, up) * sc)
    ctx |> render_poly(tri, m3_e3d(255.0, 202.0, 75.0, 0.95))

  // ---- integer-snapped RLE span blit (<0.15ms static!) ----------------------
  let spCnt = g_s.spCount
  if spCnt > 0 && tUnit != null
    let cellW = W / float(M3_W)
    let cellH = H / float(M3_H)
    for si in range(spCnt)
      let fx0 = floor(ox + float(g_spX0[si]) * cellW)
      let fx1 = max(fx0 + 1.0, floor(ox + float(g_spX1[si]) * cellW))
      let fy0 = floor(oy + float(g_spY0[si]) * cellH)
      let fy1 = max(fy0 + 1.0, floor(oy + float(g_spY1[si]) * cellH))
      ctx |> set_color(E3DCOLOR(g_spCol[si]))
      ctx |> render_box(fx0, fy0, fx1, fy1)

    // Glowing horizontal cyan scanline sweep during HD settle
    if g_s.stage == 2 && g_s.hdDoneRow >= g_s.r0 && g_s.hdDoneRow <= g_s.r1
      let scanY = floor(oy + float(g_s.hdDoneRow) * cellH)
      let sx0 = floor(ox + float(g_s.c0) * cellW)
      let sx1 = floor(ox + float(g_s.c1 + 1) * cellW)
      ctx |> set_color(m3_add(90.0, 224.0, 255.0, 0.16))
      ctx |> render_box(sx0, scanY - 3.0 * px1, sx1, scanY + 3.0 * px1)
      ctx |> set_color(m3_add(130.0, 240.0, 255.0, 0.72))
      ctx |> render_box(sx0, scanY - 0.5 * px1, sx1, scanY + px1)

  // ---- selected aim point reticle --------------------------------------------
  let pulse = 0.5 + 0.5 * sin(now * 5.0)
  var selP = float3(0.0, 0.0, 0.0)
  if tUnit != null && m3_resolve_sel(tUnit, data, selP)
    let rel = selP - camC
    let spx = cx + dot(rel, right) * sc
    let spy = cyS - dot(rel, up) * sc
    let rr = (ctx |> hdpx(6.5)) + (ctx |> hdpx(1.5)) * pulse
    let mint = m3_e3d(56.0, 232.0, 160.0, 1.0)
    ctx |> render_ellipse_aa(float2(spx, spy), float2(rr * 2.0, rr * 2.0), px1, m3_add(56.0, 232.0, 160.0, 0.22 * (1.0 - pulse)), E3DCOLOR(0x00000000))
    ctx |> render_ellipse_aa(float2(spx, spy), float2(rr, rr), px1 * 1.6, mint, E3DCOLOR(0x00000000))
    let g1 = rr + (ctx |> hdpx(3.0))
    let g2 = rr + (ctx |> hdpx(7.5))
    seg[0] = float2(spx - g2, spy)
    seg[1] = float2(spx - g1, spy)
    ctx |> render_line_aa(seg, false, px1 * 1.4, float2(0.0, 0.0), mint)
    seg[0] = float2(spx + g1, spy)
    seg[1] = float2(spx + g2, spy)
    ctx |> render_line_aa(seg, false, px1 * 1.4, float2(0.0, 0.0), mint)
    seg[0] = float2(spx, spy - g2)
    seg[1] = float2(spx, spy - g1)
    ctx |> render_line_aa(seg, false, px1 * 1.4, float2(0.0, 0.0), mint)
    seg[0] = float2(spx, spy + g1)
    seg[1] = float2(spx, spy + g2)
    ctx |> render_line_aa(seg, false, px1 * 1.4, float2(0.0, 0.0), mint)
    ctx |> render_ellipse_aa(float2(spx, spy), float2(px1 * 1.5, px1 * 1.5), px1, E3DCOLOR(0xFFFFFFFF), E3DCOLOR(0xFFFFFFFF))

  // pick ripple
  let pAge = now - g_s.pickFlashAt
  if pAge >= 0.0 && pAge < 0.6
    let rel = g_s.pickFlashPos - camC
    let fpx = cx + dot(rel, right) * sc
    let fpy = cyS - dot(rel, up) * sc
    let e = pAge / 0.6
    let rad = (ctx |> hdpx(4.0)) + (ctx |> hdpx(22.0)) * (1.0 - (1.0 - e) * (1.0 - e))
    ctx |> render_ellipse_aa(float2(fpx, fpy), float2(rad, rad), px1 * 1.5, m3_add(120.0, 255.0, 200.0, 0.9 * (1.0 - e)), E3DCOLOR(0x00000000))

  // ---- exact click picking request (uses the exact frozen scan camera on screen) ---
  if data.pickSeq != g_s.lastPickSeq
    g_s.lastPickSeq = data.pickSeq
    if tUnit != null
      let useScanCam = (g_s.stage > 0 && g_s.scanScale > 0.001)
      let pickSc = useScanCam ? g_s.scanScale : sc
      if pickSc > 0.001
        var pRight = right
        var pUp = up
        var pFwd = fwd
        var pCamC = camC
        if useScanCam
          m3_cam_basis(g_s.scanYaw, g_s.scanPitch, pRight, pUp, pFwd)
          pCamC = g_s.scanCamC
        let pxs = ox + clamp(data.pickU, 0.0, 1.0) * W
        let pys = oy + clamp(data.pickV, 0.0, 1.0) * H
        let relP = pRight * ((pxs - cx) / pickSc) + pUp * ((cyS - pys) / pickSc)
        let orig = pCamC + relP - pFwd * 30.0
        m3_pick(tUnit, orig, pFwd, xray, data.eid, data.lockGen, now)

  // ---- minimal status / scan progress bar ------------------------------------
  if g_s.stage == 1 || g_s.stage == 2
    let rSpan = max(1.0, float(g_s.r1 - g_s.r0 + 1))
    let progRaw = clamp(float(g_s.curR - g_s.r0) / rSpan, 0.0, 1.0)
    let prog = g_s.stage == 1 ? (0.08 + 0.27 * progRaw) : (0.35 + 0.65 * progRaw)
    let barY = oy + H - (ctx |> hdpx(3.0))
    let barX0 = ox + (ctx |> hdpx(10.0))
    let barX1 = ox + W - (ctx |> hdpx(10.0))
    ctx |> render_rectangle_aa(float2(barX0, barY - px1), float2(barX1, barY + px1), 0.0, E3DCOLOR(0x00000000), m3_e3d(255.0, 255.0, 255.0, 0.10))
    ctx |> render_rectangle_aa(float2(barX0, barY - px1), float2(barX0 + (barX1 - barX0) * prog, barY + px1), 0.0, E3DCOLOR(0x00000000), m3_add(110.0, 220.0, 255.0, 0.95))
  elif tUnit == null
    m3_text(ctx, fctx, cx, oy + H * 0.5 - float(fontSz) * 0.6, data.eid != 0 ? "信号丢失" : "无目标", m3_e3d(140.0, 156.0, 176.0, 0.75), 0.5)
