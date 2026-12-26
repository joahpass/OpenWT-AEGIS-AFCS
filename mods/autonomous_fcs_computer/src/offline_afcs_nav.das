options indenting = 2
options no_global_variables = false
options no_global_heap = true
options stack = 65536

require ecs
require ecs.common
require %game.events
require app
require Unit
require MPlayer
require IGroundModel
require HeavyVehicleModel
require vehicle
require Dacoll
require CollisionTraces
require pathfinder
require DagorMath
require DagorDataBlock
require hud
require math
require math.base
require strings

// =========================================================================
// AEGIS AUTONOMOUS FIRE CONTROL COMPUTER (autonomous_fcs_computer v1.1.0)
// Module 2: Human-Safe NavMesh Autopilot (Instant WASD Takeover + 3-Ray
//           Obstacle Avoidance + Yaw-Rate Damping + Reverse Steer Flip)
//           + 20x20 Incremental Attackable Firing-Zone Heatmap Scanner
// =========================================================================

let private NAV_GRAVITY = 9.81
let private NAV_DRAG_CONST = 0.481056
let private NAV_HARD_RAY = ETF_LMESH | ETF_HEIGHTMAP | ETF_RI | ETF_RI_PHYS | ETF_STRUCTURES
let private NAV_TERRAIN_RAY = ETF_LMESH | ETF_HEIGHTMAP

let private NAV_ST_IDLE = 0
let private NAV_ST_DRIVING = 1
let private NAV_ST_UNSTUCK = 2
let private NAV_ST_ARRIVED = 3

let private ZONE_N = 20
let private ZONE_CELLS = 400
let private ZONE_SPAN_M = 700.0
let private ZONE_MAX_WP = 24

struct private NavState
  ackNavSeq : int = -1
  doneNavSeq : int = -1
  wpCount : int = 0
  wpIdx : int = 0
  wpX : float[24]
  wpY : float[24]
  wpZ : float[24]
  isSteppedLeg : bool = false
  finalGoal : float3 = float3(0.0, 0.0, 0.0)
  stallAnchor : float3 = float3(0.0, 0.0, 0.0)
  progressAnchor : float3 = float3(0.0, 0.0, 0.0)
  stallTimer : float = 0.0
  unstuckStartAt : float = -10.0
  unstuckUntil : float = -10.0
  unstuckDir : float = 1.0
  unstuckCount : int = 0
  pivotTimer : float = 0.0
  postUnstuckUntil : float = -10.0
  prevHullYaw : float = 0.0
  hasPrevYaw : bool = false
  hullTurnTimer : float = 0.0
  hullTurnPrevYaw : float = 0.0
  hullTurnOmega : float = 0.0
  hullStopBrakeUntil : float = -10.0
  hasHullTurnPrevYaw : bool = false
  wroteLastTick : bool = false
  lastThr : float = 0.0
  lastStr : float = 0.0
  lastBrk : float = 0.0
  navStartAt : float = -10.0
  lastLogAt : float = -10.0
  lastSimTime : float = -1.0

struct private ZoneScanState
  active : bool = false
  ackSeq : int = 0
  targetEid : int = 0
  scanSpeed : float = 250.0
  scanStartSpeed : float = 250.0
  scanCx : float = 0.34
  scanCal : float = 0.125
  scanMass : float = 25.0
  scanMassEnd : float = 25.0
  scanMassEnd1 : float = 25.0
  scanForce : float = 0.0
  scanTimeFire : float = 0.0
  scanForce1 : float = 0.0
  scanTimeFire1 : float = 0.0
  scanFireDelay : float = 0.0
  scanIsRocket : bool = false
  scanGuidMode : int = 0
  scanMaxDist : float = 0.0
  scanLength : float = 0.0
  scanDistStab : float = -1.0
  scanWdK : float = 1.0
  lastShellSig : float = 0.0
  originX : float = 0.0
  originY : float = 0.0
  originZ : float = 0.0
  targetPos : float3 = float3(0.0, 0.0, 0.0)
  cursor : int = 0
  clearCount : int = 0
  bestScore : float = -999999.0
  bestX : float = 0.0
  bestY : float = 0.0
  bestZ : float = 0.0
  hasBest : bool = false
  cells : int[400]
  autoTriggeredEid : int = 0
  autoTriggerAt : float = -10.0
  lastSimTime : float = -1.0

var private g_nav = NavState()
var private g_zone = ZoneScanState()

def private nav_finite3(v : float3) : bool
  return v.x == v.x && v.y == v.y && v.z == v.z && abs(v.x) < 1000000.0 && abs(v.y) < 1000000.0 && abs(v.z) < 1000000.0

def private nav_wrap_rad(a : float) : float
  var r = a
  while r > 3.14159265
    r -= 6.2831853
  while r < -3.14159265
    r += 6.2831853
  return r

def private nav_rear_blocked(hPos : float3; hFwd : float3; hullYaw : float) : bool
  let hFwdXZ = float3(hFwd.x, 0.0, hFwd.z)
  let hFwdLen = length(hFwdXZ)
  let rearDir = hFwdLen > 0.001 ? (-hFwdXZ / hFwdLen) : float3(-cos(hullYaw), 0.0, -sin(hullYaw))
  var clearRear = 6.0
  var nRear = float3()
  let rearHit = traceray_normalized(hPos + float3(0.0, 1.3, 0.0), rearDir, clearRear, nRear, NAV_HARD_RAY)
  return rearHit && clearRear < 3.5

// =========================================================================
// Fast RK2 Ballistic & SACLOS Clearance Evaluator for Firing-Zone Heatmap
// (Matches offline_afcs_core Mach-curve drag, 2-stage thrust & SACLOS loft!)
// =========================================================================
def private zone_wt_rocket_cd_mach(v : float) : float
  let m = max(0.0, v) / 340.3
  if m < 0.61
    return 0.308
  if m < 1.0
    return 0.308 + 0.505 * pow(m - 0.61, 2.31)
  if m < 1.4
    let dm = m - 1.0
    return 0.551 + 0.4485 * pow(dm, 0.505) * exp(-5.68 * dm)
  if m < 4.0
    return m / (0.356 * m * m + 2.237 * m - 1.4)
  return 0.3022

def private zone_rocket_stage(t : float; var outMass : float&; var outThrust : float&)
  let baseM = g_zone.scanMass > 0.05 ? g_zone.scanMass : 25.0
  let endM1 = g_zone.scanMassEnd > 0.05 ? g_zone.scanMassEnd : baseM
  let endM2 = g_zone.scanMassEnd1 > 0.05 ? g_zone.scanMassEnd1 : endM1
  let fd = max(0.0, g_zone.scanFireDelay)
  let hasS1 = (g_zone.scanForce > 10.0 && g_zone.scanTimeFire > 0.005)
  let hasS2 = (g_zone.scanForce1 > 10.0 && g_zone.scanTimeFire1 > 0.005)
  let t1End = fd + (hasS1 ? g_zone.scanTimeFire : 0.0)
  let t2End = t1End + (hasS2 ? g_zone.scanTimeFire1 : 0.0)
  if t < fd
    outMass = max(1.0, baseM)
    outThrust = 0.0
  elif hasS1 && t < t1End
    let frac = clamp((t - fd) / g_zone.scanTimeFire, 0.0, 1.0)
    outMass = max(1.0, baseM + (endM1 - baseM) * frac)
    outThrust = g_zone.scanForce
  elif hasS2 && t < t2End
    let frac = clamp((t - t1End) / g_zone.scanTimeFire1, 0.0, 1.0)
    outMass = max(1.0, endM1 + (endM2 - endM1) * frac)
    outThrust = g_zone.scanForce1
  else
    outMass = max(1.0, hasS2 ? endM2 : (endM2 < endM1 ? endM2 : endM1))
    outThrust = 0.0

def private zone_rocket_burn_end() : float
  if !g_zone.scanIsRocket
    return 0.0
  let fd = max(0.0, g_zone.scanFireDelay)
  let t1 = (g_zone.scanForce > 10.0 && g_zone.scanTimeFire > 0.005) ? g_zone.scanTimeFire : 0.0
  let t2 = (g_zone.scanForce1 > 10.0 && g_zone.scanTimeFire1 > 0.005) ? g_zone.scanTimeFire1 : 0.0
  return (t1 > 0.0 || t2 > 0.0) ? (fd + t1 + t2) : 0.0

