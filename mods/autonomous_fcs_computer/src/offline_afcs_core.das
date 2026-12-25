options indenting = 2
options no_global_variables = false
options no_global_heap = true
options stack = 65536

require ecs
require ecs.common
require ecs.ecs_template
require %game.events
require %appGame.wt_events
require app
require WTInput
require WTCamera
require Mission
require Unit
require MPlayer
require IGroundModel
require Weapon
require BallisticsProps
require PropsManager
require DaWeaponProps
require Dacoll
require CollisionTraces
require CollRes
require GeomNodeTree
require WTDamageModel
require dm
require DagorMath
require DagorMathUtils
require DagorDataBlock
require hud
require math
require math.base
require strings
require daslib/strings_boost
require %game.input.input_events
require %game.utils.utils_common

// =========================================================================
// AEGIS INFORMATIONIZED ARTILLERY COMMAND SYSTEM (autonomous_fcs_computer v2.0.0)
// Module 1:
//   - Curved + Terrain-Clamped Moving-Target Predictor + High-Arc Mortar Mode
//   - 3-Round Precision Salvo + Dual-Path Auto-Fire + Stationary-Guarded AutoCal
//   - REAL 3D Vehicle Mesh BVH Raytracer (collres_traceray 56x36 + X-Ray + Exact Click)
//   - Real 32-Pt Terrain Cross-Section + 24-Pt RK2 Parabola + Live In-Flight Shells
// =========================================================================

let private AFCS_GRAVITY = 9.81
let private AFCS_DRAG_AIR_CONST = 0.481056
let private AFCS_RAD_TO_DEG = 57.2957795
let private AFCS_DEG_TO_RAD = 0.0174532925
let private AFCS_PI = 3.14159265
let private AFCS_TWO_PI = 6.2831853
let private AFCS_HARD_RAY_FLAGS = ETF_LMESH | ETF_HEIGHTMAP | ETF_RI | ETF_RI_PHYS | ETF_STRUCTURES
let private AFCS_TERRAIN_ONLY_FLAGS = ETF_LMESH | ETF_HEIGHTMAP

let private AFCS_ARC_UNKNOWN = 0
let private AFCS_ARC_OUT_OF_RANGE = 1
let private AFCS_ARC_CLEAR = 2
let private AFCS_ARC_NEAR = 3
let private AFCS_ARC_BLOCKED_TERRAIN = 4
let private AFCS_ARC_BLOCKED_STRUCT = 5
let private AFCS_ARC_FRIENDLY_BLOCK = 6

let private AFCS_FIRE_AIM_ONLY = 0
let private AFCS_FIRE_BURST = 1
let private AFCS_FIRE_CONTINUOUS = 2

let private AFCS_WEAP_AUTO = 0
let private AFCS_WEAP_PRIMARY = 1
let private AFCS_WEAP_SECONDARY = 2
let private AFCS_WEAP_SPECIAL = 3

let private AFCS_SHOT_RING_CAP = 8
let private AFCS_CAL_SLOT_CAP = 8

let private MESH_W = 56
let private MESH_H = 36
let private MESH_PIXELS = 2016

[ecs_template]
struct wtoffline_afcs_state
  afcs__enabled : bool = false
  afcs__cmdSeq : int = 0
  afcs__lockGen : int = 0
  afcs__targetEid : int = 0
  afcs__aimActive : bool = false
  afcs__autoAimEnabled : bool = true
  afcs__autoCalEnabled : bool = true
  afcs__autoZoneEnabled : bool = true
  afcs__xrayEnabled : bool = true
  afcs__viewYawDeg : float = 90.0
  afcs__viewPitchDeg : float = 20.0
  afcs__viewAutoLos : bool = true
  afcs__viewSeq : int = 0
  afcs__pickSeq : int = 0
  afcs__pickU : float = 0.5
  afcs__pickV : float = 0.5
  afcs__calResetSeq : int = 0
  afcs__fireMode : int = 0
  afcs__weaponMode : int = 0
  afcs__salvoToken : int = 0
  afcs__ackSalvoToken : int = 0
  afcs__salvoCount : int = 1
  afcs__salvoRemain : int = 0
  afcs__liveScanEnabled : bool = false
  afcs__navActive : bool = false
  afcs__navSeq : int = 0
  afcs__navGoal : float3 = float3(0.0, 0.0, 0.0)
  afcs__partIndex : int = -1
  afcs__partUseLocal : bool = false
  afcs__partLocalPos : float3 = float3(0.0, 1.4, 0.0)
  afcs__zoneScanSeq : int = 0
  afcs__mmapOpen : bool = false
  afcs__shellSpeed : float = 0.0
  afcs__shellStartSpeed : float = 0.0
  afcs__shellMaxSpeed : float = 0.0
  afcs__shellCx : float = 0.34
  afcs__shellMass : float = 25.0
  afcs__shellMassEnd : float = 25.0
  afcs__shellCaliber : float = 0.125
  afcs__shellForce : float = 0.0
  afcs__shellTimeFire : float = 0.0
  afcs__isRocket : bool = false
  afcs__isLob : bool = false
  afcs__effSpeed : float = 0.0
  afcs__effCx : float = 0.34
  afcs__effCal : float = 0.125
  afcs__effMass : float = 25.0
  afcs__arcStatus : int = 0
  afcs__arcBlockDist : float = 0.0
  afcs__arcMinClear : float = -1.0
  afcs__gunErrDeg : float = 99.0
  afcs__tableDist : float = 0.0
  afcs__tof : float = 0.0
  afcs__thetaDeg : float = 0.0
  afcs__firedCount : int = 0
  afcs__navDistM : float = 0.0
  afcs__navStatus : int = 0
  afcs__hullTurnErrRad : float = 0.0

[ecs_template]
struct wtoffline_afcs_cmd
  afcs_cmd__seq : int = 0
  afcs_cmd__enabled : bool = false
  afcs_cmd__lockGen : int = 0
  afcs_cmd__targetEid : int = 0
  afcs_cmd__aimActive : bool = false
  afcs_cmd__autoAimEnabled : bool = true
  afcs_cmd__autoCalEnabled : bool = true
  afcs_cmd__autoZoneEnabled : bool = true
  afcs_cmd__xrayEnabled : bool = true
  afcs_cmd__viewYawDeg : float = 90.0
  afcs_cmd__viewPitchDeg : float = 20.0
  afcs_cmd__viewAutoLos : bool = true
  afcs_cmd__viewSeq : int = 0
  afcs_cmd__pickSeq : int = 0
  afcs_cmd__pickU : float = 0.5
  afcs_cmd__pickV : float = 0.5
  afcs_cmd__calResetSeq : int = 0
  afcs_cmd__fireMode : int = 0
  afcs_cmd__weaponMode : int = 0
  afcs_cmd__salvoToken : int = 0
  afcs_cmd__salvoCount : int = 1
  afcs_cmd__liveScanEnabled : bool = false
  afcs_cmd__navActive : bool = false
  afcs_cmd__navSeq : int = 0
  afcs_cmd__navGoalX : float = 0.0
  afcs_cmd__navGoalY : float = 0.0
  afcs_cmd__navGoalZ : float = 0.0
  afcs_cmd__partIndex : int = -1
  afcs_cmd__partUseLocal : bool = false
  afcs_cmd__partLocalX : float = 0.0
  afcs_cmd__partLocalY : float = 1.4
  afcs_cmd__partLocalZ : float = 0.0
  afcs_cmd__zoneScanSeq : int = 0
  afcs_cmd__mmapOpen : bool = false
  afcs_cmd__shellSpeed : float = 0.0
  afcs_cmd__shellStartSpeed : float = 0.0
  afcs_cmd__shellMaxSpeed : float = 0.0
  afcs_cmd__shellCx : float = 0.34
  afcs_cmd__shellMass : float = 25.0
  afcs_cmd__shellMassEnd : float = 25.0
  afcs_cmd__shellCaliber : float = 0.125
  afcs_cmd__shellForce : float = 0.0
  afcs_cmd__shellTimeFire : float = 0.0
  afcs_cmd__isRocket : bool = false
  afcs_cmd__isLob : bool = false

struct private AfcsShellCfg
  speed : float = 0.0
  startSpeed : float = 0.0
  maxSpeed : float = 0.0
  caliber : float = 0.125
  mass : float = 25.0
  massEnd : float = 25.0
  cx : float = 0.34
  force : float = 0.0
  timeFire : float = 0.0
  isRocket : bool = false

struct private AfcsWeaponSnap
  valid : bool = false
  muzzle : float3 = float3(0.0, 0.0, 0.0)
  fwd : float3 = float3(1.0, 0.0, 0.0)
  turretNo : int = -1
  trigGroup : int = 0
  gunReady : bool = false
  ammoCount : int = 0
  speed : float = 0.0
  caliber : float = 0.125
  mass : float = 25.0
  cx : float = 0.34
  isLauncher : bool = false
  hasEngineCx : bool = false
  hasEngineCal : bool = false

struct private AfcsCalSlot
  used : bool = false
  key : int = 0
  rangeMult : float = 1.0
  yawBiasDeg : float = 0.0
  samples : int = 0
  hits : int = 0

struct private AfcsShotRecord
  active : bool = false
  hitDirect : bool = false
  hitTime : float = -100.0
  fireTime : float = -100.0
  expectedTof : float = 1.0
  horizR : float = 100.0
  thetaRad : float = 0.0
  apexRelM : float = 0.0
  tgtSpeedMps : float = 0.0
  calKey : int = 0
  targetEid : int = 0
  shotRangeMult : float = 1.0
  shotYawBiasDeg : float = 0.0
  fireOrigin : float3 = float3(0.0, 0.0, 0.0)
  aimWorld : float3 = float3(0.0, 0.0, 0.0)
  partOffset : float3 = float3(0.0, 1.35, 0.0)
  cfg : AfcsShellCfg = AfcsShellCfg()

// Incremental 56x36 REAL BVH CollisionResource 3D Mesh Raytracer (double-buffered active vs published!)
struct private AfcsMeshTrace
  active : bool = false
  retryPending : bool = false
  lastRetryAt : float = -10.0
  targetEid : int = 0
  lockGen : int = -1
  reqViewSeq : int = -1
  spaceMode : int = 0 // 0=local collNodeTree, 1=world collNodeTree, 2=local static (null tree)
  hitCount : int = 0
  triedNullFallback : bool = false
  yawDeg : float = 90.0
  pitchDeg : float = 20.0
  xray : bool = true
  cursor : int = 0
  bbMin : float3 = float3(-3.2, 0.0, -1.7)
  bbMax : float3 = float3(3.2, 2.7, 1.7)
  center : float3 = float3(0.0, 1.35, 0.0)
  halfExtent : float = 4.0
  lastAutoRefreshAt : float = -10.0
  // Published snapshot (matches the exact image currently visible on screen!)
  pubValid : bool = false
  pubTargetEid : int = 0
  pubLockGen : int = -1
  pubViewSeq : int = -1
  pubSpaceMode : int = 0
  pubYawDeg : float = 90.0
  pubPitchDeg : float = 20.0
  pubXray : bool = true
  pubCenter : float3 = float3(0.0, 1.35, 0.0)
  pubHalfExtent : float = 4.0
  pixels : int[2016]

struct private AfcsRuntime
  lastHeroEid : uint = 0u
  lastSimTime : float = -1.0
  prevBarAx : float = 0.0
  hasPrevBarAx : bool = false
  prevRelBarYaw : float = 0.0
  hasPrevRelBarYaw : bool = false
  wasMmapOpen : bool = false
  mmapGraceUntil : float = -10.0
  useHighArc : bool = false
  yawStallTimer : float = 0.0
  lastModelEid : int = 0
  lastModelEmitAt : float = -10.0
  lastShotPulseAt : float = -10.0
  lastRealShotAt : float = -10.0
  lastSightLockAt : float = -10.0
  // Single-flight firing request state machine (prevents double-fire, runaway salvo, stale pulses)
  fireReqActive : bool = false
  fireReqTime : float = -10.0
  fireReqFallbackSent : bool = false
  fireReqAmmoBefore : int = -1
  fireReqTimeouts : int = 0
  fireReqTrig : int = -1
  fireReqTargetEid : int = 0
  fireReqLockGen : int = -1
  fireReqWeaponMode : int = -1
  fireReqId : int = 0
  nearAlignSince : float = -10.0
  lastTrackedTrig : int = -1
  lastTrackedAmmo : int = -1
  lastCmdAngles : float2 = float2(0.0, 0.0)
  hasCmdAngles : bool = false
  trimAx : float = 0.0
  trimAy : float = 0.0
  // Smoothed moving-target kinematics (curved-track + terrain-clamped predictor!)
  prevTgtEid : int = 0
  prevTgtTime : float = -1.0
  emaVel : float3 = float3(0.0, 0.0, 0.0)
  tgtAcc : float3 = float3(0.0, 0.0, 0.0)
  prevTgtYaw : float = 0.0
  hasPrevTgtYaw : bool = false
  tgtYawRate : float = 0.0
  lastTgtSpeedMps : float = 0.0
  lastLeadDistM : float = 0.0
  wasAimActive : bool = false
  lastArcCheckAt : float = -10.0
  arcEvalEid : int = 0
  arcEvalGen : int = -1
  arcEvalCmdSeq : int = -1
  arcEvalMuzzle : float3 = float3(0.0, 0.0, 0.0)
  arcEvalAim : float3 = float3(0.0, 0.0, 0.0)
  arcEvalTheta : float = 0.0
  autoPartIdx : int = -1
  autoPartGen : int = -1
  lastTelEmitAt : float = -10.0
  lastTrajEmitAt : float = -10.0
  lastAimWorld : float3 = float3(0.0, 0.0, 0.0)
  lastTruePredWorld : float3 = float3(0.0, 0.0, 0.0)
  lastLeadOff : float3 = float3(0.0, 0.0, 0.0)
  prevWishAx : float = 0.0
  prevWishAy : float = 0.0
  hasPrevWish : bool = false
  wishAxRate : float = 0.0
  wishAyRate : float = 0.0
  lastPartOffset : float3 = float3(0.0, 1.35, 0.0)
  lastMuzzlePos : float3 = float3(0.0, 0.0, 0.0)
  lastCalKey : int = 0
  lastCalRangeMult : float = 1.0
  lastCalYawBiasDeg : float = 0.0
  lastLoggedBallSig : float = -1.0
  lastHorizR : float = 0.0
  lastTof : float = 0.0
  lastThetaRad : float = 0.0
  lastApexRelM : float = 0.0
  lastImpactDeg : float = 0.0
  lastTableTheta : float = -99.0
  lastTableDist : float = 0.0
  lastLiveEmitAt : float = -10.0
  liveScanDirty : bool = false
  prevSolvedTheta : float = -10.0
  lastShellCfg : AfcsShellCfg = AfcsShellCfg()
  trajWasValid : bool = false
  aimWorldValid : bool = false
  ackCalResetSeq : int = 0
  ackPickSeq : int = 0
  shotWriteIdx : int = 0
  lastImpactValid : bool = false
  lastImpactAt : float = -100.0
  lastImpactPos : float3 = float3(0.0, 0.0, 0.0)
  lastImpactAlongM : float = 0.0
  lastImpactCrossM : float = 0.0
  lastImpactHit : bool = false

var private g_afcs = AfcsRuntime()
var private g_shots : AfcsShotRecord[8] = fixed_array<AfcsShotRecord>(
  AfcsShotRecord(), AfcsShotRecord(), AfcsShotRecord(), AfcsShotRecord(),
  AfcsShotRecord(), AfcsShotRecord(), AfcsShotRecord(), AfcsShotRecord()
)
var private g_cals : AfcsCalSlot[8] = fixed_array<AfcsCalSlot>(
  AfcsCalSlot(), AfcsCalSlot(), AfcsCalSlot(), AfcsCalSlot(),
  AfcsCalSlot(), AfcsCalSlot(), AfcsCalSlot(), AfcsCalSlot()
)
var private g_mesh = AfcsMeshTrace()

let private AFCS_LIVE_CAP = 32
var private g_liveEid : int[32]
var private g_liveSt : int[32]
var private g_liveCount : int = 0
var private g_liveCursor : int = 0
var private g_liveListAt : float = -10.0

def private afcs_finite3(v : float3) : bool
  return v.x == v.x && v.y == v.y && v.z == v.z && abs(v.x) < 1000000.0 && abs(v.y) < 1000000.0 && abs(v.z) < 1000000.0

def private afcs_wrap_rad(a : float) : float
  var r = a
  while r > AFCS_PI
    r -= AFCS_TWO_PI
  while r < -AFCS_PI
    r += AFCS_TWO_PI
  return r

def private afcs_strip_prefix(raw : string) : string
  let idx = find(raw, "/")
  if idx >= 0
    return slice(raw, idx + 1)
  return raw

def private afcs_make_cal_key(caliber : float; speed : float) : int
  let cMm = clamp(int(floor(caliber * 1000.0 + 0.5)), 1, 999)
  let sQ = clamp(int(floor(speed / 10.0 + 0.5)), 1, 999)
  return cMm * 1000 + sQ

def private afcs_get_cal_slot_idx(calKey : int) : int
  if calKey <= 0
    return -1
  for i in range(AFCS_CAL_SLOT_CAP)
    if g_cals[i].used && g_cals[i].key == calKey
      return i
  for i in range(AFCS_CAL_SLOT_CAP)
    if !g_cals[i].used
      g_cals[i] = AfcsCalSlot(used = true, key = calKey, rangeMult = 1.0, yawBiasDeg = 0.0, samples = 0, hits = 0)
      return i
  g_cals[0] = AfcsCalSlot(used = true, key = calKey, rangeMult = 1.0, yawBiasDeg = 0.0, samples = 0, hits = 0)
  return 0

def private afcs_reset_all_cals()
  for i in range(AFCS_CAL_SLOT_CAP)
    g_cals[i] = AfcsCalSlot()
  for i in range(AFCS_SHOT_RING_CAP)
    g_shots[i] = AfcsShotRecord()
  g_afcs.lastImpactValid = false

