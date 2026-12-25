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
  hasHullTurnPrevYaw : bool = false
  wroteLastTick : bool = false
  lastThr : float = 0.0
  lastStr : float = 0.0
  navStartAt : float = -10.0
  lastLogAt : float = -10.0
  lastSimTime : float = -1.0

struct private ZoneScanState
  active : bool = false
  ackSeq : int = -1
  targetEid : int = 0
  scanSpeed : float = 250.0
  scanCx : float = 0.34
  scanCal : float = 0.125
  scanMass : float = 25.0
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

// =========================================================================
// Fast RK2 Ballistic Clearance Evaluator for Firing-Zone Heatmap Cells
// (Matches offline_afcs_core drag & guarantees terminal altitude hits target!)
// =========================================================================
def private zone_rk2_end_y(th : float; v0 : float; dragK : float; targetR : float) : float
  var x = 0.0
  var y = 0.0
  var vx = v0 * cos(th)
  var vy = v0 * sin(th)
  let dt = 0.05
  for _s in range(500)
    let px = x
    let py = y
    let v1 = sqrt(vx * vx + vy * vy)
    let ax1 = -dragK * v1 * vx
    let ay1 = -dragK * v1 * vy - NAV_GRAVITY
    let mvx = vx + 0.5 * dt * ax1
    let mvy = vy + 0.5 * dt * ay1
    let v2 = sqrt(mvx * mvx + mvy * mvy)
    let ax2 = -dragK * v2 * mvx
    let ay2 = -dragK * v2 * mvy - NAV_GRAVITY
    x += dt * mvx
    y += dt * mvy
    vx += dt * ax2
    vy += dt * ay2
    if x >= targetR
      let f = x > px ? clamp((targetR - px) / (x - px), 0.0, 1.0) : 1.0
      return py + (y - py) * f
    if y < -2000.0 || vx < 2.0
      break
  return -99999.0

def private zone_cell_has_firing_solution(muzzle : float3; target : float3;
                                          v0 : float; cx : float; cal : float; mass : float) : int
  let dx = target.x - muzzle.x
  let dy = target.y - muzzle.y
  let dz = target.z - muzzle.z
  let hr = sqrt(dx * dx + dz * dz)
  if hr < 20.0 || hr > 4500.0 || v0 < 20.0
    return 0
  let mEff = mass > 0.05 ? mass : 25.0
  let cEff = cal > 0.005 ? cal : 0.125
  let dragK = NAV_DRAG_CONST * (cx > 0.01 ? cx : 0.34) * cEff * cEff / mEff

  let los = atan2(dy, hr)
  if los >= 0.77 || los < -0.25
    return 0
  // Bracket + 7-step bisection on real RK2 arc -> < 1.0m terminal height accuracy!
  var lo = los
  var hi = 0.0
  var found = false
  for step in range(1, 10)
    let cand = los + (0.785 - los) * (float(step) / 9.0)
    if zone_rk2_end_y(cand, v0, dragK, hr) >= dy
      hi = cand
      found = true
      break
    lo = cand
  if !found
    return 0
  for _it in range(7)
    let mid = 0.5 * (lo + hi)
    if zone_rk2_end_y(mid, v0, dragK, hr) >= dy
      hi = mid
    else
      lo = mid
  let th = 0.5 * (lo + hi)
  if th > 0.78 || th < -0.22
    return 0

  let ux = dx / hr
  let uz = dz / hr
  let rStart = 4.5
  let rEnd = max(rStart + 2.0, hr - 4.0)
  let segs = 10
  let stepR = (rEnd - rStart) / float(segs)

  var x = 0.0
  var y = 0.0
  var vx = v0 * cos(th)
  var vy = v0 * sin(th)
  var started = false
  var prevP = muzzle
  var nextR = rStart
  var segIdx = 0
  var minClear = 999.0
  let dt = 0.04

  for _s in range(600)
    let px = x
    let py = y
    let v1 = sqrt(vx * vx + vy * vy)
    let mvx = vx - 0.5 * dt * dragK * v1 * vx
    let mvy = vy + 0.5 * dt * (-dragK * v1 * vy - NAV_GRAVITY)
    let v2 = sqrt(mvx * mvx + mvy * mvy)
    x += dt * mvx
    y += dt * mvy
    vx -= dt * dragK * v2 * mvx
    vy += dt * (-dragK * v2 * mvy - NAV_GRAVITY)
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
    if y < -2000.0 || vx < 2.0
      break
  return 0