def private zone_rocket_forces(t : float; vx : float; vy : float; pitch : float; omega : float;
                               rLen : float; dStab : float; wdK : float;
                               area : float; wingArea : float; inertia : float;
                               var outAx : float&; var outAy : float&;
                               var outAlphaStab : float&; var outAlphaDamp : float&)
  var m = g_zone.scanMass > 0.05 ? g_zone.scanMass : 25.0
  var thrustF = 0.0
  zone_rocket_stage(t, m, thrustF)
  let bx = cos(pitch)
  let by = sin(pitch)
  let v = sqrt(vx * vx + vy * vy)
  var ux = bx
  var uy = by
  if v > 0.001
    let invV = 1.0 / v
    ux = vx * invV
    uy = vy * invV
  let q = 0.5 * 1.225 * v * v
  let sinAoa = clamp(ux * by - uy * bx, -1.0, 1.0)
  let absSin = abs(sinAoa)
  let cyRaw = absSin * 2.2
  let cyMag = cyRaw > 1.0 ? max(0.0, 2.0 - cyRaw) : cyRaw
  let cy = sinAoa >= 0.0 ? cyMag : -cyMag
  let cxK = g_zone.scanCx > 0.005 ? g_zone.scanCx : 0.65
  let cxTot = cxK * zone_wt_rocket_cd_mach(v) + (cxK * 0.3) * (sinAoa * sinAoa)
  let fDrag = q * area * cxTot
  let fLift = q * wingArea * cy
  let fax = -fDrag * ux - fLift * uy
  let fay = -fDrag * uy + fLift * ux
  outAx = (thrustF * bx + fax) / m
  outAy = (thrustF * by + fay) / m - NAV_GRAVITY
  let fNormBody = fax * (-by) + fay * bx
  outAlphaStab = (-dStab * fNormBody) / inertia
  outAlphaDamp = (-0.05 * omega * q * area * rLen * wdK) / inertia

def private zone_accel_2d(vx : float; vy : float) : float2
  let v = sqrt(vx * vx + vy * vy)
  let m = g_zone.scanMass > 0.05 ? g_zone.scanMass : 25.0
  let effCx = g_zone.scanCx > 0.005 ? g_zone.scanCx : 0.34
  let cal = g_zone.scanCal > 0.005 ? g_zone.scanCal : 0.125
  let dragK = NAV_DRAG_CONST * effCx * cal * cal / m
  let dragF = dragK * v
  return float2(-dragF * vx, -dragF * vy - NAV_GRAVITY)

def private zone_rk2_substep(dt : float;
                             var x : float&; var y : float&;
                             var vx : float&; var vy : float&;
                             var pitch : float&; var omega : float&;
                             var t : float&)
  if !g_zone.scanIsRocket
    let a1 = zone_accel_2d(vx, vy)
    let mvx = vx + 0.5 * dt * a1.x
    let mvy = vy + 0.5 * dt * a1.y
    let a2 = zone_accel_2d(mvx, mvy)
    x += dt * mvx
    y += dt * mvy
    vx += dt * a2.x
    vy += dt * a2.y
    t += dt
    return
  let cal = g_zone.scanCal > 0.005 ? g_zone.scanCal : 0.125
  let mass0 = g_zone.scanMass > 0.05 ? g_zone.scanMass : 25.0
  let rLen = g_zone.scanLength > 0.05 ? g_zone.scanLength : (4.0 * cal)
  let dStab = g_zone.scanDistStab >= 0.0 ? g_zone.scanDistStab : (0.3 * rLen)
  let wdK = g_zone.scanWdK > 0.001 ? g_zone.scanWdK : 1.0
  let area = 0.78539816 * cal * cal
  let wingArea = 0.3 * rLen * cal
  let rCyl = 0.5 * cal
  let inertia = max(0.005, mass0 * (3.0 * rCyl * rCyl + rLen * rLen) / 12.0)

  var ax1 = 0.0
  var ay1 = 0.0
  var aStab1 = 0.0
  var aDamp1 = 0.0
  zone_rocket_forces(t, vx, vy, pitch, omega, rLen, dStab, wdK, area, wingArea, inertia, ax1, ay1, aStab1, aDamp1)
  let halfDt = 0.5 * dt
  let mvx = vx + halfDt * ax1
  let mvy = vy + halfDt * ay1
  let omNoDamp1 = omega + halfDt * aStab1
  let dOmDamp1 = halfDt * aDamp1
  let mOmega = abs(dOmDamp1) > abs(omNoDamp1) ? 0.0 : clamp(omNoDamp1 + dOmDamp1, -15.0, 15.0)
  let mPitch = pitch + halfDt * mOmega

  var ax2 = 0.0
  var ay2 = 0.0
  var aStab2 = 0.0
  var aDamp2 = 0.0
  zone_rocket_forces(t + halfDt, mvx, mvy, mPitch, mOmega, rLen, dStab, wdK, area, wingArea, inertia, ax2, ay2, aStab2, aDamp2)
  x += dt * mvx
  y += dt * mvy
  vx += dt * ax2
  vy += dt * ay2
  let omNoDamp2 = omega + dt * aStab2
  let dOmDamp2 = dt * aDamp2
  omega = abs(dOmDamp2) > abs(omNoDamp2) ? 0.0 : clamp(omNoDamp2 + dOmDamp2, -15.0, 15.0)
  pitch += dt * mOmega
  t += dt

def private zone_rk2_step(dt : float;
                          var x : float&; var y : float&;
                          var vx : float&; var vy : float&;
                          var pitch : float&; var omega : float&;
                          var t : float&)
  if !g_zone.scanIsRocket
    zone_rk2_substep(dt, x, y, vx, vy, pitch, omega, t)
    return
  let burnEnd = zone_rocket_burn_end()
  let inBurn = (burnEnd > 0.0 && t < burnEnd + 0.015)
  let maxH = inBurn ? 0.01 : 0.02
  if dt <= maxH + 0.0001 && !inBurn
    zone_rk2_substep(dt, x, y, vx, vy, pitch, omega, t)
    return
  let fd = max(0.0, g_zone.scanFireDelay)
  let hasS1 = (g_zone.scanForce > 10.0 && g_zone.scanTimeFire > 0.005)
  let hasS2 = (g_zone.scanForce1 > 10.0 && g_zone.scanTimeFire1 > 0.005)
  let t1End = fd + (hasS1 ? g_zone.scanTimeFire : 0.0)
  let t2End = t1End + (hasS2 ? g_zone.scanTimeFire1 : 0.0)
  var rem = dt
  for _sub in range(16)
    if rem <= 0.00001
      break
    var h = min(rem, maxH)
    if inBurn
      if t < fd && t + h > fd
        h = fd - t
      elif hasS1 && t < t1End && t + h > t1End
        h = t1End - t
      elif hasS2 && t < t2End && t + h > t2End
        h = t2End - t
    if h <= 0.00001
      h = min(rem, 0.005)
    zone_rk2_substep(h, x, y, vx, vy, pitch, omega, t)
    rem -= h

def private zone_rk2_end_y(th : float; v0 : float; targetR : float) : float
  let lCos = cos(th)
  let lSin = sin(th)
  var x = 0.0
  var y = 0.0
  var vx = v0 * lCos
  var vy = v0 * lSin
  var pitch = th
  var omega = 0.0
  var t = 0.0
  let dt = 0.05
  for _s in range(500)
    let px = x
    let py = y
    zone_rk2_step(dt, x, y, vx, vy, pitch, omega, t)
    if x >= targetR
      let f = x > px ? clamp((targetR - px) / (x - px), 0.0, 1.0) : 1.0
      return py + (y - py) * f
    if y < -2000.0 || (vx < 2.0 && t > 1.0)
      break
  return -99999.0