// =========================================================================
// Command Ingestion ES (Squirrel -> ECS)
// =========================================================================
[es(tag=gameClient, on_appear)]
def wtoffline_afcs_cmd_es(evt : Event;
                          eid aka cmdEid : EntityId;
                          afcs_cmd__seq : int;
                          afcs_cmd__enabled : bool;
                          afcs_cmd__lockGen : int;
                          afcs_cmd__targetEid : int;
                          afcs_cmd__aimActive : bool;
                          afcs_cmd__autoAimEnabled : bool;
                          afcs_cmd__autoCalEnabled : bool;
                          afcs_cmd__autoZoneEnabled : bool;
                          afcs_cmd__xrayEnabled : bool;
                          afcs_cmd__viewYawDeg : float;
                          afcs_cmd__viewPitchDeg : float;
                          afcs_cmd__viewAutoLos : bool;
                          afcs_cmd__viewSeq : int;
                          afcs_cmd__pickSeq : int;
                          afcs_cmd__pickU : float;
                          afcs_cmd__pickV : float;
                          afcs_cmd__calResetSeq : int;
                          afcs_cmd__fireMode : int;
                          afcs_cmd__weaponMode : int;
                          afcs_cmd__salvoToken : int;
                          afcs_cmd__salvoCount : int;
                          afcs_cmd__liveScanEnabled : bool;
                          afcs_cmd__navActive : bool;
                          afcs_cmd__navSeq : int;
                          afcs_cmd__navGoalX : float;
                          afcs_cmd__navGoalY : float;
                          afcs_cmd__navGoalZ : float;
                          afcs_cmd__partIndex : int;
                          afcs_cmd__partUseLocal : bool;
                          afcs_cmd__partLocalX : float;
                          afcs_cmd__partLocalY : float;
                          afcs_cmd__partLocalZ : float;
                          afcs_cmd__zoneScanSeq : int;
                          afcs_cmd__mmapOpen : bool;
                          afcs_cmd__shellSpeed : float;
                          afcs_cmd__shellStartSpeed : float;
                          afcs_cmd__shellMaxSpeed : float;
                          afcs_cmd__shellCx : float;
                          afcs_cmd__shellMass : float;
                          afcs_cmd__shellMassEnd : float;
                          afcs_cmd__shellCaliber : float;
                          afcs_cmd__shellForce : float;
                          afcs_cmd__shellTimeFire : float;
                          afcs_cmd__isRocket : bool;
                          afcs_cmd__isLob : bool)
  var applied = false
  find_query() <| $ [es] (var afcs__cmdSeq : int&;
                          var afcs__enabled : bool&;
                          var afcs__lockGen : int&;
                          var afcs__targetEid : int&;
                          var afcs__aimActive : bool&;
                          var afcs__autoAimEnabled : bool&;
                          var afcs__autoCalEnabled : bool&;
                          var afcs__autoZoneEnabled : bool&;
                          var afcs__xrayEnabled : bool&;
                          var afcs__viewYawDeg : float&;
                          var afcs__viewPitchDeg : float&;
                          var afcs__viewAutoLos : bool&;
                          var afcs__viewSeq : int&;
                          var afcs__pickSeq : int&;
                          var afcs__pickU : float&;
                          var afcs__pickV : float&;
                          var afcs__calResetSeq : int&;
                          var afcs__fireMode : int&;
                          var afcs__weaponMode : int&;
                          var afcs__salvoToken : int&;
                          var afcs__ackSalvoToken : int&;
                          var afcs__salvoCount : int&;
                          var afcs__salvoRemain : int&;
                          var afcs__liveScanEnabled : bool&;
                          var afcs__navActive : bool&;
                          var afcs__navSeq : int&;
                          var afcs__navGoal : float3&;
                          var afcs__partIndex : int&;
                          var afcs__partUseLocal : bool&;
                          var afcs__partLocalPos : float3&;
                          var afcs__zoneScanSeq : int&;
                          var afcs__mmapOpen : bool&;
                          var afcs__shellSpeed : float&;
                          var afcs__shellStartSpeed : float&;
                          var afcs__shellMaxSpeed : float&;
                          var afcs__shellCx : float&;
                          var afcs__shellMass : float&;
                          var afcs__shellMassEnd : float&;
                          var afcs__shellCaliber : float&;
                          var afcs__shellForce : float&;
                          var afcs__shellTimeFire : float&;
                          var afcs__isRocket : bool&;
                          var afcs__isLob : bool&;
                          var afcs__arcStatus : int&)
    if afcs_cmd__seq >= afcs__cmdSeq || afcs_cmd__seq == 1
      let targetChanged = (afcs_cmd__targetEid != afcs__targetEid) || (afcs_cmd__lockGen != afcs__lockGen)
      let newLocalPos = float3(afcs_cmd__partLocalX, afcs_cmd__partLocalY, afcs_cmd__partLocalZ)
      let partChanged = (afcs_cmd__partIndex != afcs__partIndex) || (afcs_cmd__partUseLocal != afcs__partUseLocal) || (afcs_cmd__partUseLocal && length_sq(newLocalPos - afcs__partLocalPos) > 0.0025)
      let weapChanged = (afcs_cmd__weaponMode != afcs__weaponMode)
      let shellChanged = abs(afcs_cmd__shellSpeed - afcs__shellSpeed) > 1.0 || abs(afcs_cmd__shellStartSpeed - afcs__shellStartSpeed) > 1.0 || abs(afcs_cmd__shellMaxSpeed - afcs__shellMaxSpeed) > 1.0 || abs(afcs_cmd__shellMass - afcs__shellMass) > 0.1 || abs(afcs_cmd__shellCx - afcs__shellCx) > 0.01 || abs(afcs_cmd__shellForce - afcs__shellForce) > 1.0
      let modeChanged = (afcs_cmd__fireMode != afcs__fireMode)
      if afcs_cmd__liveScanEnabled != afcs__liveScanEnabled
        g_afcs.liveScanDirty = true
      if targetChanged || partChanged || weapChanged || shellChanged
        afcs__arcStatus = AFCS_ARC_UNKNOWN
        g_afcs.lastArcCheckAt = -10.0
        g_afcs.lastTrajEmitAt = -10.0
        g_afcs.lastTableTheta = -99.0
        g_afcs.arcEvalEid = 0
        g_afcs.arcEvalGen = -1
        g_afcs.arcEvalCmdSeq = -1
        g_afcs.trimAx = 0.0
        g_afcs.trimAy = 0.0
        g_afcs.fireReqActive = false
      let isFireActiveMode = (afcs_cmd__fireMode == AFCS_FIRE_BURST || afcs_cmd__fireMode == AFCS_FIRE_CONTINUOUS)
      if !afcs_cmd__enabled || !afcs_cmd__aimActive || !afcs_cmd__autoAimEnabled || !isFireActiveMode || modeChanged
        g_afcs.fireReqActive = false
        if !afcs_cmd__enabled || !afcs_cmd__aimActive || !afcs_cmd__autoAimEnabled || afcs_cmd__fireMode != AFCS_FIRE_BURST
          afcs__salvoRemain = 0
      if weapChanged || shellChanged
        g_afcs.prevSolvedTheta = -10.0
      if weapChanged
        g_afcs.lastTrackedTrig = -1
        g_afcs.lastTrackedAmmo = -1
      if targetChanged
        g_afcs.lastModelEid = 0
        g_afcs.hasCmdAngles = false
        g_afcs.autoPartIdx = -1
        g_afcs.autoPartGen = -1
        g_afcs.aimWorldValid = false
        g_afcs.hasPrevTgtYaw = false
        g_afcs.tgtYawRate = 0.0
        g_afcs.prevSolvedTheta = -10.0
        g_afcs.lastTableTheta = -99.0
        g_afcs.nearAlignSince = -10.0
        g_afcs.fireReqActive = false
        g_afcs.ackPickSeq = afcs_cmd__pickSeq
        g_mesh.targetEid = 0
        g_mesh.active = false
        g_mesh.retryPending = false
        g_mesh.pubValid = false
        afcs__salvoRemain = 0
      if afcs_cmd__salvoToken != afcs__ackSalvoToken
        afcs__ackSalvoToken = afcs_cmd__salvoToken
        afcs__salvoCount = clamp(afcs_cmd__salvoCount, 1, 99)
        afcs__salvoRemain = (afcs_cmd__enabled && afcs_cmd__aimActive && afcs_cmd__autoAimEnabled && afcs_cmd__fireMode == AFCS_FIRE_BURST) ? afcs__salvoCount : 0
        g_afcs.fireReqActive = false
        g_afcs.fireReqTimeouts = 0
        g_afcs.nearAlignSince = -10.0
      if afcs_cmd__fireMode != AFCS_FIRE_BURST
        afcs__salvoRemain = 0
      afcs__cmdSeq = afcs_cmd__seq
      afcs__enabled = afcs_cmd__enabled
      afcs__lockGen = afcs_cmd__lockGen
      afcs__targetEid = afcs_cmd__targetEid
      afcs__aimActive = afcs_cmd__aimActive
      afcs__autoAimEnabled = afcs_cmd__autoAimEnabled
      afcs__autoCalEnabled = afcs_cmd__autoCalEnabled
      afcs__autoZoneEnabled = afcs_cmd__autoZoneEnabled
      afcs__xrayEnabled = afcs_cmd__xrayEnabled
      afcs__viewYawDeg = afcs_cmd__viewYawDeg
      afcs__viewPitchDeg = afcs_cmd__viewPitchDeg
      afcs__viewAutoLos = afcs_cmd__viewAutoLos
      afcs__viewSeq = afcs_cmd__viewSeq
      afcs__pickSeq = afcs_cmd__pickSeq
      afcs__pickU = afcs_cmd__pickU
      afcs__pickV = afcs_cmd__pickV
      afcs__calResetSeq = afcs_cmd__calResetSeq
      afcs__fireMode = afcs_cmd__fireMode
      afcs__weaponMode = afcs_cmd__weaponMode
      afcs__salvoToken = afcs_cmd__salvoToken
      afcs__salvoCount = clamp(afcs_cmd__salvoCount, 1, 99)
      afcs__liveScanEnabled = afcs_cmd__liveScanEnabled
      afcs__navActive = afcs_cmd__navActive
      afcs__navSeq = afcs_cmd__navSeq
      afcs__navGoal = float3(afcs_cmd__navGoalX, afcs_cmd__navGoalY, afcs_cmd__navGoalZ)
      afcs__partIndex = afcs_cmd__partIndex
      afcs__partUseLocal = afcs_cmd__partUseLocal
      afcs__partLocalPos = newLocalPos
      afcs__zoneScanSeq = afcs_cmd__zoneScanSeq
      afcs__mmapOpen = afcs_cmd__mmapOpen
      afcs__shellSpeed = afcs_cmd__shellSpeed
      afcs__shellStartSpeed = afcs_cmd__shellStartSpeed
      afcs__shellMaxSpeed = afcs_cmd__shellMaxSpeed
      afcs__shellCx = afcs_cmd__shellCx
      afcs__shellMass = afcs_cmd__shellMass
      afcs__shellMassEnd = afcs_cmd__shellMassEnd
      afcs__shellCaliber = afcs_cmd__shellCaliber
      afcs__shellForce = afcs_cmd__shellForce
      afcs__shellTimeFire = afcs_cmd__shellTimeFire
      afcs__isRocket = afcs_cmd__isRocket
      afcs__isLob = afcs_cmd__isLob
    applied = true
    return true
  if !applied
    createEntity("wtoffline_afcs_state") <| $(var init : ComponentsInitializer)
      set(init, "afcs__cmdSeq", afcs_cmd__seq)
      set(init, "afcs__enabled", afcs_cmd__enabled)
      set(init, "afcs__lockGen", afcs_cmd__lockGen)
      set(init, "afcs__targetEid", afcs_cmd__targetEid)
      set(init, "afcs__aimActive", afcs_cmd__aimActive)
      set(init, "afcs__autoAimEnabled", afcs_cmd__autoAimEnabled)
      set(init, "afcs__autoCalEnabled", afcs_cmd__autoCalEnabled)
      set(init, "afcs__autoZoneEnabled", afcs_cmd__autoZoneEnabled)
      set(init, "afcs__xrayEnabled", afcs_cmd__xrayEnabled)
      set(init, "afcs__viewYawDeg", afcs_cmd__viewYawDeg)
      set(init, "afcs__viewPitchDeg", afcs_cmd__viewPitchDeg)
      set(init, "afcs__viewAutoLos", afcs_cmd__viewAutoLos)
      set(init, "afcs__viewSeq", afcs_cmd__viewSeq)
      set(init, "afcs__pickSeq", afcs_cmd__pickSeq)
      set(init, "afcs__pickU", afcs_cmd__pickU)
      set(init, "afcs__pickV", afcs_cmd__pickV)
      set(init, "afcs__calResetSeq", afcs_cmd__calResetSeq)
      set(init, "afcs__fireMode", afcs_cmd__fireMode)
      set(init, "afcs__weaponMode", afcs_cmd__weaponMode)
      set(init, "afcs__salvoToken", afcs_cmd__salvoToken)
      set(init, "afcs__ackSalvoToken", afcs_cmd__salvoToken)
      set(init, "afcs__salvoCount", clamp(afcs_cmd__salvoCount, 1, 99))
      set(init, "afcs__salvoRemain", (afcs_cmd__enabled && afcs_cmd__aimActive && afcs_cmd__autoAimEnabled && afcs_cmd__fireMode == AFCS_FIRE_BURST) ? clamp(afcs_cmd__salvoCount, 1, 99) : 0)
      set(init, "afcs__liveScanEnabled", afcs_cmd__liveScanEnabled)
      set(init, "afcs__navActive", afcs_cmd__navActive)
      set(init, "afcs__navSeq", afcs_cmd__navSeq)
      set(init, "afcs__navGoal", float3(afcs_cmd__navGoalX, afcs_cmd__navGoalY, afcs_cmd__navGoalZ))
      set(init, "afcs__partIndex", afcs_cmd__partIndex)
      set(init, "afcs__partUseLocal", afcs_cmd__partUseLocal)
      set(init, "afcs__partLocalPos", float3(afcs_cmd__partLocalX, afcs_cmd__partLocalY, afcs_cmd__partLocalZ))
      set(init, "afcs__zoneScanSeq", afcs_cmd__zoneScanSeq)
      set(init, "afcs__mmapOpen", afcs_cmd__mmapOpen)
      set(init, "afcs__shellSpeed", afcs_cmd__shellSpeed)
      set(init, "afcs__shellStartSpeed", afcs_cmd__shellStartSpeed)
      set(init, "afcs__shellMaxSpeed", afcs_cmd__shellMaxSpeed)
      set(init, "afcs__shellCx", afcs_cmd__shellCx)
      set(init, "afcs__shellMass", afcs_cmd__shellMass)
      set(init, "afcs__shellMassEnd", afcs_cmd__shellMassEnd)
      set(init, "afcs__shellCaliber", afcs_cmd__shellCaliber)
      set(init, "afcs__shellForce", afcs_cmd__shellForce)
      set(init, "afcs__shellTimeFire", afcs_cmd__shellTimeFire)
      set(init, "afcs__isRocket", afcs_cmd__isRocket)
      set(init, "afcs__isLob", afcs_cmd__isLob)
      set(init, "afcs__effSpeed", 0.0)
      set(init, "afcs__effCx", 0.34)
      set(init, "afcs__effCal", 0.125)
      set(init, "afcs__effMass", 25.0)
      set(init, "afcs__hullTurnErrRad", 0.0)
  destroyEntity(cmdEid)

// =========================================================================
// REAL SHELL FLIGHT & IMPACT TRACKERS (Feeds Live Parabola + Stationary AutoCal)
// =========================================================================
def private afcs_record_shot(now : float;
                             afcs__targetEid : int;
                             shotPos : float3;
                             var afcs__firedCount : int&;
                             var afcs__salvoRemain : int&)
  g_afcs.lastRealShotAt = now
  if g_afcs.fireReqActive
    g_afcs.fireReqActive = false
    g_afcs.fireReqTimeouts = 0
    if afcs__salvoRemain > 0
      afcs__salvoRemain--
  afcs__firedCount++
  if afcs__targetEid != 0 && g_afcs.aimWorldValid && g_afcs.lastHorizR > 25.0 && g_afcs.lastCalKey > 0
    let slot = g_afcs.shotWriteIdx % AFCS_SHOT_RING_CAP
    g_afcs.shotWriteIdx++
    g_shots[slot] = AfcsShotRecord(
      active = true,
      hitDirect = false,
      hitTime = -100.0,
      fireTime = now,
      expectedTof = max(0.15, g_afcs.lastTof),
      horizR = g_afcs.lastHorizR,
      thetaRad = g_afcs.lastThetaRad,
      apexRelM = g_afcs.lastApexRelM,
      tgtSpeedMps = g_afcs.lastTgtSpeedMps,
      calKey = g_afcs.lastCalKey,
      targetEid = afcs__targetEid,
      shotRangeMult = g_afcs.lastCalRangeMult,
      shotYawBiasDeg = g_afcs.lastCalYawBiasDeg,
      fireOrigin = afcs_finite3(shotPos) ? shotPos : g_afcs.lastMuzzlePos,
      aimWorld = g_afcs.lastTruePredWorld,
      partOffset = g_afcs.lastPartOffset,
      cfg = g_afcs.lastShellCfg
    )
    print("WTOFFLINE AFCS SHOT_RECORD slot={slot} tgt={afcs__targetEid} dist={g_afcs.lastHorizR} tof={g_afcs.lastTof} spd={g_afcs.lastTgtSpeedMps}\n")

[es(tag=server)]
def wtoffline_afcs_shot_observer_es(evt : EventOnShotImpulse)
  if !evt.offender_eid
    return
  let player = player_get_local()
  let hero = player != null ? getControlledUnit(*player) : null
  if hero == null || evt.offender_eid != hero.eid
    return

  let now = float(get_app().usefulTotalTime)
  var matchedSelectedGun = false
  find_query() <| $ [es] (afcs__enabled : bool;
                          afcs__targetEid : int;
                          afcs__weaponMode : int;
                          var afcs__firedCount : int&;
                          var afcs__salvoRemain : int&)
    if !afcs__enabled
      return true
    var curW = AfcsWeaponSnap()
    var bN = ""
    var bT = ""
    var hasSec = false
    var hasSpc = false
    if afcs_select_weapon(hero, afcs__weaponMode, curW, bN, bT, hasSec, hasSpc, now)
      let refAmmo = (g_afcs.fireReqActive && g_afcs.fireReqTrig == curW.trigGroup && g_afcs.fireReqAmmoBefore > 0) ? g_afcs.fireReqAmmoBefore : ((g_afcs.lastTrackedTrig == curW.trigGroup) ? g_afcs.lastTrackedAmmo : -1)
      let ammoDropped = (refAmmo > 0 && curW.ammoCount < refAmmo)
      let nearSelectedMuzzle = afcs_finite3(evt.pos) && length_sq(evt.pos - curW.muzzle) < 9.0
      // Only allow non-ammo muzzle match for heavy cannons (>=45mm) entering reload so coaxial MG never spoofs a main-gun shot!
      if ammoDropped || (nearSelectedMuzzle && curW.caliber >= 0.045 && !curW.gunReady && (now < g_afcs.lastRealShotAt || (now - g_afcs.lastRealShotAt) > 0.35))
        matchedSelectedGun = true
        g_afcs.lastTrackedTrig = curW.trigGroup
        g_afcs.lastTrackedAmmo = curW.ammoCount
    if !matchedSelectedGun
      return true

    afcs_record_shot(now, afcs__targetEid, evt.pos, afcs__firedCount, afcs__salvoRemain)
    return true

[es(tag=server)]
def wtoffline_afcs_hit_observer_es(evt : EventOnEntityHit)
  if !evt.offender || !evt.victim || evt.victim == evt.offender
    return
  let player = player_get_local()
  let hero = player != null ? getControlledUnit(*player) : null
  if hero == null || evt.offender != hero.eid
    return

  var isEnabled = false
  var autoCalOn = false
  find_query() <| $ [es] (afcs__enabled : bool; afcs__autoCalEnabled : bool)
    isEnabled = afcs__enabled
    autoCalOn = afcs__autoCalEnabled
    return true
  if !isEnabled
    return

  let now = float(get_app().usefulTotalTime)
  let vicInt = int(uint(evt.victim))
  var bestIdx = -1
  var bestDt = 999.0
  for i in range(AFCS_SHOT_RING_CAP)
    if !g_shots[i].active || g_shots[i].hitDirect || g_shots[i].targetEid != vicInt
      continue
    let elapsed = now - g_shots[i].fireTime
    if elapsed < 0.05 || elapsed > max(3.0, g_shots[i].expectedTof * 2.2 + 2.0)
      continue
    let dT = abs(elapsed - g_shots[i].expectedTof)
    if dT < bestDt
      bestDt = dT
      bestIdx = i
  if bestIdx >= 0
    g_shots[bestIdx].hitDirect = true
    g_shots[bestIdx].hitTime = now
    // Same stationary/slow-target (<1.2 m/s) guard as explosion path so moving hits never skew static calibration!
    if autoCalOn && g_shots[bestIdx].tgtSpeedMps < 1.2 && (g_shots[bestIdx].tgtSpeedMps * g_shots[bestIdx].expectedTof) < 3.0
      let cIdx = afcs_get_cal_slot_idx(g_shots[bestIdx].calKey)
      if cIdx >= 0
        g_cals[cIdx].hits++
        g_cals[cIdx].samples++
    g_afcs.lastImpactValid = true
    g_afcs.lastImpactAt = now
    g_afcs.lastImpactPos = afcs_finite3(evt.hitPos) ? evt.hitPos : g_shots[bestIdx].aimWorld
    g_afcs.lastImpactAlongM = 0.0
    g_afcs.lastImpactCrossM = 0.0
    g_afcs.lastImpactHit = true
    print("WTOFFLINE AFCS CAL DIRECT_HIT tgt={vicInt} dt={bestDt}\n")

[es(tag=server)]
def wtoffline_afcs_impact_observer_es(evt : EventOnVisualExplosion)
  if !evt.offender_eid || !afcs_finite3(evt.pos)
    return
  let player = player_get_local()
  let hero = player != null ? getControlledUnit(*player) : null
  if hero == null || evt.offender_eid != hero.eid
    return

  var autoCalOn = false
  var isEnabled = false
  find_query() <| $ [es] (afcs__enabled : bool; afcs__autoCalEnabled : bool)
    isEnabled = afcs__enabled
    autoCalOn = afcs__autoCalEnabled
    return true
  if !isEnabled
    return

  let now = float(get_app().usefulTotalTime)
  var bestIdx = -1
  var bestScore = 999999.0
  for i in range(AFCS_SHOT_RING_CAP)
    if !g_shots[i].active
      continue
    if g_shots[i].hitDirect && (now < g_shots[i].hitTime || (now - g_shots[i].hitTime) > 0.65)
      g_shots[i].active = false
      continue
    let elapsed = now - g_shots[i].fireTime
    let maxAge = max(3.5, g_shots[i].expectedTof * 2.0 + 2.5)
    if now < g_shots[i].fireTime || elapsed > maxAge
      g_shots[i].active = false
      continue
    if elapsed < max(0.08, g_shots[i].expectedTof * 0.30 - 0.25)
      continue
    let distFromMuzzle = length(evt.pos - g_shots[i].fireOrigin)
    if distFromMuzzle < min(30.0, g_shots[i].horizR * 0.35)
      continue
    let dtErr = abs(elapsed - g_shots[i].expectedTof)
    if dtErr < bestScore
      bestScore = dtErr
      bestIdx = i

  if bestIdx < 0
    return

  if g_shots[bestIdx].hitDirect
    g_shots[bestIdx].active = false
    return

  let shot = g_shots[bestIdx]
  var tgtNow = shot.aimWorld
  var tgtNowSpd = shot.tgtSpeedMps
  let tUnit = get_unit_by_eid(EntityId(uint(shot.targetEid)))
  if tUnit != null && afcs_finite3(tUnit.pos)
    tgtNow = tUnit.pos + shot.partOffset
    if afcs_finite3(tUnit.vel)
      tgtNowSpd = max(tgtNowSpd, length(tUnit.vel))

  let dxLine = tgtNow.x - shot.fireOrigin.x
  let dzLine = tgtNow.z - shot.fireOrigin.z
  let lineR = sqrt(dxLine * dxLine + dzLine * dzLine)
  if lineR < 30.0
    return
  let ux = dxLine / lineR
  let uz = dzLine / lineR
  let rx = -uz
  let rz = ux

  let missX = evt.pos.x - tgtNow.x
  let missZ = evt.pos.z - tgtNow.z
  let alongErrM = missX * ux + missZ * uz
  let crossErrM = missX * rx + missZ * rz
  let totalMissM = sqrt(alongErrM * alongErrM + crossErrM * crossErrM)

  let shortReject = -max(130.0, lineR * 0.25)
  let maxReject = max(240.0, lineR * 0.30)
  if totalMissM > maxReject * 1.5
    return

  g_shots[bestIdx].active = false

  g_afcs.lastImpactValid = true
  g_afcs.lastImpactAt = now
  g_afcs.lastImpactPos = evt.pos
  g_afcs.lastImpactAlongM = alongErrM
  g_afcs.lastImpactCrossM = crossErrM
  g_afcs.lastImpactHit = (totalMissM <= 3.2)

  // Guard: ONLY learn static ballistic calibration on slow/stationary targets (< 1.2 m/s AND drift < 3m),
  // ignore high-vertical-error obstacle/crest hits, and reject burst shells fired before an earlier CAL UPDATE!
  let vertErrM = abs(evt.pos.y - tgtNow.y)
  let maxVertCal = max(8.0, lineR * 0.015)
  let maxDriftM = tgtNowSpd * shot.expectedTof
  if !autoCalOn || tgtNowSpd >= 1.2 || maxDriftM >= 3.0 || vertErrM > maxVertCal || alongErrM < shortReject || totalMissM > maxReject
    return

  let cIdx = afcs_get_cal_slot_idx(shot.calKey)
  if cIdx < 0
    return

  let converged = g_cals[cIdx].samples >= 3
  let maxAlongCal = converged ? max(18.0, lineR * 0.022) : max(45.0, lineR * 0.065)
  let maxCrossCal = converged ? max(12.0, lineR * 0.018) : max(30.0, lineR * 0.045)
  if abs(alongErrM) > maxAlongCal || abs(crossErrM) > maxCrossCal
    return

  if abs(g_cals[cIdx].rangeMult - shot.shotRangeMult) > 0.003 || abs(g_cals[cIdx].yawBiasDeg - shot.shotYawBiasDeg) > 0.05
    return

  if abs(alongErrM) <= 1.0 && abs(crossErrM) <= 1.0
    g_cals[cIdx].hits++
    g_cals[cIdx].samples++
    return

  let earlySample = g_cals[cIdx].samples < 2
  let gain = earlySample ? (abs(alongErrM) <= 15.0 ? 0.45 : 0.30) : (abs(alongErrM) <= 8.0 ? 0.22 : 0.12)
  let maxStepR = earlySample ? 0.012 : 0.006
  let maxStepY = earlySample ? 0.35 : 0.18
  let dRangeFrac = clamp((-alongErrM / max(80.0, lineR)) * gain, -maxStepR, maxStepR)
  let crossAngDeg = atan2(crossErrM, max(80.0, lineR)) * AFCS_RAD_TO_DEG
  let dYawDeg = clamp(-crossAngDeg * gain * 0.55, -maxStepY, maxStepY)

  g_cals[cIdx].rangeMult = clamp(g_cals[cIdx].rangeMult + dRangeFrac, 0.90, 1.12)
  g_cals[cIdx].yawBiasDeg = clamp(g_cals[cIdx].yawBiasDeg + dYawDeg, -1.2, 1.2)
  g_cals[cIdx].samples++
  print("WTOFFLINE AFCS CAL UPDATE key={shot.calKey} along={alongErrM}m cross={crossErrM}m -> rangeMult={g_cals[cIdx].rangeMult} yawBias={g_cals[cIdx].yawBiasDeg}\n")