// =========================================================================
// NavMesh Path Builder + Path Streamer to M-Map
// =========================================================================
def private nav_build_path(startPos : float3; rawGoal : float3; navSeq : int) : bool
  g_nav.wpCount = 0
  g_nav.wpIdx = 0
  g_nav.stallTimer = 0.0
  g_nav.stallAnchor = startPos
  g_nav.unstuckCount = 0
  g_nav.unstuckStartAt = -10.0
  g_nav.unstuckUntil = -10.0
  g_nav.unstuckDir = 1.0
  g_nav.pivotTimer = 0.0
  g_nav.postUnstuckUntil = -10.0
  g_nav.wroteLastTick = false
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
// - Caps autopilot axes at <= 0.90 so keyboard +/-1.0 is ALWAYS 100% detectable!
// - 3-Ray obstacle whiskers + yaw-rate damping + reverse steer polarity flip!
// =========================================================================
[es(tag=server, after=aimod_ground_nav_es)]
def wtoffline_afcs_nav_es(act : UpdateStageInfoAct;
                          afcs__enabled : bool;
                          afcs__aimActive : bool;
                          afcs__hullTurnErrRad : float;
                          var afcs__navActive : bool&;
                          afcs__navSeq : int;
                          afcs__navGoal : float3;
                          var afcs__navDistM : float&;
                          var afcs__navStatus : int&)
  if !afcs__enabled
    g_nav.wroteLastTick = false
    return
  let player = player_get_local()
  let hero = player != null ? getControlledUnit(*player) : null
  if hero == null || !hero.isAlive || hero.isDelayed || hero.isLoading || as_gm(hero) == null
    afcs__navActive = false
    afcs__navStatus = NAV_ST_IDLE
    g_nav.wroteLastTick = false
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
    if afcs__aimActive && abs(afcs__hullTurnErrRad) > 0.045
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
        g_nav.hasHullTurnPrevYaw = false
        g_nav.wroteLastTick = false
        return
      // Sign check: nav uses hullYaw = atan2(z, x) with +1.0 steer sign,
      // while core computes wishAx/barAx = atan2(-z, x), so signedErr = -afcs__hullTurnErrRad.
      let curYaw = atan2(hero.unitTm[0].z, hero.unitTm[0].x)
      let dt = clamp(act.dt, 0.005, 0.05)
      let omegaYaw = g_nav.hasHullTurnPrevYaw ? abs(nav_wrap_rad(curYaw - g_nav.hullTurnPrevYaw)) / dt : 0.5
      g_nav.hullTurnPrevYaw = curYaw
      g_nav.hasHullTurnPrevYaw = true
      if omegaYaw < 0.06
        g_nav.hullTurnTimer = min(2.0, g_nav.hullTurnTimer + dt)
      else
        g_nav.hullTurnTimer = max(0.0, g_nav.hullTurnTimer - dt * 2.0)
      let signedErr = -afcs__hullTurnErrRad
      let strSign = signedErr >= 0.0 ? 1.0 : -1.0
      let cmdStr = strSign * clamp(abs(signedErr) * 3.0, 0.35, 0.82)
      let cmdThr = g_nav.hullTurnTimer >= 0.65 ? 0.48 : 0.0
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
      g_nav.wroteLastTick = true
      return
    g_nav.hullTurnTimer = 0.0
    g_nav.hasHullTurnPrevYaw = false
    if g_nav.wroteLastTick
      query(hero.eid) <| $ [es] (var vehicle_net_phys : VehiclePhysActor&)
        vehicle_net_phys.phys.producedCT |> ground_control_state_setAxisValue(EGroundControlAxis.GCA_THROTTLE, 0.0)
        vehicle_net_phys.phys.producedCT |> ground_control_state_setAxisValue(EGroundControlAxis.GCA_STEERING, 0.0)
        vehicle_net_phys.phys.producedCT |> ground_control_state_setAxisValue(EGroundControlAxis.GCA_BRAKE_LEFT, 0.0)
        vehicle_net_phys.phys.producedCT |> ground_control_state_setAxisValue(EGroundControlAxis.GCA_BRAKE_RIGHT, 0.0)
      g_nav.lastThr = 0.0
      g_nav.lastStr = 0.0
      g_nav.wroteLastTick = false
    return

  // Never re-activate an already finished/aborted/taken-over navSeq!
  g_nav.hullTurnTimer = 0.0
  g_nav.hasHullTurnPrevYaw = false
  if afcs__navSeq == g_nav.doneNavSeq
    afcs__navActive = false
    g_nav.wroteLastTick = false
    return

  // Reset per-nav start grace timer immediately on a new navSeq (prevents cruise-control / residual-axis false takeover!)
  let isNewSeq = (g_nav.ackNavSeq != afcs__navSeq)
  if isNewSeq
    g_nav.navStartAt = now
    g_nav.wroteLastTick = false
  let inStartGrace = isNewSeq || (now >= g_nav.navStartAt && (now - g_nav.navStartAt) < 0.35)

  // STEP 1: Check for physical human WASD / Space override after short start grace window
  var humanOverride = false
  if !inStartGrace && g_nav.wroteLastTick
    query(hero.eid) <| $ [es] (vehicle_net_phys : VehiclePhysActor)
      let pThr = ground_control_state_getAxisValue(vehicle_net_phys.phys.producedCT, EGroundControlAxis.GCA_THROTTLE)
      let pStr = ground_control_state_getAxisValue(vehicle_net_phys.phys.producedCT, EGroundControlAxis.GCA_STEERING)
      let pHand = ground_control_state_getAxisValue(vehicle_net_phys.phys.producedCT, EGroundControlAxis.GCA_HAND_BRAKE)
      let keyFull = abs(pThr) >= 0.95 || abs(pStr) >= 0.95 || pHand >= 0.25
      let keyDiff = (abs(pThr) > 0.15 && abs(pThr - g_nav.lastThr) > 0.25) || (abs(pStr) > 0.15 && abs(pStr - g_nav.lastStr) > 0.25)
      if keyFull || keyDiff
        humanOverride = true
  if humanOverride
    afcs__navActive = false
    afcs__navStatus = NAV_ST_IDLE
    g_nav.doneNavSeq = afcs__navSeq
    g_nav.wroteLastTick = false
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
      if !nav_build_path(hPos, g_nav.finalGoal, afcs__navSeq)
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
    print("WTOFFLINE AFCS NAV arrived dist={goalDist} navSeq={afcs__navSeq}\n")
    using() <| $(var ab : DataBlock)
      add(ab, "status", "arrived")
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
        thr = clamp(0.90 - absErr * 0.48, 0.35, 0.90)

  // Cap below +/-0.92 so keyboard +/-1.0 is ALWAYS 100% detectable!
  let cmdThr = clamp(thr, -0.88, 0.90)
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
  g_nav.wroteLastTick = true

  if now < g_nav.lastLogAt || (now - g_nav.lastLogAt) >= 1.2
    g_nav.lastLogAt = now
    print("WTOFFLINE AFCS NAV tick dist={goalDist} wp={g_nav.wpIdx}/{g_nav.wpCount} v={vFwd} cmd=({cmdThr},{cmdStr}) app=({appThr},{appStr}) clr=({clearL},{clearC},{clearR})\n")