def private zone_cell_has_firing_solution(muzzle : float3; target : float3) : int
  let dx = target.x - muzzle.x
  let dy = target.y - muzzle.y
  let dz = target.z - muzzle.z
  let hr = sqrt(dx * dx + dz * dz)
  let ux = hr > 0.001 ? (dx / hr) : 1.0
  let uz = hr > 0.001 ? (dz / hr) : 0.0

  // Guided missiles (SACLOS / MCLOS) are unsupported; return unreachable cleanly
  if g_zone.scanGuidMode >= 2
    return 0

  let hasThrust = zone_rocket_burn_end() > 0.0
  let v0 = hasThrust ? max(0.05, g_zone.scanStartSpeed) : (g_zone.scanIsRocket ? (g_zone.scanStartSpeed > 15.0 ? g_zone.scanStartSpeed : g_zone.scanSpeed) : g_zone.scanSpeed)
  let maxRange = (g_zone.scanIsRocket && g_zone.scanMaxDist > 200.0) ? min(14500.0, g_zone.scanMaxDist) : 4500.0
  if hr < 20.0 || hr > maxRange || (!hasThrust && v0 < 20.0)
    return 0

  let los = atan2(dy, hr)
  if los >= 0.77 || los < -0.25
    return 0
  // Bracket + 7-step bisection on real RK2 arc -> < 1.0m terminal height accuracy!
  var lo = los
  var hi = 0.0
  var found = false
  for step in range(1, 10)
    let cand = los + (0.785 - los) * (float(step) / 9.0)
    if zone_rk2_end_y(cand, v0, hr) >= dy
      hi = cand
      found = true
      break
    lo = cand
  if !found
    return 0
  for _it in range(7)
    let mid = 0.5 * (lo + hi)
    if zone_rk2_end_y(mid, v0, hr) >= dy
      hi = mid
    else
      lo = mid
  let th = 0.5 * (lo + hi)
  if th > 0.78 || th < -0.22
    return 0

  let rStart = 4.5
  let rEnd = max(rStart + 2.0, hr - 4.0)
  let segs = 10
  let stepR = (rEnd - rStart) / float(segs)

  let lCos = cos(th)
  let lSin = sin(th)
  var x = 0.0
  var y = 0.0
  var vx = v0 * lCos
  var vy = v0 * lSin
  var pitch = th
  var omega = 0.0
  var t = 0.0
  var started = false
  var prevP = muzzle
  var nextR = rStart
  var segIdx = 0
  var minClear = 999.0
  let dt = 0.04

  for _s in range(600)
    let px = x
    let py = y
    zone_rk2_step(dt, x, y, vx, vy, pitch, omega, t)
    if !started && x >= rStart
      let f = x > px ? clamp((rStart - px) / (x - px), 0.0, 1.0) : 1.0
      prevP = float3(muzzle.x + ux * rStart, muzzle.y + py + (y - py) * f, muzzle.z + uz * rStart)
      started = true
      nextR = rStart + stepR
    if !started
      continue
    let done = x >= rEnd
    if x >= nextR || done
      let cxR = min(x, rEnd)
      let f = x > px ? clamp((cxR - px) / (x - px), 0.0, 1.0) : 1.0
      let curP = float3(muzzle.x + ux * cxR, muzzle.y + py + (y - py) * f, muzzle.z + uz * cxR)
      let seg = curP - prevP
      let sLen = length(seg)
      if sLen > 0.3
        var dHit = sLen
        var nHit = float3()
        if traceray_normalized(prevP, seg / sLen, dHit, nHit, NAV_HARD_RAY)
          return 0
      if segIdx == 3 || segIdx == 7
        var dDown = 25.0
        var nDown = float3()
        if traceray_normalized(curP, float3(0.0, -1.0, 0.0), dDown, nDown, NAV_HARD_RAY)
          if dDown < minClear
            minClear = dDown
      prevP = curP
      segIdx++
      nextR += stepR
    if done
      return minClear < 3.0 ? 1 : 2
    if y < -2000.0 || (vx < 2.0 && t > 1.0)
      break
  return 0