// =========================================================================
// Primary + Secondary Weapon Resolver
// =========================================================================
def private afcs_extract_weapon(hero : Unit const?;
                                chosen : Weapon const? implicit;
                                fallbackTrigGroup : int;
                                trustFallbackGroup : bool;
                                var outSnap : AfcsWeaponSnap&;
                                var outBulletName : string&;
                                var outBulletType : string&;
                                now : float) : bool
  if chosen == null || chosen.isDummyGun
    return false
  var shootTm : float3x4
  weapon_calcShootTm(chosen, hero.unitTm, false, 0, false, shootTm)
  outSnap.valid = true
  outSnap.muzzle = afcs_finite3(shootTm[3]) ? shootTm[3] : (hero.pos + float3(0.0, 2.2, 0.0))
  outSnap.fwd = (afcs_finite3(shootTm[0]) && length_sq(shootTm[0]) > 0.001) ? normalize(shootTm[0]) : hero.unitTm[0]
  outSnap.turretNo = chosen.turretNo
  outSnap.trigGroup = fallbackTrigGroup
  outSnap.ammoCount = chosen.countBullets
  outSnap.isLauncher = chosen.prop.launcher
  outSnap.speed = 0.0
  outSnap.caliber = 0.125
  outSnap.mass = 25.0
  outSnap.cx = 0.34
  outSnap.gunReady = false
  outSnap.hasEngineCx = false
  outSnap.hasEngineCal = false
  outBulletName = ""
  outBulletType = ""

  let sh = chosen.prop.shellProps
  if sh != null && sh.shellPropsId.valid
    shell_start_get_props(sh.shellPropsId) <| $(props : ShellStartProps)
      if props.speed > 20.0 && props.speed < 3000.0
        outSnap.speed = props.speed

  let gun = as_gun(chosen)
  if gun != null
    outSnap.gunReady = !gun.isInoperable && chosen.countBullets > 0 && gun.nextShotAtTime <= now + 0.02
    if gun.properties != null && length(gun.properties.bulletSets) > 0
      assume bs = gun.currentBulletSet
      if length(bs.bullet) > 0 && bs.bullet[0] != null
        let b0 = bs.bullet[0]
        outBulletName = "{b0.getName}"
        outBulletType = "{b0.getType}"
        let bp = get_proj_ballistics(*b0)
        if bp != null
          if bp.caliber > 0.005 && bp.caliber < 1.0
            outSnap.caliber = bp.caliber
            outSnap.hasEngineCal = true
          static_if typeinfo(has_field<ballisticCaliber> bp)
            if bp.ballisticCaliber > 0.005 && bp.ballisticCaliber < 1.0
              outSnap.caliber = bp.ballisticCaliber
              outSnap.hasEngineCal = true
          if bp.mass > 0.01 && bp.mass < 2000.0
            outSnap.mass = bp.mass
          static_if typeinfo(has_field<cx> bp)
            if bp.cx > 0.005 && bp.cx < 5.0
              outSnap.cx = bp.cx
              outSnap.hasEngineCx = true
  else
    outSnap.isLauncher = true
    outSnap.gunReady = chosen.countBullets > 0 && (now < g_afcs.lastRealShotAt || (now - g_afcs.lastRealShotAt) >= 0.25)

  if !trustFallbackGroup
    for tIdx, turret in iter_range(hero.weap.turret), hero.weap.turret
      if tIdx == outSnap.turretNo
        outSnap.trigGroup = int(turret.triggerGroupNo)
        break
  return true

def private afcs_pick_group_weapon(hero : Unit const?; group : WeaponTriggerGroups;
                                   var outSnap : AfcsWeaponSnap&;
                                   var outBName : string&;
                                   var outBType : string&;
                                   now : float) : bool
  var bestScore = -1.0
  var found = false
  foreach_weapon_by_trigger_group(hero.weap.Weapons, group) <| $(w)
    var cand = AfcsWeaponSnap()
    var bN = ""
    var bT = ""
    if afcs_extract_weapon(hero, w, int(group), true, cand, bN, bT, now)
      let sc = cand.caliber * 100.0 + (cand.ammoCount > 0 ? 50.0 : 0.0)
      if sc > bestScore
        bestScore = sc
        outSnap = cand
        outBName = bN
        outBType = bT
        found = true
  return found

def private afcs_select_weapon(hero : Unit const?; weaponMode : int;
                               var outSnap : AfcsWeaponSnap&;
                               var outBName : string&;
                               var outBType : string&;
                               var outHasSecondary : bool&;
                               var outHasSpecial : bool&;
                               now : float) : bool
  outSnap = AfcsWeaponSnap()
  outBName = ""
  outBType = ""
  outHasSecondary = false
  outHasSpecial = false
  if hero.weap == null
    return false

  var pri = AfcsWeaponSnap()
  var priN = ""
  var priT = ""
  let hasPri = afcs_pick_group_weapon(hero, WeaponTriggerGroups.TRIGGER_GROUP_PRIMARY, pri, priN, priT, now)

  var sec = AfcsWeaponSnap()
  var secN = ""
  var secT = ""
  let hasSec = afcs_pick_group_weapon(hero, WeaponTriggerGroups.TRIGGER_GROUP_SECONDARY, sec, secN, secT, now)
  outHasSecondary = hasSec

  var spc = AfcsWeaponSnap()
  var spcN = ""
  var spcT = ""
  var hasSpc = false
  var bestSpcScore = -1.0
  var candSpc = AfcsWeaponSnap()
  var candSpcN = ""
  var candSpcT = ""
  if afcs_pick_group_weapon(hero, WeaponTriggerGroups.TRIGGER_GROUP_SPECIAL_GUN, candSpc, candSpcN, candSpcT, now)
    let sc = (candSpc.ammoCount > 0 ? 1000.0 : 0.0) + (candSpc.isLauncher ? 200.0 : 0.0) + candSpc.caliber * 100.0
    if sc > bestSpcScore
      bestSpcScore = sc
      spc = candSpc
      spcN = candSpcN
      spcT = candSpcT
      hasSpc = true
  if afcs_pick_group_weapon(hero, WeaponTriggerGroups.TRIGGER_GROUP_ROCKETS, candSpc, candSpcN, candSpcT, now)
    let sc = (candSpc.ammoCount > 0 ? 1000.0 : 0.0) + (candSpc.isLauncher ? 200.0 : 0.0) + candSpc.caliber * 100.0
    if sc > bestSpcScore
      bestSpcScore = sc
      spc = candSpc
      spcN = candSpcN
      spcT = candSpcT
      hasSpc = true
  if afcs_pick_group_weapon(hero, WeaponTriggerGroups.TRIGGER_GROUP_ROCKETS_SECONDARY, candSpc, candSpcN, candSpcT, now)
    let sc = (candSpc.ammoCount > 0 ? 1000.0 : 0.0) + (candSpc.isLauncher ? 200.0 : 0.0) + candSpc.caliber * 100.0
    if sc > bestSpcScore
      bestSpcScore = sc
      spc = candSpc
      spcN = candSpcN
      spcT = candSpcT
      hasSpc = true
  if afcs_pick_group_weapon(hero, WeaponTriggerGroups.TRIGGER_GROUP_ROCKETS_TERTIARY, candSpc, candSpcN, candSpcT, now)
    let sc = (candSpc.ammoCount > 0 ? 1000.0 : 0.0) + (candSpc.isLauncher ? 200.0 : 0.0) + candSpc.caliber * 100.0
    if sc > bestSpcScore
      bestSpcScore = sc
      spc = candSpc
      spcN = candSpcN
      spcT = candSpcT
      hasSpc = true
  outHasSpecial = hasSpc

  var mg = AfcsWeaponSnap()
  var mgN = ""
  var mgT = ""
  let hasMg = afcs_pick_group_weapon(hero, WeaponTriggerGroups.TRIGGER_GROUP_MACHINE_GUN, mg, mgN, mgT, now)

  if weaponMode == AFCS_WEAP_SPECIAL && hasSpc
    outSnap = spc
    outBName = spcN
    outBType = spcT
    return true
  if weaponMode == AFCS_WEAP_SECONDARY && hasSec
    outSnap = sec
    outBName = secN
    outBType = secT
    return true
  if weaponMode == AFCS_WEAP_PRIMARY && hasPri
    outSnap = pri
    outBName = priN
    outBType = priT
    return true

  if hasSec && sec.ammoCount > 0 && (!hasPri || (sec.caliber >= 0.075 && pri.caliber <= 0.045))
    outSnap = sec
    outBName = secN
    outBType = secT
    return true

  if hero.curWeapon != null
    var curS = AfcsWeaponSnap()
    var curN = ""
    var curT = ""
    if afcs_extract_weapon(hero, hero.curWeapon, int(WeaponTriggerGroups.TRIGGER_GROUP_PRIMARY), false, curS, curN, curT, now)
      if curS.ammoCount > 0
        outSnap = curS
        outBName = curN
        outBType = curT
        return true

  if hasPri && pri.ammoCount > 0
    outSnap = pri
    outBName = priN
    outBType = priT
    return true
  if hasSec && sec.ammoCount > 0
    outSnap = sec
    outBName = secN
    outBType = secT
    return true
  if hasSpc && spc.ammoCount > 0
    outSnap = spc
    outBName = spcN
    outBType = spcT
    return true
  if hasMg && mg.ammoCount > 0
    outSnap = mg
    outBName = mgN
    outBType = mgT
    return true
  if hasPri
    outSnap = pri
    outBName = priN
    outBType = priT
    return true
  if hasSec
    outSnap = sec
    outBName = secN
    outBType = secT
    return true
  if hasSpc
    outSnap = spc
    outBName = spcN
    outBType = spcT
    return true
  if hasMg
    outSnap = mg
    outBName = mgN
    outBType = mgT
    return true
  return false

// =========================================================================
// RK2 Ballistic Solver (Exact War Thunder Constant-Cx Drag + Rocket Thrust)
// =========================================================================
def private afcs_shell_v0(cfg : AfcsShellCfg&) : float
  if cfg.isRocket && cfg.force > 10.0 && cfg.timeFire > 0.05
    return max(2.0, cfg.startSpeed)
  return cfg.isRocket ? (cfg.startSpeed > 15.0 ? cfg.startSpeed : cfg.speed) : cfg.speed

def private afcs_shell_valid(cfg : AfcsShellCfg&) : bool
  return afcs_shell_v0(cfg) >= 15.0 || (cfg.isRocket && cfg.force > 10.0 && cfg.timeFire > 0.05)

def private afcs_accel_2d(cfg : AfcsShellCfg&; t : float; vx : float; vy : float) : float2
  let v = sqrt(vx * vx + vy * vy)
  let baseM = cfg.mass > 0.05 ? cfg.mass : 25.0
  let endM = cfg.massEnd > 0.05 ? cfg.massEnd : baseM
  var m = baseM
  var thrustA = 0.0
  if cfg.isRocket && cfg.timeFire > 0.0
    if t < cfg.timeFire
      let frac = clamp(t / cfg.timeFire, 0.0, 1.0)
      m = max(1.0, baseM + (endM - baseM) * frac)
      if cfg.maxSpeed <= 10.0 || v < cfg.maxSpeed
        thrustA = cfg.force / m
    else
      m = max(1.0, endM)
  let cal = cfg.caliber > 0.005 ? cfg.caliber : 0.125
  let dragCx = cfg.cx > 0.005 ? cfg.cx : 0.34
  let k = AFCS_DRAG_AIR_CONST * dragCx * cal * cal / m
  let dragF = k * v
  let invV = v > 0.0001 ? (1.0 / v) : 0.0
  return float2(thrustA * vx * invV - dragF * vx, thrustA * vy * invV - dragF * vy - AFCS_GRAVITY)

def private afcs_rk2_step(cfg : AfcsShellCfg&; dt : float;
                          var x : float&; var y : float&;
                          var vx : float&; var vy : float&; var t : float&)
  let a1 = afcs_accel_2d(cfg, t, vx, vy)
  let mvx = vx + 0.5 * dt * a1.x
  let mvy = vy + 0.5 * dt * a1.y
  let a2 = afcs_accel_2d(cfg, t + 0.5 * dt, mvx, mvy)
  x += dt * mvx
  y += dt * mvy
  vx += dt * a2.x
  vy += dt * a2.y
  t += dt
  if cfg.isRocket && cfg.maxSpeed > 10.0 && t <= cfg.timeFire + dt
    let sp = sqrt(vx * vx + vy * vy)
    if sp > cfg.maxSpeed
      let sc = cfg.maxSpeed / sp
      vx *= sc
      vy *= sc

def private afcs_sim_at_time(theta : float; cfg : AfcsShellCfg&; targetT : float;
                             var outX : float&; var outY : float&)
  outX = 0.0
  outY = 0.0
  let v0 = afcs_shell_v0(cfg)
  if !afcs_shell_valid(cfg) || targetT <= 0.0
    return
  var x = 0.0
  var y = 0.0
  var vx = v0 * cos(theta)
  var vy = v0 * sin(theta)
  var t = 0.0
  let dt = 0.04
  let maxSteps = clamp(int(targetT / dt) + 2, 1, 1500)
  for _s in range(maxSteps)
    let px = x
    let py = y
    let pt = t
    afcs_rk2_step(cfg, dt, x, y, vx, vy, t)
    if t >= targetT
      let frac = clamp((targetT - pt) / dt, 0.0, 1.0)
      outX = px + (x - px) * frac
      outY = py + (y - py) * frac
      return
    if y < -2500.0
      break
  outX = x
  outY = y

def private afcs_sim_to_range_fast(theta : float; cfg : AfcsShellCfg&; targetR : float;
                                   var outY : float&) : bool
  let v0 = afcs_shell_v0(cfg)
  if !afcs_shell_valid(cfg)
    return false
  var x = 0.0
  var y = 0.0
  var vx = v0 * cos(theta)
  var vy = v0 * sin(theta)
  var t = 0.0
  let dt = 0.05
  for _s in range(800)
    let px = x
    let py = y
    afcs_rk2_step(cfg, dt, x, y, vx, vy, t)
    if x >= targetR
      let frac = x > px ? clamp((targetR - px) / (x - px), 0.0, 1.0) : 1.0
      outY = py + (y - py) * frac
      return true
    if y < -2500.0 || (vx < 0.15 && t > 1.0)
      break
  return false

def private afcs_sim_to_range_full(theta : float; cfg : AfcsShellCfg&; targetR : float;
                                   var outY : float&; var outTof : float&;
                                   var outApex : float&; var outImpactDeg : float&) : bool
  let v0 = afcs_shell_v0(cfg)
  if !afcs_shell_valid(cfg)
    return false
  var x = 0.0
  var y = 0.0
  var maxY = 0.0
  var vx = v0 * cos(theta)
  var vy = v0 * sin(theta)
  var t = 0.0
  let dt = 0.025
  for _s in range(2400)
    let px = x
    let py = y
    let pt = t
    afcs_rk2_step(cfg, dt, x, y, vx, vy, t)
    if y > maxY
      maxY = y
    if x >= targetR
      let frac = x > px ? clamp((targetR - px) / (x - px), 0.0, 1.0) : 1.0
      outY = py + (y - py) * frac
      outTof = pt + dt * frac
      outApex = maxY
      outImpactDeg = atan2(-vy, max(0.5, vx)) * AFCS_RAD_TO_DEG
      return true
    if y < -2500.0 || (vx < 0.15 && t > 1.0)
      break
  return false

def private afcs_sim_to_range(theta : float; cfg : AfcsShellCfg&; targetR : float;
                              var outY : float&; var outTof : float&) : bool
  var aTmp = 0.0
  var iTmp = 0.0
  return afcs_sim_to_range_full(theta, cfg, targetR, outY, outTof, aTmp, iTmp)

def private afcs_sim_level_range(deltaTheta : float; cfg : AfcsShellCfg&) : float
  if deltaTheta <= 0.00005
    return 0.0
  let v0 = afcs_shell_v0(cfg)
  if !afcs_shell_valid(cfg)
    return 0.0
  var x = 0.0
  var y = 0.0
  var vx = v0 * cos(deltaTheta)
  var vy = v0 * sin(deltaTheta)
  var t = 0.0
  let dt = 0.02
  for step in range(3000)
    let px = x
    let py = y
    afcs_rk2_step(cfg, dt, x, y, vx, vy, t)
    if step > 0 && y <= 0.0 && vy < 0.0
      let denom = py - y
      let frac = denom > 0.00001 ? clamp(py / denom, 0.0, 1.0) : 1.0
      return px + (x - px) * frac
    if y < -2500.0
      break
  return 0.0

def private afcs_solve_elevation(horizR : float; targetDy : float; cfg : AfcsShellCfg&; hintTheta : float;
                                 var outTheta : float&; var outTof : float&;
                                 var outApex : float&; var outImpactDeg : float&) : bool
  outApex = max(0.0, targetDy)
  outImpactDeg = 0.0
  let slantR = sqrt(horizR * horizR + targetDy * targetDy)
  if slantR < 12.0
    outTheta = atan2(targetDy, max(1.0, horizR))
    outTof = 0.04
    return true
  if horizR < 8.0
    outTheta = atan2(targetDy, max(1.0, horizR))
    outTof = clamp(slantR / max(50.0, afcs_shell_v0(cfg)), 0.04, 15.0)
    return true
  let losAng = atan2(targetDy, horizR)
  let maxTh = (targetDy > 15.0 || losAng > 0.60) ? 1.52 : 0.7854
  if losAng >= maxTh - 0.01
    return false
  let maxErrY = max(4.0, horizR * 0.01)
  var lo = losAng
  var hi = 0.0
  var foundBracket = false
  var yLo = 0.0
  var yHi = 0.0

  if hintTheta > -1.0 && hintTheta >= losAng - 0.05 && hintTheta <= maxTh + 0.05
    let candLo = max(losAng, hintTheta - 0.07)
    let candHi = min(maxTh, hintTheta + 0.07)
    if candHi > candLo + 0.0005 && afcs_sim_to_range_fast(candLo, cfg, horizR, yLo) && afcs_sim_to_range_fast(candHi, cfg, horizR, yHi)
      if yLo < targetDy && yHi >= targetDy
        lo = candLo
        hi = candHi
        foundBracket = true

  if !foundBracket
    var prevTh = losAng
    var bestY = -99999.0
    var yTmp = 0.0
    for i in range(1, 17)
      let th = losAng + (maxTh - losAng) * (float(i) / 16.0)
      if afcs_sim_to_range_fast(th, cfg, horizR, yTmp)
        if yTmp >= targetDy
          lo = prevTh
          hi = th
          foundBracket = true
          break
        if yTmp > bestY
          bestY = yTmp
        elif yTmp < bestY - 5.0
          break
      prevTh = th
  if !foundBracket
    return false

  var yMid = 0.0
  for _it in range(12)
    let mid = 0.5 * (lo + hi)
    if afcs_sim_to_range_fast(mid, cfg, horizR, yMid) && yMid >= targetDy
      hi = mid
    else
      lo = mid
  outTheta = 0.5 * (lo + hi)
  var yFinal = 0.0
  if !afcs_sim_to_range_full(outTheta, cfg, horizR, yFinal, outTof, outApex, outImpactDeg)
    return false
  return abs(yFinal - targetDy) <= maxErrY