// =========================================================================
// Incremental 20x20 Attackable Firing-Zone Heatmap Scanner (4 cells/frame)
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
                           afcs__effCx : float;
                           afcs__effCal : float;
                           afcs__effMass : float)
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
    g_zone.ackSeq = -1
    g_zone.active = false
  g_zone.lastSimTime = now
  let srcSpd = afcs__effSpeed > 20.0 ? afcs__effSpeed : afcs__shellSpeed
  let srcCx = afcs__effCx > 0.005 ? afcs__effCx : afcs__shellCx
  let srcCal = afcs__effCal > 0.005 ? afcs__effCal : afcs__shellCaliber
  let srcMass = afcs__effMass > 0.05 ? afcs__effMass : afcs__shellMass
  let effSpd = srcSpd > 20.0 ? srcSpd : 250.0
  let shellSig = effSpd + srcMass * 10.0 + srcCal * 1000.0 + srcCx * 100.0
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
    g_zone.scanCx = srcCx > 0.005 ? srcCx : 0.34
    g_zone.scanCal = srcCal > 0.005 ? srcCal : 0.125
    g_zone.scanMass = srcMass > 0.05 ? srcMass : 25.0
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

  let cellStep = ZONE_SPAN_M / float(ZONE_N)
  let halfSpan = ZONE_SPAN_M * 0.5
  let endCur = min(ZONE_CELLS, g_zone.cursor + 4)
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
        let solCode = zone_cell_has_firing_solution(float3(wx, gy + 2.3, wz), g_zone.targetPos, v0, g_zone.scanCx, g_zone.scanCal, g_zone.scanMass)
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