// =========================================================================
// NavMesh Path Builder + Path Streamer to M-Map
// =========================================================================
def private nav_build_path(startPos : float3; rawGoal : float3; navSeq : int; preserveWrote : bool = false) : bool
  g_nav.wpCount = 0
  g_nav.wpIdx = 0
  g_nav.stallTimer = 0.0
  g_nav.stallAnchor = startPos
  g_nav.progressAnchor = startPos
  g_nav.unstuckCount = 0
  g_nav.unstuckStartAt = -10.0
  g_nav.unstuckUntil = -10.0
  g_nav.unstuckDir = 1.0
  g_nav.pivotTimer = 0.0
  g_nav.postUnstuckUntil = -10.0
  if !preserveWrote
    g_nav.wroteLastTick = false
    g_nav.lastBrk = 0.0
  g_nav.hasPrevYaw = false
  g_nav.isSteppedLeg = false
  g_nav.finalGoal = rawGoal

  // Resolve real ground height at destination (rawGoal.y from M-map is 0.0)
  var goalY = startPos.y
  let topY = startPos.y + 260.0
  var dTerr = 620.0
  var nTerr = float3()
  if traceray_normalized(float3(rawGoal.x, topY, rawGoal.z), float3(0.0, -1.0, 0.0), dTerr, nTerr, NAV_TERRAIN_RAY)
    goalY = topY - dTerr
  var goalPos = float3(rawGoal.x, goalY, rawGoal.z)

  var gotNavMesh = false
  let navMeshLoaded = pathfinder_is_loaded_ex(1)
  if navMeshLoaded
    // Try standard search extents, then wide extents for edge/off-road clicks, then 260m stepped relay for far clicks!
    for attempt in range(3)
      if gotNavMesh
        break
      var queryGoal = goalPos
      var ext = float3(30.0, 48.0, 30.0)
      if attempt == 1
        ext = float3(75.0, 65.0, 75.0)
      elif attempt == 2
        let toG = float3(goalPos.x - startPos.x, 0.0, goalPos.z - startPos.z)
        let dG = length(toG)
        if dG <= 280.0
          break
        let stepDir = toG / dG
        let midX = startPos.x + stepDir.x * 260.0
        let midZ = startPos.z + stepDir.z * 260.0
        var midY = startPos.y
        var dM = 620.0
        var nM = float3()
        if traceray_normalized(float3(midX, topY, midZ), float3(0.0, -1.0, 0.0), dM, nM, NAV_TERRAIN_RAY)
          midY = topY - dM
        queryGoal = float3(midX, midY, midZ)
        ext = float3(60.0, 60.0, 60.0)
        g_nav.isSteppedLeg = true

      find_path_ex(1, startPos, queryGoal, ext, 8.0, 2.0, null) <| $(path : array<float3>#)
        let n = length(path)
        if n >= 2
          gotNavMesh = true
          g_nav.wpCount = 0
          let stride = max(1, (n + ZONE_MAX_WP - 1) / ZONE_MAX_WP)
          var idx = 1
          while idx < n && g_nav.wpCount < ZONE_MAX_WP - 1
            let p = path[idx]
            if nav_finite3(p)
              g_nav.wpX[g_nav.wpCount] = p.x
              g_nav.wpY[g_nav.wpCount] = p.y
              g_nav.wpZ[g_nav.wpCount] = p.z
              g_nav.wpCount++
            idx += stride
          let lastP = path[n - 1]
          if nav_finite3(lastP) && g_nav.wpCount < ZONE_MAX_WP
            g_nav.wpX[g_nav.wpCount] = lastP.x
            g_nav.wpY[g_nav.wpCount] = lastP.y
            g_nav.wpZ[g_nav.wpCount] = lastP.z
            g_nav.wpCount++

  if !gotNavMesh || g_nav.wpCount == 0
    g_nav.isSteppedLeg = false
    // Check only immediate 22m corridor so far hills/buildings don't falsely reject long-range driving!
    let directSeg = float3(goalPos.x - startPos.x, 0.0, goalPos.z - startPos.z)
    let dLen = length(directSeg)
    var blockedNear = false
    if dLen > 8.0
      let dirXZ = directSeg / dLen
      let checkLen = min(22.0, dLen - 3.0)
      var dHit = checkLen
      var nHit = float3()
      if checkLen > 2.0 && traceray_normalized(startPos + float3(0.0, 1.5, 0.0), dirXZ, dHit, nHit, NAV_HARD_RAY)
        blockedNear = true
    if navMeshLoaded && blockedNear && dLen < 35.0
      print("WTOFFLINE AFCS NAV path_unreachable goal=({goalPos.x},{goalPos.z})\n")
      return false
    g_nav.wpX[0] = goalPos.x
    g_nav.wpY[0] = goalPos.y
    g_nav.wpZ[0] = goalPos.z
    g_nav.wpCount = 1

  print("WTOFFLINE AFCS NAV path_built navMesh={gotNavMesh} wps={g_nav.wpCount} start=({startPos.x},{startPos.z}) goal=({goalPos.x},{goalPos.z})\n")
  using() <| $(var pb : DataBlock)
    add(pb, "active", true)
    add(pb, "navSeq", navSeq)
    add(pb, "goalX", g_nav.wpX[g_nav.wpCount - 1])
    add(pb, "goalZ", g_nav.wpZ[g_nav.wpCount - 1])
    add(pb, "x0", startPos.x)
    add(pb, "z0", startPos.z)
    var outCnt = 1
    var lastX = startPos.x
    var lastZ = startPos.z
    for i in range(g_nav.wpCount)
      if outCnt >= 32
        break
      let wx = g_nav.wpX[i]
      let wz = g_nav.wpZ[i]
      if (wx - lastX) * (wx - lastX) + (wz - lastZ) * (wz - lastZ) < 1.0 && i + 1 < g_nav.wpCount
        continue
      add(pb, "x{outCnt}", wx)
      add(pb, "z{outCnt}", wz)
      lastX = wx
      lastZ = wz
      outCnt++
    add(pb, "count", outCnt)
    hud_notify_script("wtoffline_afcs_nav_path", pb)
  return true

// =========================================================================
// Human-Safe Autonomous Ground Driving Controller
// - Detects physical WASD / Space BEFORE writing producedCT -> ZERO fighting!
// - Caps autopilot axes at <= 0.88 so keyboard +/-1.0 is ALWAYS 100% detectable!
// - 3-Ray obstacle whiskers + yaw-rate damping + reverse steer polarity flip!
// =========================================================================
[es(tag=server, after=aimod_ground_nav_es)]
def wtoffline_afcs_nav_es(act : UpdateStageInfoAct;
                          afcs__enabled : bool;
                          afcs__aimActive : bool;
                          afcs__hullAssist : bool;
                          afcs__hullThrottle : bool;
                          afcs__hullTurnErrRad : float;
                          var afcs__navActive : bool&;
                          afcs__navSeq : int;
                          afcs__navGoal : float3;
                          var afcs__navDistM : float&;
                          var afcs__navStatus : int&)
  if !afcs__enabled
    g_nav.wroteLastTick = false
    g_nav.lastBrk = 0.0
    return
  let player = player_get_local()
  let hero = player != null ? getControlledUnit(*player) : null
  if hero == null || !hero.isAlive || hero.isDelayed || hero.isLoading || as_gm(hero) == null
    afcs__navActive = false
    afcs__navStatus = NAV_ST_IDLE
    g_nav.wroteLastTick = false
    g_nav.lastBrk = 0.0
    return

  let now = float(get_app().usefulTotalTime)
  if g_nav.lastSimTime >= 0.0 && now < g_nav.lastSimTime - 0.5
    g_nav.ackNavSeq = -1
    g_nav.doneNavSeq = -1
    g_nav.wpCount = 0
    g_nav.wpIdx = 0
    g_nav.stallTimer = 0.0
    g_nav.unstuckStartAt = -10.0
    g_nav.unstuckUntil = -10.0
    g_nav.unstuckCount = 0
    g_nav.pivotTimer = 0.0
    g_nav.postUnstuckUntil = -10.0
    g_nav.hasPrevYaw = false
    g_nav.hullTurnTimer = 0.0
    g_nav.hasHullTurnPrevYaw = false
    g_nav.wroteLastTick = false
    g_nav.lastThr = 0.0
    g_nav.lastStr = 0.0
    g_nav.lastBrk = 0.0
    g_nav.lastLogAt = -10.0
  g_nav.lastSimTime = now

  if !afcs__navActive
    g_nav.unstuckUntil = -10.0
    g_nav.unstuckCount = 0
    g_nav.pivotTimer = 0.0
    g_nav.postUnstuckUntil = -10.0
    g_nav.hasPrevYaw = false
    if afcs__navStatus == NAV_ST_DRIVING || afcs__navStatus == NAV_ST_UNSTUCK
      afcs__navStatus = NAV_ST_IDLE
    if afcs__hullAssist && afcs__aimActive && abs(afcs__hullTurnErrRad) > 0.045
      var manualInput = false
      query(hero.eid) <| $ [es] (vehicle_net_phys : VehiclePhysActor)
        let mThr = ground_control_state_getAxisValue(vehicle_net_phys.phys.producedCT, EGroundControlAxis.GCA_THROTTLE)
        let mStr = ground_control_state_getAxisValue(vehicle_net_phys.phys.producedCT, EGroundControlAxis.GCA_STEERING)
        let mBrkL = ground_control_state_getAxisValue(vehicle_net_phys.phys.producedCT, EGroundControlAxis.GCA_BRAKE_LEFT)
        let mBrkR = ground_control_state_getAxisValue(vehicle_net_phys.phys.producedCT, EGroundControlAxis.GCA_BRAKE_RIGHT)
        let mHand = ground_control_state_getAxisValue(vehicle_net_phys.phys.producedCT, EGroundControlAxis.GCA_HAND_BRAKE)
        let mFull = abs(mThr) >= 0.92 || abs(mStr) >= 0.92 || mBrkL > 0.15 || mBrkR > 0.15 || mHand > 0.15
        let mFirst = !g_nav.wroteLastTick && (abs(mThr) > 0.15 || abs(mStr) > 0.15)
        let mDiff = g_nav.wroteLastTick && ((abs(mThr) > 0.15 && abs(mThr - g_nav.lastThr) > 0.25) || (abs(mStr) > 0.15 && abs(mStr - g_nav.lastStr) > 0.25))
        if mFull || mFirst || mDiff
          manualInput = true
      if manualInput
        g_nav.hullTurnTimer = 0.0
        g_nav.hullTurnOmega = 0.0
        g_nav.hullStopBrakeUntil = -10.0
        g_nav.hasHullTurnPrevYaw = false
        g_nav.wroteLastTick = false
        g_nav.lastBrk = 0.0
        return
      // Sign check: nav uses hullYaw = atan2(z, x) with +1.0 steer sign,
      // while core computes wishAx/barAx = atan2(-z, x), so signedErr = -afcs__hullTurnErrRad.
      let curYaw = atan2(hero.unitTm[0].z, hero.unitTm[0].x)
      let dt = clamp(act.dt, 0.005, 0.05)
      let rawOmega = g_nav.hasHullTurnPrevYaw ? clamp(nav_wrap_rad(curYaw - g_nav.hullTurnPrevYaw) / dt, -2.5, 2.5) : 0.0
      g_nav.hullTurnOmega = g_nav.hullTurnOmega * 0.65 + rawOmega * 0.35
      g_nav.hullTurnPrevYaw = curYaw
      g_nav.hasHullTurnPrevYaw = true
      if abs(g_nav.hullTurnOmega) < 0.06
        g_nav.hullTurnTimer = min(2.0, g_nav.hullTurnTimer + dt)
      else
        g_nav.hullTurnTimer = max(0.0, g_nav.hullTurnTimer - dt * 2.0)
      let signedErr = -afcs__hullTurnErrRad
      let pd = signedErr * 2.4 - g_nav.hullTurnOmega * 0.85
      var cmdStr = abs(pd) < 0.04 ? 0.0 : clamp(pd, -0.82, 0.82)
      if abs(signedErr) > 0.09 && abs(g_nav.hullTurnOmega) < 0.04 && abs(cmdStr) < 0.24
        cmdStr = signedErr >= 0.0 ? 0.24 : -0.24
      let cmdThr = (afcs__hullThrottle && g_nav.hullTurnTimer >= 0.65 && abs(signedErr) > 0.10) ? 0.45 : 0.0
      g_nav.hullStopBrakeUntil = now + 0.22
      query(hero.eid) <| $ [es] (var vehicle_net_phys : VehiclePhysActor&)
        vehicle_net_phys.phys.producedCT |> ground_control_state_setAutomaticTransmission(true)
        vehicle_net_phys.phys.producedCT |> ground_control_state_setCruiseControl(int8(0))
        vehicle_net_phys.phys.producedCT |> ground_control_state_setAxisValue(EGroundControlAxis.GCA_THROTTLE, cmdThr)
        vehicle_net_phys.phys.producedCT |> ground_control_state_setAxisValue(EGroundControlAxis.GCA_STEERING, cmdStr)
        vehicle_net_phys.phys.producedCT |> ground_control_state_setAxisValue(EGroundControlAxis.GCA_BRAKE_LEFT, 0.0)
        vehicle_net_phys.phys.producedCT |> ground_control_state_setAxisValue(EGroundControlAxis.GCA_BRAKE_RIGHT, 0.0)
        vehicle_net_phys.phys.producedCT |> ground_control_state_setAxisValue(EGroundControlAxis.GCA_CLUTCH, 0.0)
        vehicle_net_phys.phys.producedCT |> ground_control_state_setAxisValue(EGroundControlAxis.GCA_HAND_BRAKE, 0.0)
      g_nav.lastThr = cmdThr
      g_nav.lastStr = cmdStr
      g_nav.lastBrk = 0.0
      g_nav.wroteLastTick = true
      return
    g_nav.hullTurnTimer = 0.0
    g_nav.hullTurnOmega = 0.0
    g_nav.hasHullTurnPrevYaw = false
    if g_nav.wroteLastTick
      var manualStopBreak = false
      query(hero.eid) <| $ [es] (vehicle_net_phys : VehiclePhysActor)
        let mThr = ground_control_state_getAxisValue(vehicle_net_phys.phys.producedCT, EGroundControlAxis.GCA_THROTTLE)
        let mStr = ground_control_state_getAxisValue(vehicle_net_phys.phys.producedCT, EGroundControlAxis.GCA_STEERING)
        let mBrkL = ground_control_state_getAxisValue(vehicle_net_phys.phys.producedCT, EGroundControlAxis.GCA_BRAKE_LEFT)
        let mBrkR = ground_control_state_getAxisValue(vehicle_net_phys.phys.producedCT, EGroundControlAxis.GCA_BRAKE_RIGHT)
        let mHand = ground_control_state_getAxisValue(vehicle_net_phys.phys.producedCT, EGroundControlAxis.GCA_HAND_BRAKE)
        let brkOverride = (afcs__hullAssist && g_nav.hullStopBrakeUntil > -5.0) ? (mBrkL > 0.65 || mBrkR > 0.65) : (mBrkL > 0.15 || mBrkR > 0.15)
        if abs(mThr) > 0.15 || abs(mStr) > 0.15 || brkOverride || mHand > 0.15
          manualStopBreak = true
      if manualStopBreak
        g_nav.hullStopBrakeUntil = -10.0
        g_nav.lastThr = 0.0
        g_nav.lastStr = 0.0
        g_nav.lastBrk = 0.0
        g_nav.wroteLastTick = false
        return
      if afcs__hullAssist && afcs__aimActive && now < g_nav.hullStopBrakeUntil
        query(hero.eid) <| $ [es] (var vehicle_net_phys : VehiclePhysActor&)
          vehicle_net_phys.phys.producedCT |> ground_control_state_setAxisValue(EGroundControlAxis.GCA_THROTTLE, 0.0)
          vehicle_net_phys.phys.producedCT |> ground_control_state_setAxisValue(EGroundControlAxis.GCA_STEERING, 0.0)
          vehicle_net_phys.phys.producedCT |> ground_control_state_setAxisValue(EGroundControlAxis.GCA_BRAKE_LEFT, 0.45)
          vehicle_net_phys.phys.producedCT |> ground_control_state_setAxisValue(EGroundControlAxis.GCA_BRAKE_RIGHT, 0.45)
        g_nav.lastThr = 0.0
        g_nav.lastStr = 0.0
        g_nav.lastBrk = 0.45
        return
      g_nav.hullStopBrakeUntil = -10.0
      query(hero.eid) <| $ [es] (var vehicle_net_phys : VehiclePhysActor&)
        vehicle_net_phys.phys.producedCT |> ground_control_state_setAxisValue(EGroundControlAxis.GCA_THROTTLE, 0.0)
        vehicle_net_phys.phys.producedCT |> ground_control_state_setAxisValue(EGroundControlAxis.GCA_STEERING, 0.0)
        vehicle_net_phys.phys.producedCT |> ground_control_state_setAxisValue(EGroundControlAxis.GCA_BRAKE_LEFT, 0.0)
        vehicle_net_phys.phys.producedCT |> ground_control_state_setAxisValue(EGroundControlAxis.GCA_BRAKE_RIGHT, 0.0)
      g_nav.lastThr = 0.0
      g_nav.lastStr = 0.0
      g_nav.lastBrk = 0.0
      g_nav.wroteLastTick = false
    return

  // Never re-activate an already finished/aborted/taken-over navSeq!
  g_nav.hullTurnTimer = 0.0
  g_nav.hullTurnOmega = 0.0
  g_nav.hullStopBrakeUntil = -10.0
  g_nav.hasHullTurnPrevYaw = false
  if afcs__navSeq == g_nav.doneNavSeq
    afcs__navActive = false
    g_nav.wroteLastTick = false
    g_nav.lastBrk = 0.0
    return

  // Reset per-nav start grace timer immediately on a new navSeq (prevents cruise-control / residual-axis false takeover!)
  let isNewSeq = (g_nav.ackNavSeq != afcs__navSeq)
  if isNewSeq
    g_nav.navStartAt = now
    g_nav.wroteLastTick = false
    g_nav.lastBrk = 0.0
  let inStartGrace = isNewSeq || (now >= g_nav.navStartAt && (now - g_nav.navStartAt) < 0.35)

  // STEP 1: Check for physical human WASD / Space / independent track brake override (0-delay even during start grace)
  var humanOverride = false
  query(hero.eid) <| $ [es] (vehicle_net_phys : VehiclePhysActor)
    let pThr = ground_control_state_getAxisValue(vehicle_net_phys.phys.producedCT, EGroundControlAxis.GCA_THROTTLE)
    let pStr = ground_control_state_getAxisValue(vehicle_net_phys.phys.producedCT, EGroundControlAxis.GCA_STEERING)
    let pBrkL = ground_control_state_getAxisValue(vehicle_net_phys.phys.producedCT, EGroundControlAxis.GCA_BRAKE_LEFT)
    let pBrkR = ground_control_state_getAxisValue(vehicle_net_phys.phys.producedCT, EGroundControlAxis.GCA_BRAKE_RIGHT)
    let pHand = ground_control_state_getAxisValue(vehicle_net_phys.phys.producedCT, EGroundControlAxis.GCA_HAND_BRAKE)
    if inStartGrace
      let brkHitGrace = (pBrkL >= 0.35 || pBrkR >= 0.35) && (!g_nav.wroteLastTick || pBrkL >= 0.90 || pBrkR >= 0.90 || abs(pBrkL - g_nav.lastBrk) > 0.15 || abs(pBrkR - g_nav.lastBrk) > 0.15)
      if abs(pThr) >= 0.90 || abs(pStr) >= 0.90 || brkHitGrace || pHand >= 0.20
        humanOverride = true
    elif g_nav.wroteLastTick
      let keyFull = abs(pThr) >= 0.95 || abs(pStr) >= 0.95 || pHand >= 0.25
      let keyDiff = (abs(pThr) > 0.15 && abs(pThr - g_nav.lastThr) > 0.25) || (abs(pStr) > 0.15 && abs(pStr - g_nav.lastStr) > 0.25)
      let brkHit = (pBrkL >= 0.25 || pBrkR >= 0.25) && (pBrkL >= 0.90 || pBrkR >= 0.90 || abs(pBrkL - g_nav.lastBrk) > 0.15 || abs(pBrkR - g_nav.lastBrk) > 0.15)
      if keyFull || keyDiff || brkHit
        humanOverride = true
  if humanOverride
    afcs__navActive = false
    afcs__navStatus = NAV_ST_IDLE
    g_nav.doneNavSeq = afcs__navSeq
    g_nav.wroteLastTick = false
    g_nav.lastThr = 0.0
    g_nav.lastStr = 0.0
    g_nav.lastBrk = 0.0
    g_nav.stallTimer = 0.0
    g_nav.unstuckStartAt = -10.0
    g_nav.unstuckUntil = -10.0
    g_nav.unstuckCount = 0
    g_nav.pivotTimer = 0.0
    g_nav.postUnstuckUntil = -10.0
    g_nav.hasPrevYaw = false
    print("WTOFFLINE AFCS NAV manual_takeover_detected navSeq={afcs__navSeq}\n")
    using() <| $(var ab : DataBlock)
      add(ab, "status", "manual_takeover")
      add(ab, "navSeq", afcs__navSeq)
      hud_notify_script("wtoffline_afcs_nav_done", ab)
    return

  let hPos = hero.pos
  if isNewSeq
    g_nav.ackNavSeq = afcs__navSeq
    g_nav.navStartAt = now
    if !nav_build_path(hPos, afcs__navGoal, afcs__navSeq)
      afcs__navActive = false
      afcs__navStatus = NAV_ST_IDLE
      g_nav.doneNavSeq = afcs__navSeq
      using() <| $(var ab : DataBlock)
        add(ab, "status", "unreachable")
        add(ab, "navSeq", afcs__navSeq)
        hud_notify_script("wtoffline_afcs_nav_done", ab)
      return

  if g_nav.wpCount <= 0
    afcs__navActive = false
    afcs__navStatus = NAV_ST_IDLE
    g_nav.doneNavSeq = afcs__navSeq
    using() <| $(var ab : DataBlock)
      add(ab, "status", "unreachable")
      add(ab, "navSeq", afcs__navSeq)
      hud_notify_script("wtoffline_afcs_nav_done", ab)
    return

  // Advance passed waypoints
  while g_nav.wpIdx < g_nav.wpCount - 1
    let wdx = g_nav.wpX[g_nav.wpIdx] - hPos.x
    let wdz = g_nav.wpZ[g_nav.wpIdx] - hPos.z
    if (wdx * wdx + wdz * wdz) < 100.0
      g_nav.wpIdx++
    else
      break

  // Check arrival against ACTUAL reachable path endpoint; if on stepped long-range leg, relay to next leg!
  let endX = g_nav.wpX[g_nav.wpCount - 1]
  let endZ = g_nav.wpZ[g_nav.wpCount - 1]
  let goalDx = endX - hPos.x
  let goalDz = endZ - hPos.z
  let legDist = sqrt(goalDx * goalDx + goalDz * goalDz)
  let totalDx = g_nav.finalGoal.x - hPos.x
  let totalDz = g_nav.finalGoal.z - hPos.z
  let totalDist = sqrt(totalDx * totalDx + totalDz * totalDz)
  if g_nav.isSteppedLeg && legDist < 42.0
    if totalDist < 10.0
      g_nav.isSteppedLeg = false
    else
      if !nav_build_path(hPos, g_nav.finalGoal, afcs__navSeq, true)
        afcs__navActive = false
        afcs__navStatus = NAV_ST_IDLE
        g_nav.doneNavSeq = afcs__navSeq
        g_nav.wroteLastTick = false
        using() <| $(var ab : DataBlock)
          add(ab, "status", "unreachable")
          add(ab, "navSeq", afcs__navSeq)
          hud_notify_script("wtoffline_afcs_nav_done", ab)
      return
  let goalDist = g_nav.isSteppedLeg ? totalDist : legDist
  afcs__navDistM = goalDist

  if (legDist < 6.5 && !g_nav.isSteppedLeg) || totalDist < 6.5
    let arrRemDist = length(float3(afcs__navGoal.x - hPos.x, 0.0, afcs__navGoal.z - hPos.z))
    let doneStatus = arrRemDist < 12.0 ? "arrived" : "arrived_near"
    query(hero.eid) <| $ [es] (var vehicle_net_phys : VehiclePhysActor&)
      vehicle_net_phys.phys.producedCT |> ground_control_state_setAutomaticTransmission(true)
      vehicle_net_phys.phys.producedCT |> ground_control_state_setAxisValue(EGroundControlAxis.GCA_THROTTLE, 0.0)
      vehicle_net_phys.phys.producedCT |> ground_control_state_setAxisValue(EGroundControlAxis.GCA_STEERING, 0.0)
      vehicle_net_phys.phys.producedCT |> ground_control_state_setAxisValue(EGroundControlAxis.GCA_BRAKE_LEFT, 0.85)
      vehicle_net_phys.phys.producedCT |> ground_control_state_setAxisValue(EGroundControlAxis.GCA_BRAKE_RIGHT, 0.85)
    afcs__navActive = false
    afcs__navStatus = NAV_ST_ARRIVED
    g_nav.doneNavSeq = afcs__navSeq
    g_nav.wroteLastTick = false
    g_nav.lastBrk = 0.0
    print("WTOFFLINE AFCS NAV {doneStatus} dist={goalDist} rem={arrRemDist} navSeq={afcs__navSeq}\n")
    using() <| $(var ab : DataBlock)
      add(ab, "status", doneStatus)
      add(ab, "remDistM", arrRemDist)
      add(ab, "navSeq", afcs__navSeq)
      hud_notify_script("wtoffline_afcs_nav_done", ab)
    return

  // Compute hull heading & angular velocity (matches aimod_ground_runtime.das:8086)
  let hFwd = hero.unitTm[0]
  let hullYaw = atan2(hFwd.z, hFwd.x)
  let dt = clamp(act.dt, 0.005, 0.05)
  var omegaYaw = 0.0
  if g_nav.hasPrevYaw
    omegaYaw = clamp(nav_wrap_rad(hullYaw - g_nav.prevHullYaw) / dt, -3.0, 3.0)
  g_nav.prevHullYaw = hullYaw
  g_nav.hasPrevYaw = true
  let vFwd = dot(hero.vel, hFwd)

  // 3-Ray Front Obstacle Whiskers (center 15m, left +28 deg 12m, right -28 deg 12m)
  let rayOrig = hPos + float3(0.0, 1.15, 0.0) + normalize(float3(hFwd.x, 0.0, hFwd.z)) * 2.2
  var clearC = 15.0
  var clearL = 12.0
  var clearR = 12.0
  var nTmp = float3()
  let dC = float3(cos(hullYaw), 0.0, sin(hullYaw))
  let dL = float3(cos(hullYaw + 0.48), 0.0, sin(hullYaw + 0.48))
  let dR = float3(cos(hullYaw - 0.48), 0.0, sin(hullYaw - 0.48))
  traceray_normalized(rayOrig, dC, clearC, nTmp, NAV_HARD_RAY)
  traceray_normalized(rayOrig, dL, clearL, nTmp, NAV_HARD_RAY)
  traceray_normalized(rayOrig, dR, clearR, nTmp, NAV_HARD_RAY)

  // Anti-stuck monitor (never falsely stall while cleanly pivoting on open ground!)
  if now < g_nav.unstuckStartAt || now >= g_nav.unstuckUntil
    let progDist = length(float3(hPos.x - g_nav.progressAnchor.x, 0.0, hPos.z - g_nav.progressAnchor.z))
    if progDist > 4.0
      g_nav.progressAnchor = hPos
      g_nav.unstuckCount = 0
  else
    g_nav.progressAnchor = hPos

  let movedSq = length_sq(hPos - g_nav.stallAnchor)
  if movedSq > 3.5
    g_nav.stallAnchor = hPos
    g_nav.stallTimer = 0.0
  elif clearC > 7.0 && abs(omegaYaw) > 0.12
    g_nav.stallTimer = max(0.0, g_nav.stallTimer - dt * 1.5)
  else
    g_nav.stallTimer += dt
    let blockedAhead = clearC < 5.0 && abs(vFwd) < 0.8
    if (g_nav.stallTimer > 2.6 || (blockedAhead && g_nav.stallTimer > 1.2)) && (now < g_nav.unstuckStartAt || now > g_nav.unstuckUntil)
      g_nav.stallTimer = 0.0
      g_nav.unstuckCount++
      if g_nav.unstuckCount >= 5
        afcs__navActive = false
        afcs__navStatus = NAV_ST_IDLE
        g_nav.doneNavSeq = afcs__navSeq
        g_nav.wroteLastTick = false
        g_nav.lastBrk = 0.0
        print("WTOFFLINE AFCS NAV stuck_abort\n")
        using() <| $(var ab : DataBlock)
          add(ab, "status", "stuck_abort")
          add(ab, "navSeq", afcs__navSeq)
          hud_notify_script("wtoffline_afcs_nav_done", ab)
        return
      g_nav.unstuckStartAt = now
      g_nav.unstuckUntil = now + 2.85
      g_nav.postUnstuckUntil = now + 3.75
      g_nav.pivotTimer = 0.0
      // Alternate direction when trapped between symmetric obstacles; otherwise favor clearer side
      if g_nav.unstuckCount >= 2 && abs(clearL - clearR) < 2.0
        g_nav.unstuckDir = -g_nav.unstuckDir
      else
        g_nav.unstuckDir = clearL >= clearR ? 1.0 : -1.0

  var thr = 0.0
  var str = 0.0
  var brk = 0.0

  if now >= g_nav.unstuckStartAt && now < g_nav.unstuckUntil
    afcs__navStatus = NAV_ST_UNSTUCK
    let elapsed = now - g_nav.unstuckStartAt
    if elapsed > 1.45 && clearC > 8.5
      g_nav.unstuckUntil = now
      g_nav.postUnstuckUntil = now + 0.90
      afcs__navStatus = NAV_ST_DRIVING
    elif vFwd > 0.35
      // Brake forward momentum cleanly first
      thr = -0.85
      brk = 0.80
      str = 0.0
    elif nav_rear_blocked(hPos, hFwd, hullYaw)
      // Rear blocked within 3.5m: forward-turn escape instead of slamming backward into a wall
      thr = 0.55
      str = clamp(g_nav.unstuckDir * 0.85, -0.85, 0.85)
    else
      thr = -0.85
      // Stage 1: pull straight back 0.85s for auto-transmission reverse engagement, then invert steering in reverse
      str = elapsed < 0.85 ? 0.0 : clamp(-g_nav.unstuckDir * 0.78, -0.78, 0.78)
  if now < g_nav.unstuckStartAt || now >= g_nav.unstuckUntil
    afcs__navStatus = NAV_ST_DRIVING
    let tx = g_nav.wpX[g_nav.wpIdx]
    let tz = g_nav.wpZ[g_nav.wpIdx]
    var wantYaw = atan2(tz - hPos.z, tx - hPos.x)

    if now < g_nav.postUnstuckUntil
      wantYaw = nav_wrap_rad(wantYaw + g_nav.unstuckDir * 0.45)

    // Smooth obstacle-avoidance yaw bias from 3-ray whiskers
    if clearC < 12.0 && goalDist > 10.0
      let urgency = clamp((12.0 - clearC) / 9.0, 0.0, 1.0)
      let avoidSign = clearL >= clearR ? 1.0 : -1.0
      wantYaw = nav_wrap_rad(wantYaw + avoidSign * urgency * 0.85)
    elif clearL < 6.0 && clearR > clearL + 2.0
      wantYaw = nav_wrap_rad(wantYaw - 0.35)
    elif clearR < 6.0 && clearL > clearR + 2.0
      wantYaw = nav_wrap_rad(wantYaw + 0.35)

    let angErr = nav_wrap_rad(wantYaw - hullYaw)
    let absErr = abs(angErr)

    // Crisp neutral-steer pivot on tracked vehicles with wheeled fallback + reverse-turn when blocked
    if absErr > 1.10
      if clearC <= 3.5
        if nav_rear_blocked(hPos, hFwd, hullYaw)
          // Both front and rear tight: pivot in place instead of backing into a wall
          g_nav.pivotTimer = 0.0
          thr = 0.0
          str = angErr >= 0.0 ? 0.88 : -0.88
        else
          // Blocked directly ahead while turning > 63 deg: reverse-turn instead of nosing into obstacle
          g_nav.pivotTimer = 0.0
          thr = -0.60
          str = angErr >= 0.0 ? -0.85 : 0.85
      elif abs(vFwd) < 2.5
        g_nav.pivotTimer += dt
        if g_nav.pivotTimer >= 0.70 && abs(omegaYaw) < 0.10
          // Wheeled / non-neutral-steer fallback
          thr = 0.55
          str = angErr >= 0.0 ? 0.88 : -0.88
        else
          // Tracked neutral-steer pivot in place
          thr = 0.0
          str = angErr >= 0.0 ? 0.88 : -0.88
      else
        g_nav.pivotTimer = 0.0
        thr = 0.25
        str = angErr >= 0.0 ? 0.88 : -0.88
    else
      g_nav.pivotTimer = 0.0
      let rawStr = 2.6 * angErr - 0.50 * omegaYaw
      str = abs(rawStr) < 0.04 ? 0.0 : clamp(rawStr, -0.88, 0.88)
      if goalDist < 16.0
        let wantSpd = clamp(goalDist * 0.42, 1.8, 7.0)
        if vFwd > wantSpd + 1.5
          thr = 0.0
          brk = 0.42
        else
          thr = 0.55
      elif clearC < 9.0
        thr = 0.45
      else
        thr = clamp(0.88 - absErr * 0.48, 0.35, 0.88)

  // Cap below +/-0.90 so keyboard +/-1.0 is ALWAYS 100% detectable even during start grace!
  let cmdThr = clamp(thr, -0.88, 0.88)
  let cmdStr = clamp(str, -0.88, 0.88)
  let cmdBrk = clamp(brk, 0.0, 0.85)

  var appThr = 0.0
  var appStr = 0.0
  query(hero.eid) <| $ [es] (var vehicle_net_phys : VehiclePhysActor&)
    vehicle_net_phys.phys.producedCT |> ground_control_state_setAutomaticTransmission(true)
    vehicle_net_phys.phys.producedCT |> ground_control_state_setCruiseControl(int8(0))
    vehicle_net_phys.phys.producedCT |> ground_control_state_setAxisValue(EGroundControlAxis.GCA_THROTTLE, cmdThr)
    vehicle_net_phys.phys.producedCT |> ground_control_state_setAxisValue(EGroundControlAxis.GCA_STEERING, cmdStr)
    vehicle_net_phys.phys.producedCT |> ground_control_state_setAxisValue(EGroundControlAxis.GCA_BRAKE_LEFT, cmdBrk)
    vehicle_net_phys.phys.producedCT |> ground_control_state_setAxisValue(EGroundControlAxis.GCA_BRAKE_RIGHT, cmdBrk)
    vehicle_net_phys.phys.producedCT |> ground_control_state_setAxisValue(EGroundControlAxis.GCA_CLUTCH, 0.0)
    vehicle_net_phys.phys.producedCT |> ground_control_state_setAxisValue(EGroundControlAxis.GCA_HAND_BRAKE, 0.0)
    appThr = ground_control_state_getAxisValue(vehicle_net_phys.phys.appliedCT, EGroundControlAxis.GCA_THROTTLE)
    appStr = ground_control_state_getAxisValue(vehicle_net_phys.phys.appliedCT, EGroundControlAxis.GCA_STEERING)

  g_nav.lastThr = cmdThr
  g_nav.lastStr = cmdStr
  g_nav.lastBrk = cmdBrk
  g_nav.wroteLastTick = true

  if now < g_nav.lastLogAt || (now - g_nav.lastLogAt) >= 1.2
    g_nav.lastLogAt = now
    print("WTOFFLINE AFCS NAV tick dist={goalDist} wp={g_nav.wpIdx}/{g_nav.wpCount} v={vFwd} cmd=({cmdThr},{cmdStr}) app=({appThr},{appStr}) clr=({clearL},{clearC},{clearR})\n")

// =========================================================================
// Incremental 20x20 Attackable Firing-Zone Heatmap Scanner (3 cells/frame)
// =========================================================================
[es(tag=server, no_order)]
def wtoffline_afcs_zone_es(act : UpdateStageInfoAct;
                           afcs__enabled : bool;
                           afcs__autoZoneEnabled : bool;
                           afcs__targetEid : int;
                           afcs__arcStatus : int;
                           afcs__zoneScanSeq : int;
                           afcs__shellSpeed : float;
                           afcs__shellCx : float;
                           afcs__shellCaliber : float;
                           afcs__shellMass : float;
                           afcs__effSpeed : float;
                           afcs__effStartSpeed : float;
                           afcs__effCx : float;
                           afcs__effCal : float;
                           afcs__effMass : float;
                           afcs__effMassEnd : float;
                           afcs__effMassEnd1 : float;
                           afcs__effForce : float;
                           afcs__effTimeFire : float;
                           afcs__effForce1 : float;
                           afcs__effTimeFire1 : float;
                           afcs__effFireDelay : float;
                           afcs__effIsRocket : bool;
                           afcs__effGuidMode : int;
                           afcs__effMaxDist : float;
                           afcs__effLength : float;
                           afcs__effDistStab : float;
                           afcs__effWdK : float)
  if !afcs__enabled || !afcs__autoZoneEnabled
    g_zone.active = false
    return
  let player = player_get_local()
  let hero = player != null ? getControlledUnit(*player) : null
  if hero == null || !hero.isAlive || hero.isDelayed || as_gm(hero) == null
    g_zone.active = false
    return
  if afcs__targetEid == 0
    g_zone.active = false
    g_zone.autoTriggeredEid = 0
    return

  let tUnit = get_unit_by_eid(EntityId(uint(afcs__targetEid)))
  if tUnit == null || !tUnit.isAlive
    g_zone.active = false
    return

  if g_zone.active && g_zone.targetEid != afcs__targetEid
    g_zone.active = false

  let now = float(get_app().usefulTotalTime)
  if g_zone.lastSimTime >= 0.0 && now < g_zone.lastSimTime - 0.5
    g_zone.autoTriggerAt = -10.0
    g_zone.autoTriggeredEid = 0
    g_zone.ackSeq = 0
    g_zone.active = false
  g_zone.lastSimTime = now
  let srcSpd = afcs__effSpeed > 20.0 ? afcs__effSpeed : afcs__shellSpeed
  let srcCx = afcs__effCx > 0.005 ? afcs__effCx : afcs__shellCx
  let srcCal = afcs__effCal > 0.005 ? afcs__effCal : afcs__shellCaliber
  let srcMass = afcs__effMass > 0.05 ? afcs__effMass : afcs__shellMass
  let effSpd = srcSpd > 20.0 ? srcSpd : 250.0
  let shellSig = effSpd + afcs__effStartSpeed * 1.3 + srcMass * 10.0 + afcs__effMassEnd * 3.1 + afcs__effMassEnd1 * 2.7 + srcCal * 1000.0 + srcCx * 100.0 + afcs__effForce * 0.01 + afcs__effTimeFire * 37.0 + afcs__effForce1 * 0.013 + afcs__effTimeFire1 * 53.0 + afcs__effFireDelay * 97.0 + afcs__effMaxDist * 0.07 + afcs__effLength * 19.0 + afcs__effDistStab * 131.0 + afcs__effWdK * 29.0 + float(afcs__effGuidMode * 500)
  let manualReq = (afcs__zoneScanSeq != g_zone.ackSeq)
  let blockedNow = (afcs__arcStatus == 4 || afcs__arcStatus == 5 || afcs__arcStatus == 1)
  let shellChanged = abs(shellSig - g_zone.lastShellSig) > 2.0
  if g_zone.active && shellChanged
    g_zone.active = false
  let autoReq = blockedNow && (g_zone.autoTriggeredEid != afcs__targetEid || shellChanged || now < g_zone.autoTriggerAt || (now - g_zone.autoTriggerAt) > 25.0)

  if manualReq || autoReq
    g_zone.ackSeq = afcs__zoneScanSeq
    g_zone.autoTriggeredEid = afcs__targetEid
    g_zone.autoTriggerAt = now
    g_zone.lastShellSig = shellSig
    g_zone.scanSpeed = effSpd
    g_zone.scanStartSpeed = afcs__effStartSpeed
    g_zone.scanCx = srcCx > 0.005 ? srcCx : (afcs__effIsRocket ? 0.65 : 0.34)
    g_zone.scanCal = srcCal > 0.005 ? srcCal : 0.125
    g_zone.scanMass = srcMass > 0.05 ? srcMass : 25.0
    g_zone.scanMassEnd = afcs__effMassEnd > 0.05 ? afcs__effMassEnd : g_zone.scanMass
    g_zone.scanMassEnd1 = afcs__effMassEnd1 > 0.05 ? afcs__effMassEnd1 : g_zone.scanMassEnd
    g_zone.scanForce = afcs__effForce
    g_zone.scanTimeFire = afcs__effTimeFire
    g_zone.scanForce1 = afcs__effForce1
    g_zone.scanTimeFire1 = afcs__effTimeFire1
    g_zone.scanFireDelay = afcs__effFireDelay
    g_zone.scanIsRocket = afcs__effIsRocket
    g_zone.scanGuidMode = afcs__effGuidMode
    g_zone.scanMaxDist = afcs__effMaxDist
    g_zone.scanLength = afcs__effLength
    g_zone.scanDistStab = afcs__effDistStab
    g_zone.scanWdK = afcs__effWdK > 0.001 ? afcs__effWdK : 1.0
    g_zone.active = true
    g_zone.targetEid = afcs__targetEid
    g_zone.originX = hero.pos.x
    g_zone.originY = hero.pos.y
    g_zone.originZ = hero.pos.z
    g_zone.targetPos = tUnit.pos + float3(0.0, 1.4, 0.0)
    g_zone.cursor = 0
    g_zone.clearCount = 0
    g_zone.bestScore = -999999.0
    g_zone.hasBest = false

  if !g_zone.active
    return
  if length(hero.vel) > 12.0
    return

  let cellStep = ZONE_SPAN_M / float(ZONE_N)
  let halfSpan = ZONE_SPAN_M * 0.5
  let endCur = min(ZONE_CELLS, g_zone.cursor + 3)
  let v0 = g_zone.scanSpeed

  for idx in range(g_zone.cursor, endCur)
    let row = idx / ZONE_N
    let col = idx % ZONE_N
    let wx = g_zone.originX - halfSpan + (float(col) + 0.5) * cellStep
    let wz = g_zone.originZ + halfSpan - (float(row) + 0.5) * cellStep

    let topY = g_zone.originY + 180.0
    var dTerr = 420.0
    var nTerr = float3()
    let hitTerr = traceray_normalized(float3(wx, topY, wz), float3(0.0, -1.0, 0.0), dTerr, nTerr, NAV_TERRAIN_RAY)
    var code = 0
    if hitTerr && nTerr.y >= 0.72
      let gy = topY - dTerr
      var dHard = 420.0
      var nHard = float3()
      let hitHard = traceray_normalized(float3(wx, topY, wz), float3(0.0, -1.0, 0.0), dHard, nHard, NAV_HARD_RAY)
      let inBuilding = hitHard && (dTerr - dHard) > 1.8
      if !inBuilding
        let solCode = zone_cell_has_firing_solution(float3(wx, gy + 2.3, wz), g_zone.targetPos)
        code = solCode
        if solCode == 2
          g_zone.clearCount++
          let dFromHero = sqrt((wx - g_zone.originX) * (wx - g_zone.originX) + (wz - g_zone.originZ) * (wz - g_zone.originZ))
          let score = -dFromHero
          if dFromHero > 18.0 && score > g_zone.bestScore
            g_zone.bestScore = score
            g_zone.bestX = wx
            g_zone.bestY = gy
            g_zone.bestZ = wz
            g_zone.hasBest = true
    g_zone.cells[idx] = code

  g_zone.cursor = endCur
  if g_zone.cursor >= ZONE_CELLS
    g_zone.active = false
    let zoneStr = build_string() <| $(var writer)
      for i in range(ZONE_CELLS)
        writer |> write_char(48 + clamp(g_zone.cells[i], 0, 3))
    print("WTOFFLINE AFCS ZONE done target={g_zone.targetEid} clear={g_zone.clearCount} hasBest={g_zone.hasBest} v0={v0}\n")
    using() <| $(var zb : DataBlock)
      add(zb, "targetEid", g_zone.targetEid)
      add(zb, "zoneScanSeq", g_zone.ackSeq)
      add(zb, "originX", g_zone.originX)
      add(zb, "originZ", g_zone.originZ)
      add(zb, "spanM", ZONE_SPAN_M)
      add(zb, "clearCount", g_zone.clearCount)
      add(zb, "hasBest", g_zone.hasBest)
      add(zb, "bestX", g_zone.bestX)
      add(zb, "bestY", g_zone.bestY)
      add(zb, "bestZ", g_zone.bestZ)
      add(zb, "zoneStr", zoneStr)
      hud_notify_script("wtoffline_afcs_zone", zb)