def private afcs_solve_elevation_high_arc(horizR : float; targetDy : float; cfg : AfcsShellCfg&;
                                          var outTheta : float&; var outTof : float&;
                                          var outApex : float&; var outImpactDeg : float&) : bool
  outApex = max(0.0, targetDy)
  outImpactDeg = 0.0
  if horizR < 80.0
    return false
  let minTh = 0.7854
  let maxTh = 1.26
  var yLo = 0.0
  if !afcs_sim_to_range_fast(minTh, cfg, horizR, yLo) || yLo < targetDy
    return false
  var lo = minTh
  var hi = maxTh
  var foundBracket = false
  var prevTh = minTh
  var yTmp = 0.0
  for i in range(1, 13)
    let th = minTh + (maxTh - minTh) * (float(i) / 12.0)
    if !afcs_sim_to_range_fast(th, cfg, horizR, yTmp) || yTmp < targetDy
      lo = prevTh
      hi = th
      foundBracket = true
      break
    prevTh = th
  if !foundBracket
    return false
  var yMid = 0.0
  for _it in range(12)
    let mid = 0.5 * (lo + hi)
    if afcs_sim_to_range_fast(mid, cfg, horizR, yMid) && yMid >= targetDy
      lo = mid
    else
      hi = mid
  outTheta = 0.5 * (lo + hi)
  var yFinal = 0.0
  if !afcs_sim_to_range_full(outTheta, cfg, horizR, yFinal, outTof, outApex, outImpactDeg)
    return false
  return abs(yFinal - targetDy) <= max(6.0, horizR * 0.015)

// =========================================================================
// Budgeted Round-Robin Real-Time Enemy Attackability Scanner
// =========================================================================
def private afcs_live_sim_end_y(theta : float; cfg : AfcsShellCfg&; targetR : float; var outY : float&) : bool
  let v0 = afcs_shell_v0(cfg)
  if !afcs_shell_valid(cfg)
    return false
  var x = 0.0
  var y = 0.0
  var vx = v0 * cos(theta)
  var vy = v0 * sin(theta)
  var t = 0.0
  let dt = 0.06
  for _s in range(600)
    let px = x
    let py = y
    afcs_rk2_step(cfg, dt, x, y, vx, vy, t)
    if x >= targetR
      let frac = x > px ? clamp((targetR - px) / (x - px), 0.0, 1.0) : 1.0
      outY = py + (y - py) * frac
      return true
    if y < -2500.0 || (vx < 0.8 && t > 1.0)
      break
  return false

def private afcs_live_eval_enemy(muzzle : float3; targetPos : float3; cfg : AfcsShellCfg&) : int
  let v0 = afcs_shell_v0(cfg)
  if !afcs_shell_valid(cfg)
    return 1
  let dx = targetPos.x - muzzle.x
  let dy = targetPos.y - muzzle.y
  let dz = targetPos.z - muzzle.z
  let horizR = sqrt(dx * dx + dz * dz)
  if horizR < 2.0
    return 2

  let losAng = atan2(dy, horizR)
  let maxTh = dy > 40.0 ? 1.32 : 0.7854
  if losAng >= maxTh - 0.01
    return 1

  var lo = losAng
  var hi = 0.0
  var found = false
  var yTmp = 0.0
  var prevTh = losAng
  var bestY = -99999.0
  for i in range(1, 11)
    let th = losAng + (maxTh - losAng) * (float(i) / 10.0)
    if afcs_live_sim_end_y(th, cfg, horizR, yTmp)
      if yTmp >= dy
        lo = prevTh
        hi = th
        found = true
        break
      if yTmp > bestY
        bestY = yTmp
      elif yTmp < bestY - 5.0
        break
    prevTh = th
  if !found
    return 1
  for _it in range(8)
    let mid = 0.5 * (lo + hi)
    if afcs_live_sim_end_y(mid, cfg, horizR, yTmp) && yTmp >= dy
      hi = mid
    else
      lo = mid
  let solveTh = 0.5 * (lo + hi)

  let ux = dx / horizR
  let uz = dz / horizR
  let startSkipR = min(4.0, horizR * 0.25)
  let endStopR = max(startSkipR + 0.5, horizR - 2.5)
  if horizR < 10.0
    let shortVec = targetPos - muzzle
    let shortLen = length(shortVec)
    if shortLen > 3.0
      let sDir = shortVec / shortLen
      var dHitS = max(0.5, shortLen - 3.0)
      var nHitS = float3()
      if traceray_normalized(muzzle + sDir * 1.5, sDir, dHitS, nHitS, AFCS_HARD_RAY_FLAGS)
        return 1
    return 2

  let segStep = (endStopR - startSkipR) / 8.0
  var x = 0.0
  var y = 0.0
  var vx = v0 * cos(solveTh)
  var vy = v0 * sin(solveTh)
  var t = 0.0
  let dt = 0.04
  var started = false
  var reachedEnd = false
  var prevW = muzzle
  var nextR = startSkipR

  for _s in range(900)
    let px = x
    let py = y
    afcs_rk2_step(cfg, dt, x, y, vx, vy, t)
    if !started && x >= startSkipR
      let f = x > px ? clamp((startSkipR - px) / (x - px), 0.0, 1.0) : 1.0
      prevW = float3(muzzle.x + ux * startSkipR, muzzle.y + py + (y - py) * f, muzzle.z + uz * startSkipR)
      started = true
      nextR = startSkipR + segStep
    if !started
      continue
    let done = x >= endStopR
    if x >= nextR || done
      let cx = min(x, endStopR)
      let f = x > px ? clamp((cx - px) / (x - px), 0.0, 1.0) : 1.0
      let curW = float3(muzzle.x + ux * cx, muzzle.y + py + (y - py) * f, muzzle.z + uz * cx)
      let seg = curW - prevW
      let segLen = length(seg)
      if segLen > 0.3
        let dir = seg / segLen
        var dHit = segLen
        var nHit = float3()
        if traceray_normalized(prevW, dir, dHit, nHit, AFCS_HARD_RAY_FLAGS)
          return 1
      prevW = curW
      nextR += segStep
    if done
      reachedEnd = true
      break
    if y < -2500.0
      break
  return reachedEnd ? 2 : 1

def private afcs_live_scan_tick(hero : Unit const?; muzzle : float3; cfg : AfcsShellCfg&;
                                liveEnabled : bool; hasGun : bool; now : float)
  if !liveEnabled
    if g_liveCount > 0 || g_afcs.liveScanDirty
      g_liveCount = 0
      g_liveCursor = 0
      g_liveListAt = -10.0
      g_afcs.liveScanDirty = false
      g_afcs.lastLiveEmitAt = now
      using() <| $(var eb : DataBlock)
        add(eb, "liveScan", false)
        add(eb, "cnt", 0)
        hud_notify_script("wtoffline_afcs_enemy_states", eb)
    return

  if !hasGun || !afcs_shell_valid(cfg)
    if g_liveCount > 0 || g_afcs.liveScanDirty
      g_liveCount = 0
      g_liveCursor = 0
      g_liveListAt = -10.0
      g_afcs.liveScanDirty = false
      g_afcs.lastLiveEmitAt = now
      using() <| $(var eb : DataBlock)
        add(eb, "liveScan", liveEnabled)
        add(eb, "cnt", 0)
        hud_notify_script("wtoffline_afcs_enemy_states", eb)
    return

  if g_liveListAt < 0.0 || now < g_liveListAt || (now - g_liveListAt) >= 0.60
    var prevEid : int[32]
    var prevSt : int[32]
    let prevCnt = g_liveCount
    for pi in range(prevCnt)
      prevEid[pi] = g_liveEid[pi]
      prevSt[pi] = g_liveSt[pi]
    var newCnt = 0
    let myArmy = int(hero.army)
    let heroEid = hero.eid
    query() <| $ [es] (eid : EntityId; unit__ref : UnitRef)
      if newCnt >= AFCS_LIVE_CAP
        return
      let u = unit__ref.unit
      if u == null || u.eid == heroEid || !u.isAlive || u.isDelayed
        return
      let uArmy = int(u.army)
      if !(u.isTank || (as_gm(u) != null && u.weap != null)) || uArmy == myArmy || (uArmy != 1 && uArmy != 2)
        return
      let eInt = int(uint(u.eid))
      var keptSt = 0
      for qi in range(prevCnt)
        if prevEid[qi] == eInt
          keptSt = prevSt[qi]
          break
      g_liveEid[newCnt] = eInt
      g_liveSt[newCnt] = keptSt
      newCnt++
    g_liveCount = newCnt
    if g_liveCount == 0 || g_liveCursor >= g_liveCount
      g_liveCursor = 0
    g_liveListAt = now

  if g_liveCount > 0
    let evalIdx = g_liveCursor
    g_liveCursor = (g_liveCursor + 1) % g_liveCount
    let eu = get_unit_by_eid(EntityId(uint(g_liveEid[evalIdx])))
    if eu != null && eu.isAlive && !eu.isDelayed && afcs_finite3(eu.pos)
      g_liveSt[evalIdx] = afcs_live_eval_enemy(muzzle, eu.pos + float3(0.0, 1.35, 0.0), cfg)
    else
      g_liveSt[evalIdx] = 0

  if g_afcs.liveScanDirty || g_afcs.lastLiveEmitAt < 0.0 || now < g_afcs.lastLiveEmitAt || (now - g_afcs.lastLiveEmitAt) >= 0.25
    g_afcs.liveScanDirty = false
    g_afcs.lastLiveEmitAt = now
    using() <| $(var eb : DataBlock)
      add(eb, "liveScan", true)
      add(eb, "cnt", g_liveCount)
      for i in range(g_liveCount)
        add(eb, "e{i}", g_liveEid[i])
        add(eb, "s{i}", g_liveSt[i])
      hud_notify_script("wtoffline_afcs_enemy_states", eb)

def private afcs_check_arc_clearance(hero : Unit const?; muzzle : float3; aimWorld : float3;
                                     theta : float; cfg : AfcsShellCfg&;
                                     var outStatus : int&; var outBlockDist : float&; var outMinClr : float&)
  outStatus = AFCS_ARC_UNKNOWN
  outBlockDist = 0.0
  outMinClr = -1.0
  let v0 = afcs_shell_v0(cfg)
  if !afcs_shell_valid(cfg)
    return
  let dx = aimWorld.x - muzzle.x
  let dz = aimWorld.z - muzzle.z
  let horizR = sqrt(dx * dx + dz * dz)
  if horizR < 2.0
    return
  let ux = dx / horizR
  let uz = dz / horizR
  let startSkipR = min(4.0, horizR * 0.25)
  let endStopR = max(startSkipR + 0.5, horizR - 2.5)

  let myArmy = int(hero.army)
  let heroEid = hero.eid
  var friendlyBlocked = false
  query() <| $ [es] (eid : EntityId; unit__ref : UnitRef)
    if friendlyBlocked
      return
    let u = unit__ref.unit
    if u == null || u.eid == heroEid || !u.isAlive || u.isDelayed
      return
    if int(u.army) != myArmy || (!u.isTank && as_gm(u) == null)
      return
    let dp = u.pos - muzzle
    let along = dp.x * ux + dp.z * uz
    if along < 2.5 || along > endStopR
      return
    let perp = abs(dp.x * (-uz) + dp.z * ux)
    if perp < 4.5
      var yAtF = 0.0
      var tAtF = 0.0
      if afcs_sim_to_range(theta, cfg, along, yAtF, tAtF)
        let shellY = muzzle.y + yAtF
        if shellY >= u.pos.y - 0.5 && shellY <= u.pos.y + 3.4
          friendlyBlocked = true
          outBlockDist = along
  if friendlyBlocked
    outStatus = AFCS_ARC_FRIENDLY_BLOCK
    return

  if horizR < 14.0
    let shortVec = aimWorld - muzzle
    let shortLen = length(shortVec)
    if shortLen > 3.0
      let dirS = shortVec / shortLen
      let pS = muzzle + dirS * 2.0
      let checkLen = max(0.5, shortLen - 4.0)
      var dHitS = checkLen
      var nHitS = float3()
      if traceray_normalized(pS, dirS, dHitS, nHitS, AFCS_HARD_RAY_FLAGS)
        outBlockDist = 2.0 + dHitS
        var dTS = checkLen
        var nTS = float3()
        let isTerrS = traceray_normalized(pS, dirS, dTS, nTS, AFCS_TERRAIN_ONLY_FLAGS) && abs(dTS - dHitS) < 1.0
        outStatus = isTerrS ? AFCS_ARC_BLOCKED_TERRAIN : AFCS_ARC_BLOCKED_STRUCT
        return
    outStatus = AFCS_ARC_CLEAR
    return

  let numSegs = (aimWorld.y - muzzle.y > 25.0) ? clamp(int(horizR / 120.0), 8, 22) : clamp(int(horizR / 35.0), 16, 56)
  let segStep = (endStopR - startSkipR) / float(numSegs)

  var x = 0.0
  var y = 0.0
  var vx = v0 * cos(theta)
  var vy = v0 * sin(theta)
  var t = 0.0
  var started = false
  var reachedEnd = false
  var prevW = muzzle
  var nextR = startSkipR
  var segIdx = 0
  var minClr = 999.0
  var gotClr = false
  let dt = 0.02

  for _s in range(3000)
    let px = x
    let py = y
    afcs_rk2_step(cfg, dt, x, y, vx, vy, t)
    if !started && x >= startSkipR
      let f = x > px ? clamp((startSkipR - px) / (x - px), 0.0, 1.0) : 1.0
      prevW = float3(muzzle.x + ux * startSkipR, muzzle.y + py + (y - py) * f, muzzle.z + uz * startSkipR)
      started = true
      nextR = startSkipR + segStep
    if !started
      continue
    let done = x >= endStopR
    if x >= nextR || done
      let cx = min(x, endStopR)
      let f = x > px ? clamp((cx - px) / (x - px), 0.0, 1.0) : 1.0
      let curW = float3(muzzle.x + ux * cx, muzzle.y + py + (y - py) * f, muzzle.z + uz * cx)
      let seg = curW - prevW
      let segLen = length(seg)
      if segLen > 0.3
        let dir = seg / segLen
        var dHit = segLen
        var nHit = float3()
        if traceray_normalized(prevW, dir, dHit, nHit, AFCS_HARD_RAY_FLAGS)
          let hp = prevW + dir * dHit
          outBlockDist = sqrt((hp.x - muzzle.x) * (hp.x - muzzle.x) + (hp.z - muzzle.z) * (hp.z - muzzle.z))
          var dTerr = segLen
          var nTerr = float3()
          let isTerr = traceray_normalized(prevW, dir, dTerr, nTerr, AFCS_TERRAIN_ONLY_FLAGS) && abs(dTerr - dHit) < 1.2
          outStatus = isTerr ? AFCS_ARC_BLOCKED_TERRAIN : AFCS_ARC_BLOCKED_STRUCT
          return
      if segIdx > 0 && (segIdx % 4) == 0
        var dDown = 45.0
        var nDown = float3()
        if traceray_normalized(curW, float3(0.0, -1.0, 0.0), dDown, nDown, AFCS_HARD_RAY_FLAGS)
          gotClr = true
          if dDown < minClr
            minClr = dDown
      prevW = curW
      segIdx++
      nextR += segStep
    if done
      reachedEnd = true
      break
    if y < -2500.0
      break

  if !reachedEnd
    outStatus = AFCS_ARC_UNKNOWN
    return
  if gotClr
    outMinClr = minClr
    outStatus = minClr < 3.5 ? AFCS_ARC_NEAR : AFCS_ARC_CLEAR
  else
    outStatus = AFCS_ARC_CLEAR

// =========================================================================
// REAL 32-Pt Terrain Cross-Section + 24-Pt RK2 Parabola + Exact RK2 Flying Shells
// =========================================================================
def private afcs_pack_flying_shells(var tb : DataBlock&; now : float; curTargetEid : int) : int
  // Collect all live shells and sort by smallest ETA first!
  var idxs : int[8]
  var etas : float[8]
  var nLive = 0
  for si in range(AFCS_SHOT_RING_CAP)
    if !g_shots[si].active
      continue
    let elap = now - g_shots[si].fireTime
    let totT = max(0.2, g_shots[si].expectedTof)
    if elap < 0.0 || elap > totT + 0.8
      continue
    idxs[nLive] = si
    etas[nLive] = max(0.0, totT - elap)
    nLive++
  for i in range(nLive)
    for j in range(i + 1, nLive)
      if etas[j] < etas[i]
        let te = etas[i]; etas[i] = etas[j]; etas[j] = te
        let ti = idxs[i]; idxs[i] = idxs[j]; idxs[j] = ti

  let emitN = min(nLive, 6)
  for k in range(emitN)
    let si = idxs[k]
    let elap = max(0.0, now - g_shots[si].fireTime)
    let totT = max(0.2, g_shots[si].expectedTof)
    let eta = max(0.0, totT - elap)
    var xAt = 0.0
    var yAt = 0.0
    afcs_sim_at_time(g_shots[si].thetaRad, g_shots[si].cfg, min(elap, totT), xAt, yAt)
    let prog = g_shots[si].horizR > 1.0 ? clamp(xAt / g_shots[si].horizR, 0.0, 1.0) : clamp(elap / totT, 0.0, 1.0)
    let yArc = g_shots[si].fireOrigin.y + yAt
    let sx = g_shots[si].fireOrigin.x + (g_shots[si].aimWorld.x - g_shots[si].fireOrigin.x) * prog
    let sz = g_shots[si].fireOrigin.z + (g_shots[si].aimWorld.z - g_shots[si].fireOrigin.z) * prog
    add(tb, "sf{k}", prog)
    add(tb, "sy{k}", yArc)
    add(tb, "sx{k}", sx)
    add(tb, "sz{k}", sz)
    add(tb, "se{k}", eta)
    add(tb, "sh{k}", g_shots[si].hitDirect)
    add(tb, "st{k}", g_shots[si].targetEid == curTargetEid && curTargetEid != 0)
  add(tb, "shellCnt", emitN)
  return emitN

def private afcs_emit_artillery_profile(muzzle : float3; aimWorld : float3;
                                        theta : float; tof : float; apexRelM : float; impactDeg : float;
                                        arcStatus : int; blockDist : float;
                                        cfg : AfcsShellCfg&; now : float; targetEid : int; lockGen : int)
  let dx = aimWorld.x - muzzle.x
  let dz = aimWorld.z - muzzle.z
  let horizR = sqrt(dx * dx + dz * dz)
  let v0 = afcs_shell_v0(cfg)
  if horizR < 15.0 || !afcs_shell_valid(cfg)
    afcs_emit_shells_only_or_clear(now, targetEid, lockGen)
    return
  let ux = dx / horizR
  let uz = dz / horizR

  using() <| $(var tb : DataBlock)
    add(tb, "valid", true)
    add(tb, "targetEid", targetEid)
    add(tb, "lockGen", lockGen)
    add(tb, "horizR", horizR)
    add(tb, "startY", muzzle.y)
    add(tb, "tgtY", aimWorld.y)
    add(tb, "apexY", muzzle.y + apexRelM)
    add(tb, "apexRelM", apexRelM)
    add(tb, "tof", tof)
    add(tb, "thetaDeg", theta * AFCS_RAD_TO_DEG)
    add(tb, "impactDeg", impactDeg)
    add(tb, "arcStatus", arcStatus)
    add(tb, "blockFrac", horizR > 1.0 ? clamp(blockDist / horizR, 0.0, 1.0) : 0.0)
    add(tb, "nowTime", now)

    // 1. Sample 17 real terrain + building heights (indices 0,2,4,...,30,31) & interpolate odds (34 raycasts total!)
    let topProbeY = max(muzzle.y, aimWorld.y) + max(180.0, apexRelM + 80.0)
    let maxDrop = topProbeY - min(muzzle.y, aimWorld.y) + 260.0
    var tyArr : float[32]
    var hyArr : float[32]
    for i in range(32)
      if (i % 2) == 0 || i == 31
        let f = float(i) / 31.0
        let wx = muzzle.x + ux * (horizR * f)
        let wz = muzzle.z + uz * (horizR * f)
        var terrY = muzzle.y + (aimWorld.y - muzzle.y) * f
        var hardY = terrY
        var dT = maxDrop
        var nT = float3()
        if traceray_normalized(float3(wx, topProbeY, wz), float3(0.0, -1.0, 0.0), dT, nT, AFCS_TERRAIN_ONLY_FLAGS)
          terrY = topProbeY - dT
          hardY = terrY
        var dH = maxDrop
        var nH = float3()
        if traceray_normalized(float3(wx, topProbeY, wz), float3(0.0, -1.0, 0.0), dH, nH, AFCS_HARD_RAY_FLAGS)
          hardY = max(terrY, topProbeY - dH)
        tyArr[i] = terrY
        hyArr[i] = hardY
    for k in range(15)
      let oi = k * 2 + 1
      tyArr[oi] = 0.5 * (tyArr[oi - 1] + tyArr[oi + 1])
      hyArr[oi] = 0.5 * (hyArr[oi - 1] + hyArr[oi + 1])
    for ei in range(32)
      add(tb, "ty{ei}", tyArr[ei])
      add(tb, "hy{ei}", hyArr[ei])

    // 2. Sample 24 exact RK2 parabolic curve points (0..100% range)
    var x = 0.0
    var y = 0.0
    var vx = v0 * cos(theta)
    var vy = v0 * sin(theta)
    var t = 0.0
    let dt = 0.02
    var sampleIdx = 1
    add(tb, "py0", muzzle.y)
    var nextR = horizR / 23.0
    for _s in range(3000)
      if sampleIdx >= 24
        break
      let px = x
      let py = y
      afcs_rk2_step(cfg, dt, x, y, vx, vy, t)
      while sampleIdx < 24 && x >= nextR
        let frac = x > px ? clamp((nextR - px) / (x - px), 0.0, 1.0) : 1.0
        add(tb, "py{sampleIdx}", muzzle.y + py + (y - py) * frac)
        sampleIdx++
        nextR = horizR * (float(sampleIdx) / 23.0)
      if y < -2500.0 || vx < 0.8
        break
    while sampleIdx < 24
      add(tb, "py{sampleIdx}", aimWorld.y)
      sampleIdx++

    afcs_pack_flying_shells(tb, now, targetEid)
    g_afcs.trajWasValid = true
    hud_notify_script("wtoffline_afcs_traj", tb)

def private afcs_emit_shells_only_or_clear(now : float; curTargetEid : int; lockGen : int)
  using() <| $(var tb : DataBlock)
    add(tb, "valid", false)
    add(tb, "targetEid", curTargetEid)
    add(tb, "lockGen", lockGen)
    let cnt = afcs_pack_flying_shells(tb, now, curTargetEid)
    if cnt > 0 || g_afcs.trajWasValid
      g_afcs.trajWasValid = (cnt > 0)
      hud_notify_script("wtoffline_afcs_traj", tb)

// =========================================================================
// REAL 3D VEHICLE MESH RAYTRACER & PART CLASSIFIER (collres_traceray 56x36!)
// =========================================================================
def private afcs_classify_part_full(lowName : string; var outCat : int&; var outLabel : string&) : bool
  // Categories:
  //   0=hull armor, 1=turret armor, 2=gun barrel, 3=tracks/wheels
  //   4=ammo rack, 5=breech/drive, 6=crew, 7=engine/fuel/trans
  if find(lowName, "ammo") >= 0
    outCat = 4
    outLabel = "弹药架"
    return true
  if find(lowName, "breech") >= 0 || find(lowName, "cannon_breech") >= 0
    outCat = 5
    outLabel = "炮闩"
    return true
  if find(lowName, "drive_turret") >= 0 || find(lowName, "turret_ring") >= 0
    outCat = 5
    outLabel = "方向机"
    return true
  if find(lowName, "gun_barrel") >= 0 || find(lowName, "cannon") >= 0
    outCat = 2
    outLabel = "炮管"
    return true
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
  if find(lowName, "track") >= 0 || find(lowName, "wheel") >= 0 || find(lowName, "suspension") >= 0
    outCat = 3
    outLabel = "履带/负重轮"
    return true
  if find(lowName, "turret") >= 0 || find(lowName, "gun_mask") >= 0 || find(lowName, "cupola") >= 0 || find(lowName, "mantlet") >= 0 || find(lowName, "era") >= 0
    outCat = 1
    outLabel = find(lowName, "top") >= 0 || find(lowName, "roof") >= 0 || find(lowName, "cupola") >= 0 ? "炮塔顶甲" : "炮塔"
    return true
  if find(lowName, "body") >= 0 || find(lowName, "superstructure") >= 0 || find(lowName, "hull") >= 0 || find(lowName, "armor") >= 0 || find(lowName, "skirt") >= 0 || find(lowName, "fender") >= 0 || find(lowName, "composite") >= 0
    outCat = 0
    outLabel = find(lowName, "top") >= 0 ? "车体顶甲" : (find(lowName, "front") >= 0 ? "车体首上/下" : "车体装甲")
    return true
  outCat = 0
  outLabel = "装甲部件"
  return false

def private afcs_mesh_cam_basis(yawDeg : float; pitchDeg : float;
                                var outRight : float3&; var outUp : float3&; var outFwd : float3&)
  // Smooth continuous orbit camera basis (pole-free up to 88 deg top-down, matches offlineafcs.nut!)
  let yr = yawDeg * AFCS_DEG_TO_RAD
  let pr = clamp(pitchDeg, -25.0, 88.0) * AFCS_DEG_TO_RAD
  let sy = sin(yr)
  let cy = cos(yr)
  let sp = sin(pr)
  let cp = cos(pr)
  outFwd = float3(-sy * cp, -sp, -cy * cp)
  outRight = float3(cy, 0.0, -sy)
  outUp = float3(-sy * sp, cp, -cy * sp)

def private afcs_mesh_fit_half_extent(bMin : float3; bMax : float3; center : float3;
                                      camRight : float3; camUp : float3) : float
  // Project all 8 AABB corners onto (camRight, camUp) so top-down view NEVER clips long hulls/barrels!
  let aspect = float(MESH_H) / float(MESH_W)
  var maxR = 1.6
  var maxU = 1.2
  for ix in range(2)
    let x = ix == 0 ? bMin.x : bMax.x
    for iy in range(2)
      let y = iy == 0 ? bMin.y : bMax.y
      for iz in range(2)
        let z = iz == 0 ? bMin.z : bMax.z
        let d = float3(x - center.x, y - center.y, z - center.z)
        maxR = max(maxR, abs(dot(d, camRight)))
        maxU = max(maxU, abs(dot(d, camUp)))
  return max(maxR, maxU / aspect) * 0.94

// Auto-detect whether unit.visual.collNodeTree is tank-local (0), world-space (1), or invalid/null (2).
// Prevents aiming at map origin (0,0,0) and prevents missing all 2016 3D mesh rays!
def private afcs_detect_coll_space(tUnit : Unit const?; cr : CollisionResource; nodeTree : GeomNodeTree const?) : int
  if nodeTree == null || collres_get_nodesCount(cr) <= 0
    return 2
  var probeTm : float3x4
  collres_get_collision_node_tm(cr, 0, IDENT_TM, nodeTree, probeTm)
  if afcs_finite3(probeTm[3]) && length_sq(probeTm[3]) <= 400.0
    return 0
  if afcs_finite3(probeTm[3]) && length_sq(probeTm[3] - tUnit.pos) <= 400.0
    return 1
  return 2

def private afcs_coll_node_local_tm(tUnit : Unit const?; cr : CollisionResource; nodeTree : GeomNodeTree const?;
                                    spaceMode : int; idx : int; var outLocalTm : float3x4&) : bool
  if spaceMode == 0
    collres_get_collision_node_tm(cr, idx, IDENT_TM, nodeTree, outLocalTm)
  elif spaceMode == 1
    var wTm : float3x4
    collres_get_collision_node_tm(cr, idx, tUnit.unitTm, nodeTree, wTm)
    outLocalTm = inverse(tUnit.unitTm) * wTm
  else
    collres_get_collision_node_tm(cr, idx, IDENT_TM, null, outLocalTm)
  if afcs_finite3(outLocalTm[3]) && length_sq(outLocalTm[3]) <= 400.0
    return true
  collres_get_collision_node_tm(cr, idx, IDENT_TM, null, outLocalTm)
  return afcs_finite3(outLocalTm[3]) && length_sq(outLocalTm[3]) <= 400.0

def private afcs_mesh_start_trace(tUnit : Unit const?; targetEid : int; lockGen : int;
                                  yawDeg : float; pitchDeg : float; xray : bool; viewSeq : int)
  if tUnit == null || tUnit.visual == null || tUnit.visual.collisionResource == null
    g_mesh.active = false
    g_mesh.retryPending = true
    g_mesh.targetEid = targetEid
    g_mesh.lockGen = lockGen
    g_mesh.reqViewSeq = viewSeq
    g_mesh.yawDeg = yawDeg
    g_mesh.pitchDeg = pitchDeg
    g_mesh.xray = xray
    return
  let bb = tUnit.boundingBox
  let bMin = float3(clamp(bb.boxMin.x, -5.8, -1.0), clamp(bb.boxMin.y, -0.3, 0.6), clamp(bb.boxMin.z, -3.2, -0.8))
  let bMax = float3(clamp(bb.boxMax.x, 1.0, 6.2), clamp(bb.boxMax.y, 1.4, 4.5), clamp(bb.boxMax.z, 0.8, 3.2))
  let ctr = 0.5 * (bMin + bMax)
  var crR = float3()
  var crU = float3()
  var crF = float3()
  afcs_mesh_cam_basis(yawDeg, pitchDeg, crR, crU, crF)
  g_mesh.active = true
  g_mesh.retryPending = false
  g_mesh.targetEid = targetEid
  g_mesh.lockGen = lockGen
  g_mesh.reqViewSeq = viewSeq
  g_mesh.spaceMode = afcs_detect_coll_space(tUnit, *tUnit.visual.collisionResource, tUnit.visual.collNodeTree)
  g_mesh.hitCount = 0
  g_mesh.triedNullFallback = false
  g_mesh.yawDeg = yawDeg
  g_mesh.pitchDeg = pitchDeg
  g_mesh.xray = xray
  g_mesh.cursor = 0
  g_mesh.bbMin = bMin
  g_mesh.bbMax = bMax
  g_mesh.center = ctr
  g_mesh.halfExtent = afcs_mesh_fit_half_extent(bMin, bMax, ctr, crR, crU)

def private afcs_mesh_shade_isects(tUnit : Unit const?; cr : CollisionResource;
                                   isects : CollResIntersectionsType#;
                                   lightDir : float3; camFwd : float3; xray : bool) : int
  if tUnit == null || tUnit.visual == null || length(isects) <= 0
    return 0
  assume dm = *tUnit.visual
  let hit0Id = int(isects[0].collisionNodeId)
  let hit0Name = to_lower(collres_get_node_name(cr, hit0Id))
  var extCat = 0
  var extLbl = ""
  afcs_classify_part_full(hit0Name, extCat, extLbl)
  let nrm = normalize(isects[0].normal)
  let ndotl = max(0.0, dot(nrm, lightDir))
  let rim = 1.0 - clamp(abs(dot(nrm, camFwd)), 0.0, 1.0)
  let lum = clamp(0.18 + ndotl * 0.68 + rim * 0.22, 0.0, 0.999)
  let shade = clamp(int(lum * 7.0), 0, 6)

  var finalCat = extCat
  if xray
    var bestIntCat = -1
    var bestPrio = -1
    for k in range(length(isects))
      let nid = int(isects[k].collisionNodeId)
      let rName = collres_get_node_name(cr, nid)
      var c = 0
      var lb = ""
      afcs_classify_part_full(to_lower(rName), c, lb)
      if c >= 4
        var hp = 1.0
        let pid = find_part_id(tUnit.dmData, rName)
        if pid.valid
          hp = dm |> dm_get_rel_hp(int(pid.id))
        if hp > 0.05
          let pr = c == 4 ? 40 : (c == 5 ? 30 : (c == 6 ? 20 : 10))
          if pr > bestPrio
            bestPrio = pr
            bestIntCat = c
    if bestIntCat >= 4
      finalCat = bestIntCat

  return clamp(finalCat, 0, 7) * 7 + shade + 1

def private afcs_mesh_step_trace(tUnit : Unit const?; now : float)
  if !g_mesh.active || tUnit == null || tUnit.visual == null
    g_mesh.active = false
    g_mesh.retryPending = true
    return
  assume dm = *tUnit.visual
  if dm.collisionResource == null
    g_mesh.active = false
    g_mesh.retryPending = true
    return
  assume cr = *dm.collisionResource

  let uTm = tUnit.unitTm
  let isWorldSpace = (g_mesh.spaceMode == 1)
  let useTree = g_mesh.spaceMode == 2 ? null : dm.collNodeTree
  let traceTm = isWorldSpace ? uTm : IDENT_TM
  var camRightLoc = float3()
  var camUpLoc = float3()
  var camFwdLoc = float3()
  afcs_mesh_cam_basis(g_mesh.yawDeg, g_mesh.pitchDeg, camRightLoc, camUpLoc, camFwdLoc)
  let lightDirLoc = normalize(camRightLoc * 0.45 + camUpLoc * 0.72 - camFwdLoc * 0.53)
  let rayDir = isWorldSpace ? normalize(rotate(uTm, camFwdLoc)) : camFwdLoc
  let lightDir = isWorldSpace ? normalize(rotate(uTm, lightDirLoc)) : lightDirLoc
  let halfW = g_mesh.halfExtent * 1.18
  let halfH = halfW * (float(MESH_H) / float(MESH_W))
  let camDist = 14.0

  // Trace 252 rays per frame -> full 56x36 real 3D mesh finishes in 8 frames (~0.13s), zero stutter!
  let endCur = min(MESH_PIXELS, g_mesh.cursor + 252)
  for pxIdx in range(g_mesh.cursor, endCur)
    let row = pxIdx / MESH_W
    let col = pxIdx % MESH_W
    let u = ((float(col) + 0.5) / float(MESH_W)) * 2.0 - 1.0
    let v = 1.0 - ((float(row) + 0.5) / float(MESH_H)) * 2.0
    let rayOrigLoc = g_mesh.center - camFwdLoc * camDist + camRightLoc * (u * halfW) + camUpLoc * (v * halfH)
    let rayOrig = isWorldSpace ? (uTm * rayOrigLoc) : rayOrigLoc
    var code = 0
    var maxT = 28.0
    cr |> collres_traceray(traceTm, useTree, rayOrig, rayDir, maxT, true, uint8(BehaviorFlag.TRACEABLE)) <| $(is_hit : bool; isects : CollResIntersectionsType#)
      if is_hit
        code = afcs_mesh_shade_isects(tUnit, cr, isects, lightDir, rayDir, g_mesh.xray)
    if code == 0
      var maxT2 = 28.0
      cr |> collres_traceray(traceTm, useTree, rayOrig, rayDir, maxT2, true, uint8(BehaviorFlag.PHYS_COLLIDABLE)) <| $(is_hit : bool; isects : CollResIntersectionsType#)
        if is_hit
          code = afcs_mesh_shade_isects(tUnit, cr, isects, lightDir, rayDir, g_mesh.xray)
    if code > 0
      g_mesh.hitCount++
    g_mesh.pixels[pxIdx] = code

  g_mesh.cursor = endCur
  if g_mesh.cursor >= MESH_PIXELS
    if g_mesh.hitCount < 8 && g_mesh.spaceMode != 2 && !g_mesh.triedNullFallback
      g_mesh.spaceMode = 2
      g_mesh.triedNullFallback = true
      g_mesh.cursor = 0
      g_mesh.hitCount = 0
      return
    g_mesh.active = false
    g_mesh.retryPending = false
    g_mesh.lastAutoRefreshAt = now
    // Commit published snapshot atomically on completion so clicks match the EXACT visible frame!
    g_mesh.pubValid = true
    g_mesh.pubTargetEid = g_mesh.targetEid
    g_mesh.pubLockGen = g_mesh.lockGen
    g_mesh.pubViewSeq = g_mesh.reqViewSeq
    g_mesh.pubSpaceMode = g_mesh.spaceMode
    g_mesh.pubYawDeg = g_mesh.yawDeg
    g_mesh.pubPitchDeg = g_mesh.pitchDeg
    g_mesh.pubXray = g_mesh.xray
    g_mesh.pubCenter = g_mesh.center
    g_mesh.pubHalfExtent = g_mesh.halfExtent
    print("WTOFFLINE AFCS MESH3D done eid={g_mesh.pubTargetEid} hits={g_mesh.hitCount}/2016 space={g_mesh.pubSpaceMode}\n")
    let meshStr = build_string() <| $(var writer)
      for i in range(MESH_PIXELS)
        writer |> write_char(33 + clamp(g_mesh.pixels[i], 0, 62))
    using() <| $(var mb : DataBlock)
      add(mb, "eid", g_mesh.pubTargetEid)
      add(mb, "lockGen", g_mesh.pubLockGen)
      add(mb, "viewSeq", g_mesh.pubViewSeq)
      add(mb, "w", MESH_W)
      add(mb, "h", MESH_H)
      add(mb, "yawDeg", g_mesh.pubYawDeg)
      add(mb, "pitchDeg", g_mesh.pubPitchDeg)
      add(mb, "xray", g_mesh.pubXray)
      add(mb, "cx", g_mesh.pubCenter.x)
      add(mb, "cy", g_mesh.pubCenter.y)
      add(mb, "cz", g_mesh.pubCenter.z)
      add(mb, "halfExtent", g_mesh.pubHalfExtent)
      add(mb, "meshStr", meshStr)
      hud_notify_script("wtoffline_afcs_mesh3d", mb)

// Exact 3D click picking on the PUBLISHED real raytraced vehicle mesh (matches spaceMode 0/1/2!)
def private afcs_mesh_pick_try(tUnit : Unit const?; cr : CollisionResource;
                               traceTm : float3x4; useTree : GeomNodeTree const?;
                               rayOrig : float3; rayDir : float3; behFlag : uint8;
                               isWorldSpace : bool; spaceMode : int;
                               var outPartIdx : int&; var outUseLocal : bool&;
                               var outLocalPos : float3&; var outDispLocal : float3&; var outLabel : string&) : bool
  if tUnit == null || tUnit.visual == null
    return false
  assume dm = *tUnit.visual
  var picked = false
  var maxT = 28.0
  let invUnitTm = inverse(tUnit.unitTm)
  cr |> collres_traceray(traceTm, useTree, rayOrig, rayDir, maxT, true, behFlag) <| $(is_hit : bool; isects : CollResIntersectionsType#)
    if !is_hit || length(isects) <= 0
      return
    picked = true
    var bestK = 0
    if g_mesh.pubXray
      var bestPrio = -1
      for k in range(length(isects))
        let nid = int(isects[k].collisionNodeId)
        let rName = collres_get_node_name(cr, nid)
        var c = 0
        var lb = ""
        afcs_classify_part_full(to_lower(rName), c, lb)
        if c >= 4
          var hp = 1.0
          let pid = find_part_id(tUnit.dmData, rName)
          if pid.valid
            hp = dm |> dm_get_rel_hp(int(pid.id))
          if hp > 0.05
            let pr = c == 4 ? 40 : (c == 5 ? 30 : (c == 6 ? 20 : 10))
            if pr > bestPrio
              bestPrio = pr
              bestK = k
    let hitId = int(isects[bestK].collisionNodeId)
    let hitName = collres_get_node_name(cr, hitId)
    var cOut = 0
    var lblOut = ""
    afcs_classify_part_full(to_lower(hitName), cOut, lblOut)
    let hitPt = rayOrig + rayDir * isects[bestK].intersectionT
    let hitPtLoc = isWorldSpace ? (invUnitTm * hitPt) : hitPt
    outDispLocal = hitPtLoc
    var nLocTm : float3x4
    if afcs_coll_node_local_tm(tUnit, cr, dm.collNodeTree, spaceMode, hitId, nLocTm)
      outPartIdx = hitId
      outUseLocal = true
      outLocalPos = inverse(nLocTm) * hitPtLoc
    else
      outPartIdx = -1
      outUseLocal = true
      outLocalPos = hitPtLoc
    outLabel = lblOut
  return picked

def private afcs_mesh_pick_click(tUnit : Unit const?; targetEid : int; lockGen : int; u01 : float; v01 : float;
                                 var outPartIdx : int&; var outUseLocal : bool&;
                                 var outLocalPos : float3&; var outDispLocal : float3&; var outLabel : string&) : bool
  if tUnit == null || tUnit.visual == null || !g_mesh.pubValid || g_mesh.pubTargetEid != targetEid || g_mesh.pubLockGen != lockGen
    return false
  assume dm = *tUnit.visual
  if dm.collisionResource == null
    return false
  assume cr = *dm.collisionResource

  let uTm = tUnit.unitTm
  let spaceMode = g_mesh.pubSpaceMode
  let isWorldSpace = (spaceMode == 1)
  let useTree = spaceMode == 2 ? null : dm.collNodeTree
  let traceTm = isWorldSpace ? uTm : IDENT_TM
  var camRightLoc = float3()
  var camUpLoc = float3()
  var camFwdLoc = float3()
  afcs_mesh_cam_basis(g_mesh.pubYawDeg, g_mesh.pubPitchDeg, camRightLoc, camUpLoc, camFwdLoc)
  let halfW = g_mesh.pubHalfExtent * 1.18
  let halfH = halfW * (float(MESH_H) / float(MESH_W))
  let camDist = 14.0
  let u = clamp(u01, 0.0, 1.0) * 2.0 - 1.0
  let v = 1.0 - clamp(v01, 0.0, 1.0) * 2.0
  let rayOrigLoc = g_mesh.pubCenter - camFwdLoc * camDist + camRightLoc * (u * halfW) + camUpLoc * (v * halfH)
  let rayOrig = isWorldSpace ? (uTm * rayOrigLoc) : rayOrigLoc
  let rayDir = isWorldSpace ? normalize(rotate(uTm, camFwdLoc)) : camFwdLoc

  if afcs_mesh_pick_try(tUnit, cr, traceTm, useTree, rayOrig, rayDir, uint8(BehaviorFlag.TRACEABLE), isWorldSpace, spaceMode, outPartIdx, outUseLocal, outLocalPos, outDispLocal, outLabel)
    return true
  return afcs_mesh_pick_try(tUnit, cr, traceTm, useTree, rayOrig, rayDir, uint8(BehaviorFlag.PHYS_COLLIDABLE), isWorldSpace, spaceMode, outPartIdx, outUseLocal, outLocalPos, outDispLocal, outLabel)

def private afcs_emit_target_3d_meta(tUnit : Unit const?; targetEid : int; lockGen : int; heroPos : float3; isLobShell : bool;
                                     var outLosYawDeg : float&) : int
  outLosYawDeg = 0.0
  if tUnit == null || tUnit.visual == null
    return -1
  assume dm = *tUnit.visual
  if dm.collisionResource == null
    return -1
  assume cr = *dm.collisionResource
  let nCount = collres_get_nodesCount(cr)
  if nCount <= 0
    return -1

  let toHero = heroPos - tUnit.pos
  let locX = dot(toHero, tUnit.unitTm[0])
  let locZ = dot(toHero, tUnit.unitTm[2])
  // In afcs_mesh_cam_basis: camPosDir = (sin(yr)*cos(pr), sin(pr), cos(yr)*cos(pr))
  // Matching hero's real incoming direction (locX, locZ) -> yr = atan2(locX, locZ)!
  let losYawDeg = atan2(locX, locZ) * AFCS_RAD_TO_DEG
  outLosYawDeg = losYawDeg

  var bestIdx = -1
  var bestScore = -9999.0

  using() <| $(var blk : DataBlock)
    add(blk, "eid", targetEid)
    add(blk, "name", "{tUnit.fullName}")
    add(blk, "losYawDeg", losYawDeg)
    let bb = tUnit.boundingBox
    add(blk, "bbMinX", clamp(bb.boxMin.x, -5.5, -1.0))
    add(blk, "bbMinY", clamp(bb.boxMin.y, -0.3, 0.6))
    add(blk, "bbMinZ", clamp(bb.boxMin.z, -3.0, -0.8))
    add(blk, "bbMaxX", clamp(bb.boxMax.x, 1.0, 6.0))
    add(blk, "bbMaxY", clamp(bb.boxMax.y, 1.4, 4.5))
    add(blk, "bbMaxZ", clamp(bb.boxMax.z, 0.8, 3.0))

    let spaceMode = afcs_detect_coll_space(tUnit, cr, dm.collNodeTree)
    var emitted = 0
    for i in range(nCount)
      if emitted >= 32
        break
      let rawName = collres_get_node_name(cr, i)
      let lowName = to_lower(rawName)
      var cat = 0
      var lbl = ""
      afcs_classify_part_full(lowName, cat, lbl)
      if cat < 4 && cat != 1
        continue
      var nLocTm : float3x4
      if !afcs_coll_node_local_tm(tUnit, cr, dm.collNodeTree, spaceMode, i, nLocTm)
        continue
      let nBb = collres_get_node_bbox(cr, i)
      let cLoc = nLocTm * nBb.center
      if !afcs_finite3(cLoc) || length_sq(cLoc) > 100.0
        continue
      var relHp = 1.0
      let pid = find_part_id(tUnit.dmData, rawName)
      if pid.valid
        relHp = dm |> dm_get_rel_hp(int(pid.id))

      add(blk, "ni{emitted}", i)
      add(blk, "c{emitted}", cat)
      add(blk, "l{emitted}", lbl)
      add(blk, "hp{emitted}", relHp)
      add(blk, "x{emitted}", cLoc.x)
      add(blk, "y{emitted}", cLoc.y)
      add(blk, "z{emitted}", cLoc.z)

      var score = 0.0
      if isLobShell
        if cat == 1
          score = 80.0 + cLoc.y * 25.0
        elif cat == 5
          score = 60.0 + cLoc.y * 15.0
      else
        if cat == 4 && relHp > 0.1
          score = 100.0
        elif cat == 5 && relHp > 0.1
          score = 88.0
        elif cat == 6 && relHp > 0.1
          score = 72.0
        elif cat == 1
          score = 50.0
      if score > bestScore
        bestScore = score
        bestIdx = i
      emitted++

    add(blk, "count", emitted)
    add(blk, "lockGen", lockGen)
    add(blk, "defaultPartIdx", (!tUnit.isTank && as_gm(tUnit) == null) ? -1 : bestIdx)
    hud_notify_script("wtoffline_afcs_target_model", blk)
  return (!tUnit.isTank && as_gm(tUnit) == null) ? -1 : bestIdx

def private afcs_unit_center_world(u : Unit const?; isAir : bool) : float3
  if u == null
    return float3(0.0, 0.0, 0.0)
  let bb = u.boundingBox
  let bMin = bb.boxMin
  let bMax = bb.boxMax
  if afcs_finite3(bMin) && afcs_finite3(bMax) && bMax.x > bMin.x + 0.2 && bMax.y > bMin.y + 0.2 && bMax.z > bMin.z + 0.2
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
    if afcs_finite3(wCenter) && length_sq(wCenter - u.pos) < 100.0
      return wCenter
  let basePos = afcs_finite3(u.unitTm[3]) ? u.unitTm[3] : u.pos
  return basePos + float3(0.0, isAir ? 0.0 : 1.35, 0.0)

def private afcs_resolve_part_world(tUnit : Unit const?; partIndex : int; useLocal : bool; localPos : float3) : float3
  let isAir = !tUnit.isTank && as_gm(tUnit) == null
  if isAir && partIndex < 0 && !useLocal
    return afcs_unit_center_world(tUnit, true)
  if partIndex >= 0 && tUnit.visual != null
    assume dm = *tUnit.visual
    if dm.collisionResource != null
      assume cr = *dm.collisionResource
      if partIndex < collres_get_nodesCount(cr)
        let spaceMode = afcs_detect_coll_space(tUnit, cr, dm.collNodeTree)
        var nLocTm : float3x4
        if afcs_coll_node_local_tm(tUnit, cr, dm.collNodeTree, spaceMode, partIndex, nLocTm)
          // If useLocal is true alongside partIndex >= 0, localPos is a NODE-LOCAL click offset -> tracks rotating turret/barrel!
          let pt = (useLocal && afcs_finite3(localPos) && length_sq(localPos) <= 100.0) ? localPos : collres_get_node_bbox(cr, partIndex).center
          let cLoc = nLocTm * pt
          if afcs_finite3(cLoc) && length_sq(cLoc) <= 100.0
            let wPos = tUnit.unitTm * cLoc
            if afcs_finite3(wPos) && length_sq(wPos - tUnit.pos) <= 225.0
              return wPos
  if useLocal && afcs_finite3(localPos) && length_sq(localPos) <= 100.0
    let wPos = tUnit.unitTm * localPos
    if afcs_finite3(wPos) && length_sq(wPos - tUnit.pos) <= 225.0
      return wPos
  return afcs_unit_center_world(tUnit, isAir)

// =========================================================================
// Main Autonomous Fire Control ES
// =========================================================================
[es(tag=server, after=aimod_ground_firecontrol_pid_es)]
def wtoffline_afcs_firecontrol_es(act : UpdateStageInfoAct;
                                  var afcs__enabled : bool&;
                                  afcs__cmdSeq : int;
                                  afcs__lockGen : int;
                                  var afcs__targetEid : int&;
                                  var afcs__aimActive : bool&;
                                  afcs__autoAimEnabled : bool;
                                  afcs__autoCalEnabled : bool;
                                  afcs__xrayEnabled : bool;
                                  afcs__viewYawDeg : float;
                                  afcs__viewPitchDeg : float;
                                  afcs__viewAutoLos : bool;
                                  afcs__viewSeq : int;
                                  afcs__pickSeq : int;
                                  afcs__pickU : float;
                                  afcs__pickV : float;
                                  afcs__calResetSeq : int;
                                  afcs__fireMode : int;
                                  afcs__weaponMode : int;
                                  var afcs__salvoRemain : int&;
                                  afcs__liveScanEnabled : bool;
                                  var afcs__navActive : bool&;
                                  var afcs__partIndex : int&;
                                  var afcs__partUseLocal : bool&;
                                  var afcs__partLocalPos : float3&;
                                  afcs__mmapOpen : bool;
                                  afcs__shellSpeed : float;
                                  afcs__shellStartSpeed : float;
                                  afcs__shellMaxSpeed : float;
                                  afcs__shellCx : float;
                                  afcs__shellMass : float;
                                  afcs__shellMassEnd : float;
                                  afcs__shellCaliber : float;
                                  afcs__shellForce : float;
                                  afcs__shellTimeFire : float;
                                  afcs__isRocket : bool;
                                  afcs__isLob : bool;
                                  var afcs__effSpeed : float&;
                                  var afcs__effCx : float&;
                                  var afcs__effCal : float&;
                                  var afcs__effMass : float&;
                                  var afcs__arcStatus : int&;
                                  var afcs__arcBlockDist : float&;
                                  var afcs__arcMinClear : float&;
                                  var afcs__gunErrDeg : float&;
                                  var afcs__tableDist : float&;
                                  var afcs__tof : float&;
                                  var afcs__thetaDeg : float&;
                                  var afcs__firedCount : int&;
                                  afcs__navDistM : float;
                                  afcs__navStatus : int;
                                  var afcs__hullTurnErrRad : float&)
  if afcs__calResetSeq != g_afcs.ackCalResetSeq
    g_afcs.ackCalResetSeq = afcs__calResetSeq
    afcs_reset_all_cals()
    print("WTOFFLINE AFCS CAL reset_all\n")

  if !afcs__enabled
    g_afcs.wasAimActive = false
    g_afcs.hasCmdAngles = false
    g_afcs.fireReqActive = false
    g_afcs.yawStallTimer = 0.0
    g_afcs.hasPrevBarAx = false
    g_afcs.hasPrevRelBarYaw = false
    g_afcs.hasPrevWish = false
    g_afcs.wishAxRate = 0.0
    g_afcs.wishAyRate = 0.0
    g_afcs.lastLeadOff = float3(0.0, 0.0, 0.0)
    g_afcs.mmapGraceUntil = -10.0
    g_afcs.useHighArc = false
    afcs__hullTurnErrRad = 0.0
    afcs__salvoRemain = 0
    g_mesh.active = false
    return
  let player = player_get_local()
  let hero = player != null ? getControlledUnit(*player) : null
  if hero == null || !hero.isAlive || hero.isDelayed || hero.isLoading || as_gm(hero) == null
    afcs__aimActive = false
    afcs__navActive = false
    afcs__salvoRemain = 0
    afcs__hullTurnErrRad = 0.0
    g_afcs.lastHeroEid = 0u
    g_afcs.hasCmdAngles = false
    g_afcs.wasAimActive = false
    g_afcs.fireReqActive = false
    g_afcs.yawStallTimer = 0.0
    g_afcs.hasPrevBarAx = false
    g_afcs.hasPrevRelBarYaw = false
    g_afcs.hasPrevWish = false
    g_afcs.wishAxRate = 0.0
    g_afcs.wishAyRate = 0.0
    g_afcs.lastLeadOff = float3(0.0, 0.0, 0.0)
    g_afcs.mmapGraceUntil = -10.0
    g_afcs.useHighArc = false
    g_mesh.active = false
    return

  var effAimActive = afcs__aimActive && afcs__autoAimEnabled
  let aimJustStarted = effAimActive && !g_afcs.wasAimActive
  if aimJustStarted
    g_afcs.trimAx = 0.0
    g_afcs.trimAy = 0.0
    g_afcs.hasCmdAngles = false
  g_afcs.wasAimActive = effAimActive

  let now = float(get_app().usefulTotalTime)
  let clockReset = (g_afcs.lastSimTime >= 0.0 && now < g_afcs.lastSimTime - 0.5)
  g_afcs.lastSimTime = now
  let heroUid = uint(hero.eid)
  let heroChanged = (heroUid != g_afcs.lastHeroEid)
  if clockReset || heroChanged
    g_afcs.lastModelEmitAt = -10.0
    g_afcs.lastShotPulseAt = -10.0
    g_afcs.lastRealShotAt = -10.0
    g_afcs.lastArcCheckAt = -10.0
    g_afcs.lastTrajEmitAt = -10.0
    g_afcs.lastTelEmitAt = -10.0
    g_afcs.lastLiveEmitAt = -10.0
    g_afcs.lastImpactAt = -10.0
    g_afcs.nearAlignSince = -10.0
    g_afcs.fireReqTime = -10.0
    g_afcs.prevTgtTime = -10.0
    for si in range(AFCS_SHOT_RING_CAP)
      g_shots[si].active = false
    g_liveListAt = -10.0
    g_liveCount = 0
    g_liveCursor = 0
    g_afcs.liveScanDirty = true
    g_afcs.prevSolvedTheta = -10.0
    g_afcs.lastTableTheta = -99.0
    g_afcs.yawStallTimer = 0.0
    g_afcs.hasPrevBarAx = false
    g_afcs.hasPrevRelBarYaw = false
    g_afcs.hasPrevWish = false
    g_afcs.wishAxRate = 0.0
    g_afcs.wishAyRate = 0.0
    g_afcs.lastLeadOff = float3(0.0, 0.0, 0.0)
    g_afcs.mmapGraceUntil = -10.0
    g_afcs.wasMmapOpen = afcs__mmapOpen
    g_afcs.useHighArc = false
    g_afcs.lastTrackedTrig = -1
    g_afcs.lastTrackedAmmo = -1
    g_afcs.fireReqActive = false
    g_afcs.fireReqTimeouts = 0
    g_afcs.lastImpactValid = false
    g_afcs.trajWasValid = false
    afcs__hullTurnErrRad = 0.0
  if aimJustStarted
    g_afcs.mmapGraceUntil = max(g_afcs.mmapGraceUntil, now + 0.60)
  if afcs__mmapOpen != g_afcs.wasMmapOpen
    g_afcs.wasMmapOpen = afcs__mmapOpen
    g_afcs.hasCmdAngles = false
    g_afcs.mmapGraceUntil = max(g_afcs.mmapGraceUntil, now + 0.50)
  if heroChanged
    g_afcs.lastHeroEid = heroUid
    g_afcs.lastModelEid = 0
    g_afcs.hasCmdAngles = false
    g_afcs.trimAx = 0.0
    g_afcs.trimAy = 0.0
    afcs__aimActive = false
    afcs__navActive = false
    afcs__targetEid = 0
    afcs__firedCount = 0
    afcs__salvoRemain = 0
    effAimActive = false
    g_mesh.active = false
    g_mesh.pubValid = false

  if effAimActive && !afcs__mmapOpen && g_afcs.hasCmdAngles && now >= g_afcs.mmapGraceUntil && abs(afcs__hullTurnErrRad) <= 0.045
    let curAng = get_turret_aim_angles()
    let dAx = abs(afcs_wrap_rad(curAng.x - g_afcs.lastCmdAngles.x))
    let dAy = abs(curAng.y - g_afcs.lastCmdAngles.y)
    if sqrt(dAx * dAx + dAy * dAy) > 0.052
      afcs__aimActive = false
      effAimActive = false
      afcs__salvoRemain = 0
      afcs__hullTurnErrRad = 0.0
      g_afcs.hasCmdAngles = false
      g_afcs.fireReqActive = false
      g_afcs.yawStallTimer = 0.0
      g_afcs.hasPrevBarAx = false
      g_afcs.hasPrevRelBarYaw = false
      g_afcs.hasPrevWish = false
      g_afcs.wishAxRate = 0.0
      g_afcs.wishAyRate = 0.0
      print("WTOFFLINE AFCS manual_mouse_yield dAx={dAx} dAy={dAy}\n")
      using() <| $(var ib : DataBlock)
        add(ib, "reason", "mouse_override")
        hud_notify_script("wtoffline_afcs_manual_yield", ib)
  elif !effAimActive
    g_afcs.hasCmdAngles = false
    g_afcs.fireReqActive = false
    g_afcs.nearAlignSince = -10.0
    g_afcs.yawStallTimer = 0.0
    g_afcs.hasPrevBarAx = false
    g_afcs.hasPrevRelBarYaw = false
    g_afcs.hasPrevWish = false
    g_afcs.wishAxRate = 0.0
    g_afcs.wishAyRate = 0.0
    afcs__hullTurnErrRad = 0.0
    afcs__salvoRemain = 0

  var wSnap = AfcsWeaponSnap()
  var activeBName = ""
  var activeBType = ""
  var hasSecondary = false
  var hasSpecial = false
  let hasGun = afcs_select_weapon(hero, afcs__weaponMode, wSnap, activeBName, activeBType, hasSecondary, hasSpecial, now)
  if hasGun
    let ammoDrop = (g_afcs.lastTrackedTrig == wSnap.trigGroup && g_afcs.lastTrackedAmmo > 0 && wSnap.ammoCount >= 0 && (g_afcs.lastTrackedAmmo - wSnap.ammoCount) >= 1 && (g_afcs.lastTrackedAmmo - wSnap.ammoCount) <= 2)
    let fallbackShotDrop = ammoDrop && (!wSnap.gunReady || g_afcs.fireReqActive || wSnap.isLauncher || afcs__isRocket) && (now < g_afcs.lastRealShotAt || (now - g_afcs.lastRealShotAt) > 0.20)
    if fallbackShotDrop
      g_afcs.lastTrackedAmmo = wSnap.ammoCount
      afcs_record_shot(now, afcs__targetEid, wSnap.muzzle, afcs__firedCount, afcs__salvoRemain)
    elif !g_afcs.fireReqActive
      if g_afcs.lastTrackedTrig != wSnap.trigGroup || wSnap.ammoCount > g_afcs.lastTrackedAmmo || now < g_afcs.lastRealShotAt || (now - g_afcs.lastRealShotAt) > 0.25
        g_afcs.lastTrackedTrig = wSnap.trigGroup
        g_afcs.lastTrackedAmmo = wSnap.ammoCount

  let speedMatches = (wSnap.speed > 20.0 && afcs__shellSpeed > 20.0 && abs(afcs__shellSpeed - wSnap.speed) < 35.0)
  let calMatches = (wSnap.caliber <= 0.005 || abs(afcs__shellCaliber - wSnap.caliber) < 0.015 || (speedMatches && afcs__shellCaliber > 0.005 && afcs__shellCaliber <= wSnap.caliber + 0.015))
  let cmdMatchesGun = (wSnap.isLauncher && afcs__isRocket && (afcs__shellSpeed > 15.0 || afcs__shellMaxSpeed > 15.0 || afcs__shellForce > 10.0)) || (!wSnap.isLauncher && afcs__shellSpeed > 20.0 && calMatches && (wSnap.speed <= 20.0 || speedMatches))
  var cfg = AfcsShellCfg()
  cfg.isRocket = (cmdMatchesGun && afcs__isRocket) || wSnap.isLauncher
  cfg.speed = (cmdMatchesGun && afcs__shellSpeed > 15.0) ? afcs__shellSpeed : wSnap.speed
  cfg.startSpeed = (cmdMatchesGun && cfg.isRocket && afcs__shellForce > 10.0 && afcs__shellTimeFire > 0.05) ? max(0.0, afcs__shellStartSpeed) : ((cmdMatchesGun && afcs__shellStartSpeed > 15.0) ? afcs__shellStartSpeed : cfg.speed)
  cfg.maxSpeed = (cmdMatchesGun && afcs__shellMaxSpeed > 15.0) ? afcs__shellMaxSpeed : cfg.speed
  cfg.caliber = cfg.isRocket ? ((cmdMatchesGun && afcs__shellCaliber > 0.005) ? afcs__shellCaliber : wSnap.caliber) : ((cmdMatchesGun && afcs__shellCaliber > 0.005 && (!wSnap.hasEngineCal || afcs__shellCaliber < wSnap.caliber - 0.004)) ? afcs__shellCaliber : (wSnap.hasEngineCal ? wSnap.caliber : ((cmdMatchesGun && afcs__shellCaliber > 0.005) ? afcs__shellCaliber : wSnap.caliber)))
  cfg.mass = (cmdMatchesGun && afcs__shellMass > 0.05) ? afcs__shellMass : wSnap.mass
  cfg.massEnd = (cmdMatchesGun && afcs__shellMassEnd > 0.05) ? afcs__shellMassEnd : cfg.mass
  cfg.cx = cfg.isRocket ? ((cmdMatchesGun && afcs__shellCx > 0.005) ? afcs__shellCx : wSnap.cx) : (wSnap.hasEngineCx ? wSnap.cx : ((cmdMatchesGun && afcs__shellCx > 0.005) ? afcs__shellCx : 0.34))
  cfg.force = cmdMatchesGun ? afcs__shellForce : 0.0
  cfg.timeFire = cmdMatchesGun ? afcs__shellTimeFire : 0.0
  afcs__effSpeed = cfg.speed
  afcs__effCx = cfg.cx
  afcs__effCal = cfg.caliber
  afcs__effMass = cfg.mass

  let calKey = afcs_make_cal_key(cfg.caliber, cfg.speed)
  g_afcs.lastCalKey = calKey
  if hasGun && afcs_shell_valid(cfg)
    let ballSig = float(calKey) + cfg.cx * 10000.0 + cfg.caliber * 1000.0 + cfg.force * 0.01
    if abs(ballSig - g_afcs.lastLoggedBallSig) > 0.01
      g_afcs.lastLoggedBallSig = ballSig
      print("WTOFFLINE AFCS BALLISTICS bullet={activeBName} v0={cfg.speed} cal={cfg.caliber} mass={cfg.mass} cx={cfg.cx} engCx={wSnap.cx} hasEngCx={wSnap.hasEngineCx} blkCx={afcs__shellCx} rocket={cfg.isRocket}\n")
  var calRangeMult = 1.0
  var calYawBiasDeg = 0.0
  var calSamples = 0
  var calHits = 0
  if calKey > 0
    for ci in range(AFCS_CAL_SLOT_CAP)
      if g_cals[ci].used && g_cals[ci].key == calKey
        calRangeMult = afcs__autoCalEnabled ? g_cals[ci].rangeMult : 1.0
        calYawBiasDeg = afcs__autoCalEnabled ? g_cals[ci].yawBiasDeg : 0.0
        calSamples = g_cals[ci].samples
        calHits = g_cals[ci].hits
        break
  g_afcs.lastCalRangeMult = calRangeMult
  g_afcs.lastCalYawBiasDeg = calYawBiasDeg

  var tUnit : Unit const? = null
  if afcs__targetEid != 0
    tUnit = get_unit_by_eid(EntityId(uint(afcs__targetEid)))
    if tUnit == null || !tUnit.isAlive || tUnit.isDelayed
      tUnit = null
      afcs__targetEid = 0
      afcs__aimActive = false
      afcs__salvoRemain = 0
      g_afcs.aimWorldValid = false
      g_afcs.hasCmdAngles = false
      g_afcs.hasPrevWish = false
      g_afcs.wishAxRate = 0.0
      g_afcs.wishAyRate = 0.0
      g_afcs.lastLeadOff = float3(0.0, 0.0, 0.0)
      g_afcs.useHighArc = false
      g_mesh.active = false

  // Real 3D Model metadata + BVH raytraced 56x36 mesh + exact 3D click picking!
  if tUnit != null
    var liveLosYaw = 90.0
    if g_afcs.lastModelEid != afcs__targetEid || g_afcs.autoPartGen != afcs__lockGen || now < g_afcs.lastModelEmitAt || (now - g_afcs.lastModelEmitAt) >= 3.0
      g_afcs.lastModelEid = afcs__targetEid
      g_afcs.lastModelEmitAt = now
      let defP = afcs_emit_target_3d_meta(tUnit, afcs__targetEid, afcs__lockGen, hero.pos, afcs__isLob || cfg.speed < 580.0, liveLosYaw)
      if g_afcs.autoPartGen != afcs__lockGen
        g_afcs.autoPartIdx = defP
        g_afcs.autoPartGen = afcs__lockGen
    else
      let toH = hero.pos - tUnit.pos
      liveLosYaw = atan2(dot(toH, tUnit.unitTm[0]), dot(toH, tUnit.unitTm[2])) * AFCS_RAD_TO_DEG

    // v3.1: legacy 56x36 CPU raytracer disabled (GUI renders real CollisionResource polygons directly)
    g_mesh.active = false

    // Handle exact 3D BVH ray click on the PUBLISHED real tank mesh!
    if afcs__pickSeq != g_afcs.ackPickSeq
      g_afcs.ackPickSeq = afcs__pickSeq
      var pIdx = -1
      var pUseLoc = false
      var pLoc = float3(0.0, 1.4, 0.0)
      var pDisp = float3(0.0, 1.4, 0.0)
      var pLbl = ""
      if afcs_mesh_pick_click(tUnit, afcs__targetEid, afcs__lockGen, afcs__pickU, afcs__pickV, pIdx, pUseLoc, pLoc, pDisp, pLbl)
        afcs__partIndex = pIdx
        afcs__partUseLocal = pUseLoc
        afcs__partLocalPos = pLoc
        g_afcs.arcEvalEid = 0
        g_afcs.lastArcCheckAt = -10.0
        using() <| $(var pb : DataBlock)
          add(pb, "eid", afcs__targetEid)
          add(pb, "lockGen", afcs__lockGen)
          add(pb, "partIdx", pIdx)
          add(pb, "useLocal", pUseLoc)
          add(pb, "lx", pLoc.x)
          add(pb, "ly", pLoc.y)
          add(pb, "lz", pLoc.z)
          add(pb, "dx", pDisp.x)
          add(pb, "dy", pDisp.y)
          add(pb, "dz", pDisp.z)
          add(pb, "label", pLbl)
          hud_notify_script("wtoffline_afcs_part_picked", pb)

  g_afcs.aimWorldValid = false
  var solOk = false
  var theta = 0.0
  var tof = 0.0
  var apexRelM = 0.0
  var impactDeg = 0.0
  var horizR = 0.0
  var dy = 0.0
  var tableDist = 0.0
  var aimWorld = float3(0.0, 0.0, 0.0)
  var truePredWorld = float3(0.0, 0.0, 0.0)
  var tgtSpdKmh = 0.0
  var leadDistM = 0.0

  if tUnit != null && hasGun && afcs_shell_valid(cfg)
    let isAirTarget = !tUnit.isTank && as_gm(tUnit) == null
    let muzzlePos = wSnap.muzzle
    let barrelFwd = wSnap.fwd
    g_afcs.lastMuzzlePos = muzzlePos
    let rawVel = afcs_finite3(tUnit.vel) ? tUnit.vel : float3(0.0, 0.0, 0.0)
    let hVel = afcs_finite3(hero.vel) ? hero.vel : float3(0.0, 0.0, 0.0)
    let tFwd = tUnit.unitTm[0]
    let curTgtYaw = atan2(tFwd.z, tFwd.x)

    // Smoothed moving-target kinematics (60Hz high-G air predictor vs ground curved-track)
    let minKinDt = isAirTarget ? 0.016 : 0.05
    if g_afcs.prevTgtEid != afcs__targetEid || now < g_afcs.prevTgtTime || (now - g_afcs.prevTgtTime) > 0.5
      g_afcs.prevTgtEid = afcs__targetEid
      g_afcs.prevTgtTime = now
      g_afcs.emaVel = rawVel
      g_afcs.tgtAcc = float3(0.0, 0.0, 0.0)
      g_afcs.prevTgtYaw = curTgtYaw
      g_afcs.hasPrevTgtYaw = true
      g_afcs.tgtYawRate = 0.0
      g_afcs.hasPrevWish = false
      g_afcs.wishAxRate = 0.0
      g_afcs.wishAyRate = 0.0
    elif (now - g_afcs.prevTgtTime) >= minKinDt
      let dtt = now - g_afcs.prevTgtTime
      let oldVel = g_afcs.emaVel
      if isAirTarget
        g_afcs.emaVel = g_afcs.emaVel * 0.30 + rawVel * 0.70
        let rawAcc = float3(
          clamp((g_afcs.emaVel.x - oldVel.x) / dtt, -65.0, 65.0),
          clamp((g_afcs.emaVel.y - oldVel.y) / dtt, -65.0, 65.0),
          clamp((g_afcs.emaVel.z - oldVel.z) / dtt, -65.0, 65.0)
        )
        g_afcs.tgtAcc = g_afcs.tgtAcc * 0.65 + rawAcc * 0.35
      else
        g_afcs.emaVel = g_afcs.emaVel * 0.62 + rawVel * 0.38
        let rawAcc = float3(
          clamp((g_afcs.emaVel.x - oldVel.x) / dtt, -8.0, 8.0),
          clamp((g_afcs.emaVel.y - oldVel.y) / dtt, -5.0, 5.0),
          clamp((g_afcs.emaVel.z - oldVel.z) / dtt, -8.0, 8.0)
        )
        g_afcs.tgtAcc = g_afcs.tgtAcc * 0.78 + rawAcc * 0.22
        if g_afcs.hasPrevTgtYaw
          let rawYr = clamp(afcs_wrap_rad(curTgtYaw - g_afcs.prevTgtYaw) / dtt, -0.60, 0.60)
          g_afcs.tgtYawRate = g_afcs.tgtYawRate * 0.72 + rawYr * 0.28
      g_afcs.prevTgtYaw = curTgtYaw
      g_afcs.hasPrevTgtYaw = true
      g_afcs.prevTgtTime = now

    let tSpeedMps = length(g_afcs.emaVel)
    g_afcs.lastTgtSpeedMps = tSpeedMps
    tgtSpdKmh = tSpeedMps * 3.6

    let effPartIdx = (afcs__partIndex >= 0 || afcs__partUseLocal) ? afcs__partIndex : g_afcs.autoPartIdx
    let basePartWorld = afcs_resolve_part_world(tUnit, effPartIdx, afcs__partUseLocal, afcs__partLocalPos)
    g_afcs.lastPartOffset = basePartWorld - tUnit.pos
    let partHeightAboveBase = max(0.3, basePartWorld.y - tUnit.pos.y)
    let relVel = g_afcs.emaVel - hVel
    truePredWorld = basePartWorld
    aimWorld = basePartWorld
    let iters = isAirTarget ? 5 : (length(relVel) > 0.30 ? 3 : 1)
    var iterHint = g_afcs.prevSolvedTheta

    if g_afcs.arcEvalEid != afcs__targetEid || g_afcs.arcEvalGen != afcs__lockGen || g_afcs.arcEvalCmdSeq != afcs__cmdSeq
      g_afcs.useHighArc = false

    for k in range(iters)
      let dx = aimWorld.x - muzzlePos.x
      let ddy = aimWorld.y - muzzlePos.y
      let dz = aimWorld.z - muzzlePos.z
      horizR = sqrt(dx * dx + dz * dz)
      dy = ddy
      if !isAirTarget && g_afcs.useHighArc && (afcs__isLob || cfg.speed < 580.0)
        solOk = afcs_solve_elevation_high_arc(horizR * calRangeMult, dy, cfg, theta, tof, apexRelM, impactDeg)
        if !solOk
          g_afcs.useHighArc = false
          solOk = afcs_solve_elevation(horizR * calRangeMult, dy, cfg, -10.0, theta, tof, apexRelM, impactDeg)
      else
        let maxHint = isAirTarget ? 1.50 : 0.78
        solOk = afcs_solve_elevation(horizR * calRangeMult, dy, cfg, iterHint < maxHint ? iterHint : -10.0, theta, tof, apexRelM, impactDeg)
      if !solOk
        break
      iterHint = theta
      if k + 1 < iters
        let lt = min(tof, 28.0)
        if !isAirTarget
          // Exact chord-factor curved-turn integration + tangential-only acceleration (ZERO centripetal double-count!)
          let vHoriz = sqrt(g_afcs.emaVel.x * g_afcs.emaVel.x + g_afcs.emaVel.z * g_afcs.emaVel.z)
          var dispX = g_afcs.emaVel.x * lt
          var dispZ = g_afcs.emaVel.z * lt
          if vHoriz > 1.2
            let moveYaw = atan2(g_afcs.emaVel.z, g_afcs.emaVel.x)
            let dirX0 = cos(moveYaw)
            let dirZ0 = sin(moveYaw)
            let aTang = clamp(g_afcs.tgtAcc.x * dirX0 + g_afcs.tgtAcc.z * dirZ0, -5.0, 5.0)
            let accT = min(lt, 1.8)
            let arcDist = max(0.0, vHoriz * lt + 0.25 * 0.5 * aTang * accT * accT)
            if abs(g_afcs.tgtYawRate) > 0.025
              let effTurn = clamp(g_afcs.tgtYawRate * min(lt, 3.6) * 0.60, -1.15, 1.15)
              let halfTurn = 0.5 * effTurn
              let chordFactor = abs(halfTurn) > 0.005 ? (sin(halfTurn) / halfTurn) : 1.0
              let midYaw = moveYaw + halfTurn
              dispX = cos(midYaw) * arcDist * chordFactor
              dispZ = sin(midYaw) * arcDist * chordFactor
            else
              dispX = dirX0 * arcDist
              dispZ = dirZ0 * arcDist
          // 1. TRUE target world predicted position (for terrain clamp, M-map intercept marker, profile endpoint!)
          let predX = basePartWorld.x + dispX
          let predZ = basePartWorld.z + dispZ
          var predY = basePartWorld.y + clamp(g_afcs.emaVel.y * lt, -4.0, 4.0)
          if k + 2 >= iters
            let topP = basePartWorld.y + 120.0
            var dTerr = 260.0
            var nTerr = float3()
            if traceray_normalized(float3(predX, topP, predZ), float3(0.0, -1.0, 0.0), dTerr, nTerr, AFCS_TERRAIN_ONLY_FLAGS)
              predY = (topP - dTerr) + partHeightAboveBase
          truePredWorld = float3(predX, predY, predZ)
          // 2. Shooter-velocity-compensated ballistic aim point (ONLY for launch direction & elevation!)
          aimWorld = truePredWorld - float3(hVel.x * lt, hVel.y * lt, hVel.z * lt)
        else
          let vMag = length(g_afcs.emaVel)
          var disp = g_afcs.emaVel * lt
          if isAirTarget && vMag > 12.0
            let vHat = g_afcs.emaVel / vMag
            let rawATang = dot(g_afcs.tgtAcc, vHat)
            let aNormVec = g_afcs.tgtAcc - vHat * rawATang
            let aTang = clamp(rawATang, -18.0, 18.0)
            let aNormMag = length(aNormVec)
            let accT = min(lt, 1.5)
            let arcDist = max(0.0, vMag * lt + 0.25 * 0.5 * aTang * accT * accT)
            let omega = clamp(aNormMag / vMag, 0.0, 0.75)
            let phi = clamp(omega * min(lt, 3.0) * 0.55, 0.0, 1.10)
            if phi > 0.01 && aNormMag > 0.5
              let chordFwd = (sin(phi) / phi) * arcDist
              let chordSide = ((1.0 - cos(phi)) / phi) * (vMag * lt)
              disp = vHat * chordFwd + (aNormVec / aNormMag) * chordSide
            else
              disp = vHat * arcDist
          else
            let accT = min(lt, 2.0)
            disp = g_afcs.emaVel * lt + g_afcs.tgtAcc * (0.30 * 0.5 * accT * accT)
          let predAirY = max(basePartWorld.y - max(30.0, lt * 60.0), basePartWorld.y + disp.y)
          truePredWorld = float3(basePartWorld.x + disp.x, predAirY, basePartWorld.z + disp.z)
          aimWorld = truePredWorld - float3(hVel.x * lt, hVel.y * lt, hVel.z * lt)

    if solOk
      leadDistM = length(float3(truePredWorld.x - basePartWorld.x, 0.0, truePredWorld.z - basePartWorld.z))
      g_afcs.lastLeadDistM = leadDistM
      g_afcs.lastAimWorld = aimWorld
      g_afcs.lastTruePredWorld = truePredWorld
      g_afcs.lastLeadOff = truePredWorld - afcs_unit_center_world(tUnit, isAirTarget)
      g_afcs.lastHorizR = horizR
      g_afcs.lastTof = tof
      g_afcs.lastThetaRad = theta
      g_afcs.lastApexRelM = apexRelM
      g_afcs.lastImpactDeg = impactDeg
      g_afcs.prevSolvedTheta = theta
      g_afcs.lastShellCfg = cfg
      g_afcs.aimWorldValid = true
      let losAng = atan2(dy, max(1.0, horizR))
      let deltaTh = max(0.0, theta - losAng)
      if g_afcs.lastTableTheta < -50.0 || abs(deltaTh - g_afcs.lastTableTheta) > 0.002
        g_afcs.lastTableTheta = deltaTh
        g_afcs.lastTableDist = afcs_sim_level_range(deltaTh, cfg)
      tableDist = g_afcs.lastTableDist
      afcs__tableDist = tableDist
      afcs__tof = tof
      afcs__thetaDeg = theta * AFCS_RAD_TO_DEG

      let dxF = aimWorld.x - muzzlePos.x
      let dzF = aimWorld.z - muzzlePos.z
      let hrF = max(0.1, sqrt(dxF * dxF + dzF * dzF))
      let baseUx = dxF / hrF
      let baseUz = dzF / hrF
      let biasRad = calYawBiasDeg * AFCS_DEG_TO_RAD
      let cb = cos(biasRad)
      let sb = sin(biasRad)
      let ux = baseUx * cb - baseUz * sb
      let uz = baseUx * sb + baseUz * cb
      let calAimWorld = float3(muzzlePos.x + ux * hrF, aimWorld.y, muzzlePos.z + uz * hrF)

      let aimStaleSq = isAirTarget ? 100.0 : 6.25
      let arcGeomStale = length_sq(muzzlePos - g_afcs.arcEvalMuzzle) > 2.25 || length_sq(calAimWorld - g_afcs.arcEvalAim) > aimStaleSq || abs(theta - g_afcs.arcEvalTheta) > 0.015
      if g_afcs.arcEvalEid != afcs__targetEid || g_afcs.arcEvalGen != afcs__lockGen || g_afcs.arcEvalCmdSeq != afcs__cmdSeq || arcGeomStale || now < g_afcs.lastArcCheckAt || (now - g_afcs.lastArcCheckAt) >= 0.20
        g_afcs.lastArcCheckAt = now
        var st = AFCS_ARC_UNKNOWN
        var bDist = 0.0
        var mClr = -1.0
        afcs_check_arc_clearance(hero, muzzlePos, calAimWorld, theta, cfg, st, bDist, mClr)
        if !isAirTarget && !g_afcs.useHighArc && (st == AFCS_ARC_BLOCKED_TERRAIN || st == AFCS_ARC_BLOCKED_STRUCT) && (afcs__isLob || cfg.speed < 580.0)
          var hiTh = 0.0
          var hiTof = 0.0
          var hiApex = 0.0
          var hiImp = 0.0
          if afcs_solve_elevation_high_arc(horizR * calRangeMult, dy, cfg, hiTh, hiTof, hiApex, hiImp)
            var hiSt = AFCS_ARC_UNKNOWN
            var hiBd = 0.0
            var hiMc = -1.0
            afcs_check_arc_clearance(hero, muzzlePos, calAimWorld, hiTh, cfg, hiSt, hiBd, hiMc)
            if hiSt == AFCS_ARC_CLEAR || hiSt == AFCS_ARC_NEAR
              g_afcs.useHighArc = true
              theta = hiTh
              tof = hiTof
              apexRelM = hiApex
              impactDeg = hiImp
              st = hiSt
              bDist = hiBd
              mClr = hiMc
              g_afcs.lastThetaRad = theta
              g_afcs.lastTof = tof
              g_afcs.lastApexRelM = apexRelM
              g_afcs.lastImpactDeg = impactDeg
              g_afcs.lastTableTheta = -99.0
              afcs__tof = tof
              afcs__thetaDeg = theta * AFCS_RAD_TO_DEG
        elif g_afcs.useHighArc && (st == AFCS_ARC_BLOCKED_TERRAIN || st == AFCS_ARC_BLOCKED_STRUCT)
          var loTh = 0.0
          var loTof = 0.0
          var loApex = 0.0
          var loImp = 0.0
          if afcs_solve_elevation(horizR * calRangeMult, dy, cfg, -10.0, loTh, loTof, loApex, loImp)
            var loSt = AFCS_ARC_UNKNOWN
            var loBd = 0.0
            var loMc = -1.0
            afcs_check_arc_clearance(hero, muzzlePos, calAimWorld, loTh, cfg, loSt, loBd, loMc)
            if loSt == AFCS_ARC_CLEAR || loSt == AFCS_ARC_NEAR
              g_afcs.useHighArc = false
              theta = loTh
              tof = loTof
              apexRelM = loApex
              impactDeg = loImp
              st = loSt
              bDist = loBd
              mClr = loMc
              g_afcs.lastThetaRad = theta
              g_afcs.lastTof = tof
              g_afcs.lastApexRelM = apexRelM
              g_afcs.lastImpactDeg = impactDeg
              g_afcs.lastTableTheta = -99.0
              afcs__tof = tof
              afcs__thetaDeg = theta * AFCS_RAD_TO_DEG
        afcs__arcStatus = st
        afcs__arcBlockDist = bDist
        afcs__arcMinClear = mClr
        g_afcs.arcEvalEid = afcs__targetEid
        g_afcs.arcEvalGen = afcs__lockGen
        g_afcs.arcEvalCmdSeq = afcs__cmdSeq
        g_afcs.arcEvalMuzzle = muzzlePos
        g_afcs.arcEvalAim = calAimWorld
        g_afcs.arcEvalTheta = theta

      // Stream live artillery parabolic profile + real terrain cross-section + exact RK2 flying shells (~2.2Hz)
      if now < g_afcs.lastTrajEmitAt || (now - g_afcs.lastTrajEmitAt) >= 0.45
        g_afcs.lastTrajEmitAt = now
        afcs_emit_artillery_profile(muzzlePos, truePredWorld, theta, tof, apexRelM, impactDeg, afcs__arcStatus, afcs__arcBlockDist, cfg, now, afcs__targetEid, afcs__lockGen)

      let launchDir = normalize(float3(cos(theta) * ux, sin(theta), cos(theta) * uz))
      let gunErrDeg = acos(clamp(dot(barrelFwd, launchDir), -1.0, 1.0)) * AFCS_RAD_TO_DEG
      afcs__gunErrDeg = gunErrDeg

      if effAimActive
        let wishAx = atan2(-launchDir.z, launchDir.x)
        let wishAy = clamp(asin(clamp(launchDir.y, -0.999, 0.999)), -0.42, 1.52)
        let barAx = atan2(-barrelFwd.z, barrelFwd.x)
        let barAy = asin(clamp(barrelFwd.y, -0.999, 0.999))
        let dt = clamp(act.dt, 0.005, 0.05)

        if g_afcs.hasPrevWish
          let rawWx = clamp(afcs_wrap_rad(wishAx - g_afcs.prevWishAx) / dt, -2.0, 2.0)
          let rawWy = clamp((wishAy - g_afcs.prevWishAy) / dt, -1.6, 1.6)
          g_afcs.wishAxRate = g_afcs.wishAxRate * 0.65 + rawWx * 0.35
          g_afcs.wishAyRate = g_afcs.wishAyRate * 0.65 + rawWy * 0.35
        else
          g_afcs.wishAxRate = 0.0
          g_afcs.wishAyRate = 0.0
        g_afcs.prevWishAx = wishAx
        g_afcs.prevWishAy = wishAy
        g_afcs.hasPrevWish = true

        if afcs__navActive
          g_afcs.yawStallTimer = 0.0
          g_afcs.hasPrevBarAx = false
          g_afcs.hasPrevRelBarYaw = false
          afcs__hullTurnErrRad = 0.0
        else
          let hullAx = atan2(-hero.unitTm[0].z, hero.unitTm[0].x)
          let relBarYaw = afcs_wrap_rad(barAx - hullAx)
          let azErrRad = afcs_wrap_rad(wishAx - barAx)
          let barMoved = g_afcs.hasPrevRelBarYaw ? abs(afcs_wrap_rad(relBarYaw - g_afcs.prevRelBarYaw)) : 1.0
          g_afcs.prevRelBarYaw = relBarYaw
          g_afcs.hasPrevRelBarYaw = true
          if abs(azErrRad) > 0.08 && barMoved < 0.10 * dt
            g_afcs.yawStallTimer = min(2.0, g_afcs.yawStallTimer + dt)
          else
            g_afcs.yawStallTimer = max(0.0, g_afcs.yawStallTimer - dt * 2.5)
          afcs__hullTurnErrRad = (g_afcs.yawStallTimer >= 0.30 && abs(azErrRad) > 0.045) ? azErrRad : 0.0

        var ffAx = 0.0
        var ffAy = 0.0
        if isAirTarget
          if gunErrDeg < 14.0
            let errAx = afcs_wrap_rad(wishAx - barAx)
            let errAy = wishAy - barAy
            g_afcs.trimAx = clamp(g_afcs.trimAx * 0.96 + errAx * dt * 0.65, -0.08, 0.08)
            g_afcs.trimAy = clamp(g_afcs.trimAy * 0.96 + errAy * dt * 0.65, -0.08, 0.08)
          else
            g_afcs.trimAx *= 0.85
            g_afcs.trimAy *= 0.85
          ffAx = clamp(g_afcs.wishAxRate * 0.045, -0.06, 0.06)
          ffAy = clamp(g_afcs.wishAyRate * 0.045, -0.05, 0.05)
        elif gunErrDeg < 14.0
          let errAx = afcs_wrap_rad(wishAx - barAx)
          let errAy = wishAy - barAy
          let trimGain = gunErrDeg < 0.25 ? 0.85 : (gunErrDeg < 3.0 ? 2.2 : 1.6)
          g_afcs.trimAx = clamp(g_afcs.trimAx + errAx * dt * trimGain, -0.22, 0.22)
          g_afcs.trimAy = clamp(g_afcs.trimAy + errAy * dt * trimGain, -0.35, 0.35)
        else
          g_afcs.trimAx *= 0.90
          g_afcs.trimAy *= 0.90

        let goalAx = afcs_wrap_rad(wishAx + g_afcs.trimAx + ffAx)
        let goalAy = clamp(wishAy + g_afcs.trimAy + ffAy, -0.45, 1.52)

        let curAng = g_afcs.hasCmdAngles ? g_afcs.lastCmdAngles : get_turret_aim_angles()
        let maxStep = (isAirTarget ? 6.0 : 3.2) * dt
        let pitchMult = isAirTarget ? 0.90 : 0.75
        let stepAx = clamp(afcs_wrap_rad(goalAx - curAng.x), -maxStep, maxStep)
        let stepAy = clamp(goalAy - curAng.y, -maxStep * pitchMult, maxStep * pitchMult)
        let cmdAng = float2(afcs_wrap_rad(curAng.x + stepAx), clamp(curAng.y + stepAy, -0.45, 1.52))

        set_turret_aim_angles(cmdAng)
        g_afcs.lastCmdAngles = cmdAng
        g_afcs.hasCmdAngles = true

        let arcFresh = (g_afcs.arcEvalEid == afcs__targetEid && g_afcs.arcEvalGen == afcs__lockGen && g_afcs.arcEvalCmdSeq == afcs__cmdSeq)
        let partReady = (afcs__partIndex >= 0 || afcs__partUseLocal || g_afcs.autoPartGen == afcs__lockGen)
        let isAutoCannon = wSnap.caliber <= 0.045
        let isHeavyLob = cfg.caliber >= 0.20 || cfg.isRocket
        let elevErrDeg = abs(wishAy - barAy) * AFCS_RAD_TO_DEG
        let azErrDeg = abs(afcs_wrap_rad(wishAx - barAx)) * AFCS_RAD_TO_DEG
        let elevTol = isAirTarget ? clamp(atan2(isAutoCannon ? 7.5 : 5.0, max(120.0, horizR)) * AFCS_RAD_TO_DEG, 0.30, isAutoCannon ? 0.95 : 0.65) : (isHeavyLob ? clamp(atan2(2.2, max(80.0, horizR)) * AFCS_RAD_TO_DEG, 0.18, 0.50) : clamp(atan2(1.2, max(80.0, horizR)) * AFCS_RAD_TO_DEG, 0.08, isAutoCannon ? 0.42 : 0.28))
        let azTol = isAirTarget ? clamp(atan2(9.0, max(120.0, horizR)) * AFCS_RAD_TO_DEG, 0.35, isAutoCannon ? 1.10 : 0.75) : (isHeavyLob ? clamp(atan2(2.8, max(80.0, horizR)) * AFCS_RAD_TO_DEG, 0.25, 0.65) : clamp(atan2(1.8, max(80.0, horizR)) * AFCS_RAD_TO_DEG, 0.12, isAutoCannon ? 0.55 : 0.36))
        let nearHold = isAirTarget ? 0.12 : 0.40
        let strictAligned = elevErrDeg <= elevTol && azErrDeg <= azTol && gunErrDeg <= max(elevTol, azTol) * 1.15
        let nearAligned = elevErrDeg <= max(elevTol * 2.4, 0.30) && azErrDeg <= max(azTol * 2.4, 0.40) && gunErrDeg <= max(elevTol * 2.5, 0.45)
        if nearAligned
          if g_afcs.nearAlignSince < 0.0 || now < g_afcs.nearAlignSince
            g_afcs.nearAlignSince = now
        else
          g_afcs.nearAlignSince = -10.0
        let aimAligned = strictAligned || (nearAligned && g_afcs.nearAlignSince >= 0.0 && now >= g_afcs.nearAlignSince && (now - g_afcs.nearAlignSince) >= nearHold)
        let minPulseGap = 0.05
        let wantBurst = (afcs__fireMode == AFCS_FIRE_BURST && afcs__salvoRemain > 0) || (afcs__fireMode == AFCS_FIRE_CONTINUOUS)

        // Single-flight firing state machine: EITHER supervise active request OR launch a new one (NEVER both on same frame!)
        if g_afcs.fireReqActive
          let reqAge = now - g_afcs.fireReqTime
          let sameCtx = (g_afcs.fireReqTargetEid == afcs__targetEid && g_afcs.fireReqLockGen == afcs__lockGen && g_afcs.fireReqWeaponMode == afcs__weaponMode && g_afcs.fireReqTrig == wSnap.trigGroup)
          let ammoDroppedNow = (g_afcs.fireReqAmmoBefore > 0 && wSnap.ammoCount < g_afcs.fireReqAmmoBefore)
          if !sameCtx || !wantBurst || reqAge < 0.0
            g_afcs.fireReqActive = false
          elif ammoDroppedNow
            g_afcs.lastTrackedAmmo = wSnap.ammoCount
            afcs_record_shot(now, afcs__targetEid, muzzlePos, afcs__firedCount, afcs__salvoRemain)
          elif reqAge >= 0.75
            g_afcs.fireReqActive = false
            g_afcs.fireReqTimeouts++
            if afcs__fireMode == AFCS_FIRE_BURST && g_afcs.fireReqTimeouts >= 2
              afcs__salvoRemain = 0
            elif afcs__fireMode == AFCS_FIRE_CONTINUOUS && g_afcs.fireReqTimeouts >= 4
              g_afcs.fireReqTimeouts = 0
          elif reqAge >= 0.22 && !g_afcs.fireReqFallbackSent
            g_afcs.fireReqFallbackSent = true
            // Fresh pre-fire clearance re-check before ECS fallback!
            var stFb = afcs__arcStatus
            var bdFb = afcs__arcBlockDist
            var mcFb = afcs__arcMinClear
            afcs_check_arc_clearance(hero, muzzlePos, calAimWorld, theta, cfg, stFb, bdFb, mcFb)
            afcs__arcStatus = stFb
            afcs__arcBlockDist = bdFb
            afcs__arcMinClear = mcFb
            g_afcs.lastArcCheckAt = now
            let fbClear = (stFb == AFCS_ARC_CLEAR || stFb == AFCS_ARC_NEAR)
            if fbClear && partReady && wSnap.gunReady && aimAligned
              query(hero.eid) <| $ [es] (var unit__ref : UnitRef&)
                if unit__ref.unit != null
                  unit_single_shot(unit__ref.unit, g_afcs.fireReqTrig)
        else
          var arcClear = arcFresh && (afcs__arcStatus == AFCS_ARC_CLEAR || afcs__arcStatus == AFCS_ARC_NEAR)
          if wantBurst && arcClear && partReady && wSnap.gunReady && aimAligned && (now < g_afcs.lastShotPulseAt || (now - g_afcs.lastShotPulseAt) >= minPulseGap)
            // Fresh pre-fire safety check right before firing if cache > 40ms old!
            if now < g_afcs.lastArcCheckAt || (now - g_afcs.lastArcCheckAt) >= 0.04
              var stPre = AFCS_ARC_UNKNOWN
              var bdPre = 0.0
              var mcPre = -1.0
              afcs_check_arc_clearance(hero, muzzlePos, calAimWorld, theta, cfg, stPre, bdPre, mcPre)
              afcs__arcStatus = stPre
              afcs__arcBlockDist = bdPre
              afcs__arcMinClear = mcPre
              g_afcs.lastArcCheckAt = now
              g_afcs.arcEvalMuzzle = muzzlePos
              g_afcs.arcEvalAim = calAimWorld
              g_afcs.arcEvalTheta = theta
              arcClear = (stPre == AFCS_ARC_CLEAR || stPre == AFCS_ARC_NEAR)
            if arcClear
              let fireViaEcs = afcs__mmapOpen || (wSnap.trigGroup != int(WeaponTriggerGroups.TRIGGER_GROUP_PRIMARY))
              g_afcs.lastShotPulseAt = now
              g_afcs.fireReqActive = true
              g_afcs.fireReqTime = now
              g_afcs.fireReqFallbackSent = fireViaEcs
              g_afcs.fireReqAmmoBefore = wSnap.ammoCount
              g_afcs.fireReqTrig = wSnap.trigGroup
              g_afcs.fireReqTargetEid = afcs__targetEid
              g_afcs.fireReqLockGen = afcs__lockGen
              g_afcs.fireReqWeaponMode = afcs__weaponMode
              g_afcs.fireReqId++
              if fireViaEcs
                query(hero.eid) <| $ [es] (var unit__ref : UnitRef&)
                  if unit__ref.unit != null
                    unit_single_shot(unit__ref.unit, wSnap.trigGroup)
              using() <| $(var fpBlk : DataBlock)
                add(fpBlk, "firedCount", afcs__firedCount)
                add(fpBlk, "trigGroup", wSnap.trigGroup)
                add(fpBlk, "errDeg", gunErrDeg)
                add(fpBlk, "targetEid", afcs__targetEid)
                add(fpBlk, "lockGen", afcs__lockGen)
                add(fpBlk, "cmdSeq", afcs__cmdSeq)
                add(fpBlk, "fireMode", afcs__fireMode)
                add(fpBlk, "fireReqId", g_afcs.fireReqId)
                add(fpBlk, "weaponMode", afcs__weaponMode)
                add(fpBlk, "alreadyFiredEcs", fireViaEcs)
                hud_notify_script("wtoffline_afcs_fire_pulse", fpBlk)
    else
      afcs__arcStatus = AFCS_ARC_OUT_OF_RANGE
      afcs__gunErrDeg = 99.0
      afcs__hullTurnErrRad = 0.0
      afcs__tableDist = 0.0
      afcs__tof = 0.0
      afcs__thetaDeg = 0.0
      afcs__arcBlockDist = 0.0
      afcs__arcMinClear = -1.0
      g_afcs.fireReqActive = false
      g_afcs.aimWorldValid = false
      g_afcs.lastLeadOff = float3(0.0, 0.0, 0.0)
      g_afcs.nearAlignSince = -10.0
      g_afcs.yawStallTimer = 0.0
      g_afcs.hasPrevBarAx = false
      g_afcs.hasPrevRelBarYaw = false
      if now < g_afcs.lastTrajEmitAt || (now - g_afcs.lastTrajEmitAt) >= 0.45
        g_afcs.lastTrajEmitAt = now
        afcs_emit_shells_only_or_clear(now, afcs__targetEid, afcs__lockGen)
  else
    afcs__arcStatus = AFCS_ARC_UNKNOWN
    afcs__gunErrDeg = 99.0
    afcs__hullTurnErrRad = 0.0
    afcs__tableDist = 0.0
    afcs__tof = 0.0
    afcs__thetaDeg = 0.0
    afcs__arcBlockDist = 0.0
    afcs__arcMinClear = -1.0
    g_afcs.fireReqActive = false
    g_afcs.aimWorldValid = false
    g_afcs.lastLeadOff = float3(0.0, 0.0, 0.0)
    g_afcs.nearAlignSince = -10.0
    g_afcs.yawStallTimer = 0.0
    g_afcs.hasPrevBarAx = false
    g_afcs.hasPrevRelBarYaw = false
    if now < g_afcs.lastTrajEmitAt || (now - g_afcs.lastTrajEmitAt) >= 0.45
      g_afcs.lastTrajEmitAt = now
      afcs_emit_shells_only_or_clear(now, afcs__targetEid, afcs__lockGen)

  // Budgeted Round-Robin Real-Time Enemy Attackability Scanner (runs even when no target locked!)
  afcs_live_scan_tick(hero, hasGun ? wSnap.muzzle : (hero.pos + float3(0.0, 2.2, 0.0)), cfg, afcs__liveScanEnabled, hasGun, now)

  // Count currently flying shells & nearest ETA (unified 0.8s expiry with parabola monitor!)
  var flyingCnt = 0
  var minEta = 999.0
  for si in range(AFCS_SHOT_RING_CAP)
    if !g_shots[si].active
      continue
    let elap = now - g_shots[si].fireTime
    let totT = max(0.2, g_shots[si].expectedTof)
    if elap >= 0.0 && elap <= totT + 0.8
      flyingCnt++
      let eta = max(0.0, totT - elap)
      if eta < minEta
        minEta = eta

  // 12Hz Telemetry Snapshot
  if now < g_afcs.lastTelEmitAt || (now - g_afcs.lastTelEmitAt) >= 0.08
    g_afcs.lastTelEmitAt = now
    let heroUnitCls = afcs_strip_prefix(get_ecs_string(hero.eid, "unit__className") ?? "")
    let impFresh = g_afcs.lastImpactValid && now >= g_afcs.lastImpactAt && (now - g_afcs.lastImpactAt) < 10.0
    using() <| $(var tb : DataBlock)
      add(tb, "heroUnit", heroUnitCls)
      add(tb, "speed", wSnap.speed)
      add(tb, "caliber", wSnap.caliber)
      add(tb, "mass", wSnap.mass)
      add(tb, "dragCx", wSnap.cx)
      add(tb, "isLauncher", wSnap.isLauncher)
      add(tb, "gunReady", wSnap.gunReady)
      add(tb, "activeTrigGroup", wSnap.trigGroup)
      add(tb, "activeBulletName", activeBName)
      add(tb, "activeBulletType", activeBType)
      add(tb, "hasSecondary", hasSecondary)
      add(tb, "hasSpecial", hasSpecial)
      add(tb, "cmdSeq", afcs__cmdSeq)
      add(tb, "lockGen", afcs__lockGen)
      add(tb, "targetEid", afcs__targetEid)
      add(tb, "aimActive", afcs__aimActive)
      add(tb, "navActive", afcs__navActive)
      add(tb, "solOk", solOk)
      add(tb, "horizR", horizR)
      add(tb, "dy", dy)
      add(tb, "tableDist", afcs__tableDist)
      add(tb, "tof", afcs__tof)
      add(tb, "thetaDeg", afcs__thetaDeg)
      add(tb, "apexRelM", apexRelM)
      add(tb, "impactDeg", impactDeg)
      add(tb, "tgtSpdKmh", tgtSpdKmh)
      add(tb, "leadDistM", leadDistM)
      add(tb, "flyingCnt", flyingCnt)
      add(tb, "minEta", flyingCnt > 0 ? minEta : -1.0)
      add(tb, "salvoRemain", afcs__salvoRemain)
      add(tb, "gunErrDeg", afcs__gunErrDeg)
      add(tb, "arcStatus", afcs__arcStatus)
      add(tb, "arcBlockDist", afcs__arcBlockDist)
      add(tb, "arcMinClear", afcs__arcMinClear)
      add(tb, "firedCount", afcs__firedCount)
      add(tb, "navDistM", afcs__navDistM)
      add(tb, "navStatus", afcs__navStatus)
      add(tb, "aimValid", solOk && g_afcs.aimWorldValid && tUnit != null)
      add(tb, "aimX", g_afcs.lastTruePredWorld.x)
      add(tb, "aimY", g_afcs.lastTruePredWorld.y)
      add(tb, "aimZ", g_afcs.lastTruePredWorld.z)
      add(tb, "leadOffX", (solOk && g_afcs.aimWorldValid && tUnit != null) ? g_afcs.lastLeadOff.x : 0.0)
      add(tb, "leadOffY", (solOk && g_afcs.aimWorldValid && tUnit != null) ? g_afcs.lastLeadOff.y : 0.0)
      add(tb, "leadOffZ", (solOk && g_afcs.aimWorldValid && tUnit != null) ? g_afcs.lastLeadOff.z : 0.0)
      add(tb, "calRangePct", (calRangeMult - 1.0) * 100.0)
      add(tb, "calYawDeg", calYawBiasDeg)
      add(tb, "calSamples", calSamples)
      add(tb, "calHits", calHits)
      add(tb, "impValid", impFresh)
      add(tb, "impX", g_afcs.lastImpactPos.x)
      add(tb, "impY", g_afcs.lastImpactPos.y)
      add(tb, "impZ", g_afcs.lastImpactPos.z)
      add(tb, "impAlongM", g_afcs.lastImpactAlongM)
      add(tb, "impCrossM", g_afcs.lastImpactCrossM)
      add(tb, "impHit", g_afcs.lastImpactHit)
      hud_notify_script("wtoffline_afcs_telemetry", tb)

[es(tag=gameClient, no_order, REQUIRE=controlledHero)]
def wtoffline_afcs_boot_es(act : UpdateStageInfoAct; eid : EntityId)
  if act.dt <= 0.0 || floor(act.curTime * 2.0) == floor((act.curTime - act.dt) * 2.0)
    return
  var exists = false
  var isEnabled = false
  var cmdSeq = 0
  find_query() <| $ [es] (afcs__cmdSeq : int; afcs__enabled : bool)
    exists = true
    isEnabled = afcs__enabled
    cmdSeq = afcs__cmdSeq
    return afcs__cmdSeq >= -1
  if !exists
    createEntity("wtoffline_afcs_state")
  if !exists || !isEnabled || cmdSeq == 0
    using() <| $(var hb : DataBlock)
      add(hb, "ready", true)
      hud_notify_script("wtoffline_afcs_ready", hb)

[es(tag=input)]
def wtoffline_afcs_sensor_lock_input_es(evt : EventOnKeyDown)
  if evt.eventId != int(ShortcutEventId.ID_SENSOR_TARGET_LOCK_TANK) && evt.eventId != int(ShortcutEventId.ID_SENSOR_TARGET_LOCK)
    return
  var isEnabled = false
  var mmapOpen = false
  var curLockedEid = 0
  find_query() <| $ [es] (afcs__enabled : bool; afcs__mmapOpen : bool; afcs__targetEid : int)
    isEnabled = afcs__enabled
    mmapOpen = afcs__mmapOpen
    curLockedEid = afcs__targetEid
    return true
  if !isEnabled || mmapOpen
    return
  let now = float(get_app().usefulTotalTime)
  if now >= g_afcs.lastSightLockAt && (now - g_afcs.lastSightLockAt) < 0.18
    return
  let player = player_get_local()
  let hero = player != null ? getControlledUnit(*player) : null
  if hero == null || !hero.isAlive || hero.isDelayed || hero.isLoading || as_gm(hero) == null
    return
  let fcm = get_flight_control_mode()
  if fcm == null || fcm.cameraControl.isKillerCamera
    return
  let cam = fcm.cameraControl.cur
  if cam == null
    return
  let isSightCam = (cam.camtype == FlightCameraType.FLIGHT_CAMERA_TYPE_TURRET_VIRTUAL_FPS || cam.camtype == FlightCameraType.FLIGHT_CAMERA_TYPE_COMMANDER_VIEW)
  if !isSightCam
    return
  let camPos = get_camera_orig_pos()
  let rawDir = get_camera_orig_dir()
  if !afcs_finite3(camPos) || !afcs_finite3(rawDir) || length_sq(rawDir) < 0.01
    return
  let camDir = normalize(rawDir)
  let halfFovRad = atan(1.0 / max(0.3, cam.viewData.fov))
  let maxConeRad = clamp(halfFovRad * 0.55, 0.035, 0.22)
  let myArmy = int(hero.army)
  let heroEid = hero.eid
  var bestEid = 0
  var bestScore = 999.0
  var bestIsAir = false
  var bestDist = 0.0
  var bestName = ""
  query() <| $ [es] (eid : EntityId; unit__ref : UnitRef)
    let u = unit__ref.unit
    if u == null || u.eid == heroEid || !u.isAlive || u.isDelayed
      return
    let uArmy = int(u.army)
    if uArmy == myArmy || (uArmy != 1 && uArmy != 2)
      return
    let isGround = u.isTank || (as_gm(u) != null && u.weap != null)
    let isAir = !isGround && (u.isHelicopter || u.isFlightModelWrap)
    if !isGround && !isAir
      return
    let uCenter = afcs_unit_center_world(u, isAir)
    if !afcs_finite3(uCenter)
      return
    let toU = uCenter - camPos
    let dist = length(toU)
    if dist < 5.0 || dist > 12000.0
      return
    let ang = acos(clamp(dot(camDir, toU / dist), -1.0, 1.0))
    if ang > maxConeRad
      return
    let score = isAir ? (ang * 0.85) : ang
    if score < bestScore
      bestScore = score
      bestEid = int(uint(u.eid))
      bestIsAir = isAir
      bestDist = dist
      bestName = "{u.fullName}"
  if bestEid == 0
    if curLockedEid != 0
      g_afcs.lastSightLockAt = now
      using() <| $(var sb : DataBlock)
        add(sb, "action", "unlock")
        hud_notify_script("wtoffline_afcs_sight_lock", sb)
    return
  if bestEid == curLockedEid
    g_afcs.lastSightLockAt = now
    using() <| $(var sb : DataBlock)
      add(sb, "action", "unlock")
      hud_notify_script("wtoffline_afcs_sight_lock", sb)
    return
  g_afcs.lastSightLockAt = now
  using() <| $(var sb : DataBlock)
    add(sb, "action", "lock")
    add(sb, "eid", bestEid)
    add(sb, "name", bestName)
    add(sb, "isAir", bestIsAir)
    add(sb, "dist", bestDist)
    hud_notify_script("wtoffline_afcs_sight_lock", sb)
