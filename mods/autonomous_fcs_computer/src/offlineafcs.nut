from "math" import fabs, floor
from "string" import format
from "daRg" import get_mouse_cursor_pos, set_kb_focus
from "dagor.time" import get_time_msec
from "eventbus" import eventbus_send
from "%globalScripts/clientState/initialState.nut" import disableNetwork
from "%appGlobals/tacticalMapScreenState.nut" import tacticalMapBox
from "%appGlobals/respawn/respawnScreenState.nut" import respawnMapBox
from "%rGui/globalState.nut" import isInFlight
from "%rGui/hudState.nut" import isInKillerCamera, isPlayingReplay, isUnitAlive, unitType
from "%rGui/respawnWndState.nut" import isInRespawnWnd
from "%rGui/style/screenState.nut" import isInVr
from "%rGui/utils/cacheDasScriptForView.nut" import getDasScriptByPath
from "%rGui/globals/ui_library.nut" import *
import "%rGui/globals/extWatched.nut" as extWatched

// =========================================================================
// AEGIS AFCS v3.1 · Minimal Draggable Front-end
//   Graphite glass panels, zero tutorial clutter, every panel draggable
//   in both 3D HUD and M-map.
//   Heavy visuals live in per-frame daScript canvases:
//     offlineafcs_canvas.das  - world & M-map symbology
//     offlineafcs_model3d.das - live real-polygon 3D CAD hologram
//     offlineafcs_traj.das    - animated ballistic profile
// =========================================================================

let hudState = extWatched("offlineAfcsHud", {
  modLoaded = false
  enabled = true
  active = false
  showInspector = true
  showParabola = true
  hudMinimized = true
  panel = null
})

let canvasState = extWatched("offlineAfcsCanvas", {
  modLoaded = false
  enabled = true
  active = false
  mapSpot = true
  worldEsp = true
  threatAlert = true
  threatCnt = 0
  threatEids = []
  hoverEid = 0
  aimState = 0
  liveScan = false
  mmapOpen = false
  scanCnt = 0
  scanEids = []
  scanStates = []
  lockedEid = 0
  aimActive = false
  navActive = false
  fireMode = 0
  showAir = true
  arcStatus = 0
  aimValid = false
  aimX = 0.0
  aimY = 0.0
  aimZ = 0.0
  leadOffX = 0.0
  leadOffY = 0.0
  leadOffZ = 0.0
  gunErrDeg = 99.0
  tableDist = 0.0
  tof = 0.0
  tgtSpdKmh = 0.0
  hasBest = false
  bestX = 0.0
  bestZ = 0.0
  navGoalX = 0.0
  navGoalZ = 0.0
  impValid = false
  impX = 0.0
  impY = 0.0
  impZ = 0.0
  impAlongM = 0.0
  impCrossM = 0.0
  impHit = false
  flySeq = 0
  flyCnt = 0
  flyShells = []
  mapValid = false
  mapOx = 0.0
  mapOz = 0.0
  mapHx = 1.0
  mapHz = 0.0
  mapVx = 0.0
  mapVz = 1.0
})

let zoneState = extWatched("offlineAfcsZone", {
  valid = false
  originX = 0.0
  originZ = 0.0
  spanM = 700.0
  clearCount = 0
  hasBest = false
  bestX = 0.0
  bestZ = 0.0
  zoneStr = ""
  zoneSeq = 0
  navActive = false
  navGoalX = 0.0
  navGoalZ = 0.0
  navPoints = []
  navSeq = 0
  mapValid = false
  mapOx = 0.0
  mapOz = 0.0
  mapHx = 1.0
  mapHz = 0.0
  mapVx = 0.0
  mapVz = 1.0
})

let model3dState = extWatched("offlineAfcsModel3d", {
  valid = false
  eid = 0
  name = ""
  losYawDeg = 90.0
  bbMin = [-3.2, 0.0, -1.7]
  bbMax = [3.2, 2.7, 1.7]
  parts = []
  selectedIdx = -1
  selectedLabel = "智能弱点"
  prefPartKind = "auto"
  partUseLocal = false
  partLocal = [0.0, 1.4, 0.0]
  viewAutoLos = true
  viewYawDeg = 90.0
  viewPitchDeg = 20.0
  xrayMode = true
  seq = 0
})

let trajState = extWatched("offlineAfcsTraj", {
  valid = false
  horizR = 0.0
  startY = 0.0
  tgtY = 0.0
  apexY = 0.0
  apexRelM = 0.0
  tof = 0.0
  thetaDeg = 0.0
  impactDeg = 0.0
  arcStatus = 0
  blockFrac = 0.0
  terrY = []
  hardY = []
  paraY = []
  shells = []
  seq = 0
  shellSeq = 0
})

let isTankInBattle = Computed(@() disableNetwork
  && (canvasState.get()?.modLoaded ?? false)
  && isInFlight.get()
  && isUnitAlive.get()
  && !isInKillerCamera.get()
  && !isPlayingReplay.get()
  && unitType.get() == "tank")

let isTankLive = Computed(@() isTankInBattle.get() && !isInRespawnWnd.get())

let hudOn = Computed(@() (hudState.get()?.enabled ?? false) && (hudState.get()?.active ?? false))
let isMmapOpenW = Computed(@() canvasState.get()?.mmapOpen ?? false)
let enabledW = Computed(@() hudState.get()?.enabled ?? true)
let showInspectorW = Computed(@() hudState.get()?.showInspector ?? true)
let showParabolaW = Computed(@() hudState.get()?.showParabola ?? true)

function clampV(v, lo, hi) { return v < lo ? lo : (v > hi ? hi : v) }

// =========================================================================
// Design tokens (premultiplied RGBA for daRg)
// =========================================================================
function pcol(r, g, b, a = 255) {
  let k = a / 255.0
  return Color((r * k + 0.5).tointeger(), (g * k + 0.5).tointeger(), (b * k + 0.5).tointeger(), a)
}

let C_TRANS    = Color(0, 0, 0, 0)
let C_GLASS    = pcol(10, 14, 20, 238)
let C_GLASS_VR = pcol(9, 12, 17, 248)
let C_SCREEN   = pcol(4, 7, 11, 236)
let C_WELL     = pcol(255, 255, 255, 8)
let C_WELL_HI  = pcol(255, 255, 255, 16)
let C_HAIR     = pcol(255, 255, 255, 20)
let C_RIM      = pcol(255, 255, 255, 30)
let C_SHEEN    = pcol(255, 255, 255, 44)

let C_INK1 = Color(238, 243, 248)
let C_INK2 = pcol(190, 200, 214, 240)
let C_INK3 = pcol(128, 141, 160, 230)
let C_INK4 = pcol(92, 104, 122, 210)

let C_CYAN  = Color(92, 216, 255)
let C_MINT  = Color(64, 226, 164)
let C_AMBER = Color(255, 196, 84)
let C_CORAL = Color(255, 100, 108)

let C_CYAN_BG  = pcol(92, 216, 255, 30)
let C_CYAN_BD  = pcol(92, 216, 255, 120)
let C_MINT_BG  = pcol(64, 226, 164, 30)
let C_MINT_BD  = pcol(64, 226, 164, 120)
let C_AMBER_BG = pcol(255, 196, 84, 30)
let C_AMBER_BD = pcol(255, 196, 84, 120)
let C_CORAL_BG = pcol(255, 100, 108, 30)
let C_CORAL_BD = pcol(255, 100, 108, 130)

let F_MICRO = Fonts.very_tiny_text_hud
let F_BODY  = Fonts.tiny_text_hud
let F_NUM   = Fonts.big_text_hud
let F_NUM_M = Fonts.medium_text_hud

let R_PANEL = hdpx(10)
let R_CTRL  = hdpx(6)

let PANEL_W   = hdpxi(264)
let INSP_W    = hdpxi(288)
let PAD_X     = hdpxi(11)
let PAD_Y     = hdpxi(10)
let CONTENT_W = PANEL_W - 2 * PAD_X
let INSP_CW   = INSP_W - 2 * PAD_X
let VIEW3D_H  = hdpxi(196)
let TRAJ_H    = hdpxi(124)
let GAP       = hdpx(7)

function toneInk(t) {
  if (t == "mint") return C_MINT
  if (t == "amber") return C_AMBER
  if (t == "coral") return C_CORAL
  return C_CYAN
}
function toneBg(t) {
  if (t == "mint") return C_MINT_BG
  if (t == "amber") return C_AMBER_BG
  if (t == "coral") return C_CORAL_BG
  return C_CYAN_BG
}
function toneBd(t) {
  if (t == "mint") return C_MINT_BD
  if (t == "amber") return C_AMBER_BD
  if (t == "coral") return C_CORAL_BD
  return C_CYAN_BD
}
function statusCol(t) {
  if (t == "ok") return C_MINT
  if (t == "aim") return C_CYAN
  if (t == "warn") return C_AMBER
  if (t == "bad") return C_CORAL
  return C_INK3
}

let isBlockedArc = @(st) st == 1 || st == 4 || st == 5 || st == 6

function fmtThousands(n) {
  let v = floor(n + 0.5).tointeger()
  let neg = v < 0
  local s = (neg ? -v : v).tostring()
  local out = ""
  while (s.len() > 3) {
    out = $",{s.slice(s.len() - 3)}{out}"
    s = s.slice(0, s.len() - 3)
  }
  return neg ? $"-{s}{out}" : $"{s}{out}"
}

// =========================================================================
// Motion
// =========================================================================
let PANEL_ANIMS = freeze([
  { prop = AnimProp.opacity, from = 0.0, to = 1.0, duration = 0.24, play = true, easing = OutCubic },
  { prop = AnimProp.translate, from = [0, hdpx(10)], to = [0, 0], duration = 0.32, play = true, easing = OutCubic },
  { prop = AnimProp.opacity, from = 1.0, to = 0.0, duration = 0.14, playFadeOut = true, easing = OutCubic }
])
let REVEAL_ANIMS = freeze([
  { prop = AnimProp.opacity, from = 0.0, to = 1.0, duration = 0.20, play = true, easing = OutCubic },
  { prop = AnimProp.translate, from = [0, -hdpx(5)], to = [0, 0], duration = 0.24, play = true, easing = OutCubic },
  { prop = AnimProp.opacity, from = 1.0, to = 0.0, duration = 0.12, playFadeOut = true, easing = OutCubic }
])
let LED_ANIMS = freeze([
  { prop = AnimProp.opacity, from = 1.0, to = 0.28, duration = 1.5, play = true, loop = true, easing = CosineFull }
])
let BOX_TRANS = freeze([
  { prop = AnimProp.fillColor, duration = 0.16, easing = OutCubic },
  { prop = AnimProp.borderColor, duration = 0.16, easing = OutCubic },
  { prop = AnimProp.scale, duration = 0.12, easing = OutCubic }
])
let SLIDE_TRANS = freeze([
  { prop = AnimProp.translate, duration = 0.24, easing = OutCubic }
])
let BAR_TRANS = freeze([
  { prop = AnimProp.scale, duration = 0.20, easing = OutCubic },
  { prop = AnimProp.fillColor, duration = 0.20, easing = OutCubic }
])

let stateCache = {}
function sfOf(key) {
  if (!(key in stateCache))
    stateCache[key] <- Watched(0)
  return stateCache[key]
}

// =========================================================================
// Primitives
// =========================================================================
function mkTxt(txt, col = C_INK1, fnt = F_BODY) {
  return {
    rendObj = ROBJ_TEXT
    text = txt
    color = col
    font = fnt
    fontFx = FFT_SHADOW
    fontFxColor = Color(0, 0, 0, 150)
    fontFxFactor = 6
  }
}

function mkHairV(h) { return { size = [hdpx(1), h], rendObj = ROBJ_SOLID, color = C_HAIR } }
function mkFlex() { return { size = [FLEX, 0] } }

function mkIcon(kind, col, px) {
  let w = hdpx(1.5)
  local cmds = null
  if (kind == "close")
    cmds = [[VECTOR_WIDTH, w], [VECTOR_COLOR, col], [VECTOR_LINE, 24, 24, 76, 76], [VECTOR_LINE, 76, 24, 24, 76]]
  else if (kind == "min")
    cmds = [[VECTOR_WIDTH, w], [VECTOR_COLOR, col], [VECTOR_LINE, 22, 54, 78, 54]]
  else if (kind == "plus")
    cmds = [[VECTOR_WIDTH, w], [VECTOR_COLOR, col], [VECTOR_LINE, 22, 50, 78, 50], [VECTOR_LINE, 50, 22, 50, 78]]
  else if (kind == "grip")
    cmds = [[VECTOR_COLOR, col], [VECTOR_FILL_COLOR, col], [VECTOR_WIDTH, 0],
      [VECTOR_ELLIPSE, 38, 26, 6, 6], [VECTOR_ELLIPSE, 62, 26, 6, 6], [VECTOR_ELLIPSE, 38, 50, 6, 6],
      [VECTOR_ELLIPSE, 62, 50, 6, 6], [VECTOR_ELLIPSE, 38, 74, 6, 6], [VECTOR_ELLIPSE, 62, 74, 6, 6]]
  else if (kind == "gear")
    cmds = [[VECTOR_WIDTH, hdpx(1.4)], [VECTOR_COLOR, col], [VECTOR_FILL_COLOR, C_TRANS],
      [VECTOR_ELLIPSE, 50, 50, 22, 22],
      [VECTOR_LINE, 50, 14, 50, 26], [VECTOR_LINE, 50, 74, 50, 86],
      [VECTOR_LINE, 14, 50, 26, 50], [VECTOR_LINE, 74, 50, 86, 50],
      [VECTOR_LINE, 24.5, 24.5, 33, 33], [VECTOR_LINE, 67, 67, 75.5, 75.5],
      [VECTOR_LINE, 75.5, 24.5, 67, 33], [VECTOR_LINE, 33, 67, 24.5, 75.5]]
  else
    cmds = [[VECTOR_WIDTH, w], [VECTOR_COLOR, col], [VECTOR_LINE, 36, 22, 64, 50], [VECTOR_LINE, 64, 50, 36, 78]]
  return { size = [px, px], rendObj = ROBJ_VECTOR_CANVAS, color = col, fillColor = C_TRANS, commands = cmds }
}

function mkLed(col, size = hdpxi(7)) {
  return {
    size = [size, size]
    children = [
      { size = [size, size], rendObj = ROBJ_BOX, borderRadius = size / 2.0, fillColor = col, transform = {}, animations = LED_ANIMS },
      { size = [size, size], rendObj = ROBJ_BOX, borderRadius = size / 2.0, fillColor = C_TRANS, borderColor = col, borderWidth = hdpx(1) }
    ]
  }
}

function mkIconBtn(key, kind, onClick, active = false) {
  let sf = sfOf(key)
  return @() {
    watch = sf
    key = key
    size = [hdpxi(20), hdpxi(20)]
    behavior = Behaviors.Button
    onElemState = @(s) sf.set(s)
    onClick = onClick
    stopMouse = true
    skipDirPadNav = true
    halign = ALIGN_CENTER
    valign = ALIGN_CENTER
    rendObj = ROBJ_BOX
    borderRadius = hdpx(5)
    fillColor = active ? C_CYAN_BG : ((sf.get() & S_HOVER) ? C_WELL_HI : C_TRANS)
    borderColor = active ? C_CYAN_BD : ((sf.get() & S_HOVER) ? C_RIM : C_TRANS)
    borderWidth = hdpx(1)
    transform = { scale = (sf.get() & S_ACTIVE) ? [0.92, 0.92] : [1.0, 1.0] }
    transitions = BOX_TRANS
    children = mkIcon(kind, active ? C_CYAN : ((sf.get() & S_HOVER) ? C_INK1 : C_INK3), hdpxi(12))
  }
}

function mkBtn(key, label, onClick, opts = {}) {
  let sf = sfOf(key)
  let tone = opts?.tone ?? "cyan"
  let active = opts?.active ?? false
  let fnt = opts?.font ?? F_MICRO
  return @() {
    watch = sf
    key = key
    size = opts?.size ?? SIZE_TO_CONTENT
    padding = opts?.pad ?? [hdpx(4), hdpx(8)]
    behavior = Behaviors.Button
    onElemState = @(s) sf.set(s)
    onClick = onClick
    stopMouse = true
    skipDirPadNav = true
    halign = ALIGN_CENTER
    valign = ALIGN_CENTER
    rendObj = ROBJ_BOX
    borderRadius = R_CTRL
    fillColor = active ? toneBg(tone) : ((sf.get() & S_HOVER) ? C_WELL_HI : C_WELL)
    borderColor = active ? toneBd(tone) : ((sf.get() & S_HOVER) ? toneBd(tone) : C_HAIR)
    borderWidth = hdpx(1)
    transform = { scale = (sf.get() & S_ACTIVE) ? [0.96, 0.96] : [1.0, 1.0] }
    transitions = BOX_TRANS
    children = mkTxt(label, active ? toneInk(tone) : ((sf.get() & S_HOVER) ? C_INK1 : C_INK2), fnt)
  }
}

function mkSegItem(key, label, isSel, onClick, segW, tone) {
  let sf = sfOf(key)
  return @() {
    watch = sf
    key = key
    size = [segW, FLEX]
    behavior = Behaviors.Button
    onElemState = @(s) sf.set(s)
    onClick = onClick
    stopMouse = true
    skipDirPadNav = true
    halign = ALIGN_CENTER
    valign = ALIGN_CENTER
    transform = { scale = (sf.get() & S_ACTIVE) ? [0.95, 0.95] : [1.0, 1.0] }
    transitions = BOX_TRANS
    children = mkTxt(label, isSel ? toneInk(tone) : ((sf.get() & S_HOVER) ? C_INK1 : C_INK3), F_MICRO)
  }
}

function mkSegmented(key, items, selIdx, widthPx, tone = "cyan", heightPx = hdpxi(24)) {
  let n = items.len()
  let pad = hdpxi(2)
  let segW = (widthPx - 2 * pad) / n
  let row = []
  for (local i = 0; i < n; i++)
    row.append(mkSegItem($"{key}_{i}", items[i].label, i == selIdx, items[i].onClick, segW, tone))
  return {
    size = [widthPx, heightPx]
    rendObj = ROBJ_BOX
    borderRadius = R_CTRL
    fillColor = C_WELL
    borderColor = C_HAIR
    borderWidth = hdpx(1)
    padding = pad
    children = [
      selIdx >= 0 ? {
        key = $"{key}_pill"
        size = [segW, FLEX]
        rendObj = ROBJ_BOX
        borderRadius = hdpx(4)
        fillColor = toneBg(tone)
        borderColor = toneBd(tone)
        borderWidth = hdpx(1)
        transform = { translate = [segW * selIdx, 0] }
        transitions = SLIDE_TRANS
      } : null,
      { size = FLEX, flow = FLOW_HORIZONTAL, children = row }
    ]
  }
}

function mkSwitch(key, label, isOn, onClick, tone = "cyan", widthPx = null) {
  let sf = sfOf(key)
  let trackW = hdpxi(24)
  let trackH = hdpxi(13)
  let knob = hdpxi(9)
  let travel = trackW - knob - hdpxi(4)
  return @() {
    watch = sf
    key = key
    size = [widthPx ?? FLEX, hdpxi(24)]
    behavior = Behaviors.Button
    onElemState = @(s) sf.set(s)
    onClick = onClick
    stopMouse = true
    skipDirPadNav = true
    flow = FLOW_HORIZONTAL
    valign = ALIGN_CENTER
    gap = hdpx(5)
    padding = [0, hdpx(6)]
    rendObj = ROBJ_BOX
    borderRadius = hdpx(6)
    fillColor = (sf.get() & S_HOVER) ? C_WELL_HI : C_WELL
    borderColor = C_HAIR
    borderWidth = hdpx(1)
    transitions = BOX_TRANS
    children = [
      mkTxt(label, isOn ? C_INK1 : C_INK3, F_MICRO),
      mkFlex(),
      {
        size = [trackW, trackH]
        rendObj = ROBJ_BOX
        borderRadius = trackH / 2.0
        fillColor = isOn ? toneBg(tone) : C_WELL_HI
        borderColor = isOn ? toneBd(tone) : C_HAIR
        borderWidth = hdpx(1)
        valign = ALIGN_CENTER
        transitions = BOX_TRANS
        children = {
          key = $"{key}_knob"
          size = [knob, knob]
          pos = [hdpxi(2), 0]
          rendObj = ROBJ_BOX
          borderRadius = knob / 2.0
          fillColor = isOn ? toneInk(tone) : C_INK3
          transform = { translate = [isOn ? travel : 0, 0] }
          transitions = SLIDE_TRANS
        }
      }
    ]
  }
}

function mkBadge(txt, tone) {
  return {
    padding = [hdpx(1), hdpx(6)]
    rendObj = ROBJ_BOX
    borderRadius = hdpx(8)
    fillColor = toneBg(tone)
    borderColor = toneBd(tone)
    borderWidth = hdpx(1)
    children = mkTxt(txt, toneInk(tone), F_MICRO)
  }
}

function mkStat(label, value, col = C_INK1) {
  return {
    size = [FLEX, SIZE_TO_CONTENT]
    flow = FLOW_VERTICAL
    halign = ALIGN_CENTER
    gap = hdpx(1)
    padding = [0, hdpx(4)]
    children = [
      mkTxt(label, C_INK4, F_MICRO),
      mkTxt(value, col, F_BODY)
    ]
  }
}

function mkStatRow(cells, h = hdpxi(26)) {
  let ch = []
  foreach (i, c in cells) {
    if (i > 0) ch.append(mkHairV(h))
    ch.append(c)
  }
  return { size = [FLEX, SIZE_TO_CONTENT], flow = FLOW_HORIZONTAL, valign = ALIGN_CENTER, children = ch }
}

function mkPanel(key, widthPx, rows, opts = {}) {
  let accent = opts?.accent
  let res = {
    key = key
    size = [widthPx, SIZE_TO_CONTENT]
    rendObj = ROBJ_BOX
    borderRadius = R_PANEL
    fillColor = isInVr ? C_GLASS_VR : C_GLASS
    borderColor = C_RIM
    borderWidth = hdpx(1)
    clipChildren = true
    transform = {}
    animations = PANEL_ANIMS
    children = [
      { size = [FLEX, hdpx(1)], padding = [0, R_PANEL], children = { size = FLEX, rendObj = ROBJ_SOLID, color = C_SHEEN } },
      accent != null ? {
        size = [hdpx(2), hdpx(16)]
        pos = [0, PAD_Y + hdpx(2)]
        rendObj = ROBJ_SOLID
        color = accent
        transitions = [{ prop = AnimProp.color, duration = 0.25, easing = OutCubic }]
      } : null,
      {
        size = [FLEX, SIZE_TO_CONTENT]
        padding = [PAD_Y, PAD_X]
        flow = FLOW_VERTICAL
        gap = GAP
        children = rows
      }
    ]
  }
  if (opts?.pos != null)
    res.pos <- opts.pos
  return res
}

function mkDragArea(posWatch, fallbackPos, widthPx, heightLimit, children, flexWidth = true) {
  return {
    size = flexWidth ? [FLEX, SIZE_TO_CONTENT] : SIZE_TO_CONTENT
    behavior = Behaviors.MoveResize
    moveResizeModes = MR_AREA
    stopMouse = true
    flow = FLOW_HORIZONTAL
    valign = ALIGN_CENTER
    gap = hdpx(6)
    function onMoveResize(dx, dy, _dw, _dh) {
      let c = posWatch.get() ?? fallbackPos
      posWatch.set([clampV(c[0] + dx, 0, max(0, sw(100) - widthPx)), clampV(c[1] + dy, 0, max(0, sh(100) - heightLimit))])
      return {}
    }
    children = children
  }
}

function mkCornerTicks(col) {
  let a = 7
  return {
    size = FLEX
    rendObj = ROBJ_VECTOR_CANVAS
    color = col
    fillColor = C_TRANS
    commands = [
      [VECTOR_WIDTH, hdpx(1.2)],
      [VECTOR_LINE, 1.5, 1.5 + a, 1.5, 1.5], [VECTOR_LINE, 1.5, 1.5, 1.5 + a * 0.62, 1.5],
      [VECTOR_LINE, 98.5 - a * 0.62, 1.5, 98.5, 1.5], [VECTOR_LINE, 98.5, 1.5, 98.5, 1.5 + a],
      [VECTOR_LINE, 1.5, 98.5 - a, 1.5, 98.5], [VECTOR_LINE, 1.5, 98.5, 1.5 + a * 0.62, 98.5],
      [VECTOR_LINE, 98.5 - a * 0.62, 98.5, 98.5, 98.5], [VECTOR_LINE, 98.5, 98.5 - a, 98.5, 98.5]
    ]
  }
}

// =========================================================================
// Local UI state (independent draggable positions for 3D HUD & M-map)
// =========================================================================
let defaultHudPos = [hdpxi(22), sh(22)]
let hudPos = Watched([defaultHudPos[0], defaultHudPos[1]])
let hudMinimized = Watched(!!(hudState.get()?.hudMinimized ?? true))

let defaultInspPos = [sw(100) - INSP_W - hdpxi(22), sh(12)]
let inspPos = Watched([defaultInspPos[0], defaultInspPos[1]])

let mapConsolePos = Watched(null)
let mapInspPos = Watched(null)
let settingsOpen = Watched(false)

let mapConsoleDef = { pos = [hdpxi(10), sh(12)] }
let mapInspDef = { pos = [sw(100) - INSP_W - hdpxi(10), sh(12)] }

let burstText = Watched("1")
let burstInputKeys = { f = "afcs_burst_in_f", m = "afcs_burst_in_m" }
let mapHoverThrottle = { lastMs = 0, lastU = -1.0, lastV = -1.0 }

let burstSyncedOnce = { done = false }
hudState.subscribe(function(s) {
  if (s == null) return
  if (("hudMinimized" in s) && s.hudMinimized != null && (!!s.hudMinimized) != hudMinimized.get())
    hudMinimized.set(!!s.hudMinimized)
  if (!burstSyncedOnce.done && s?.panel != null && ("burstCount" in s.panel)) {
    burstSyncedOnce.done = true
    burstText.set(clampV(s.panel.burstCount.tointeger(), 1, 99).tostring())
  }
})

function parseBurst(s) {
  let rawStr = s == null ? "" : s.tostring()
  local acc = 0
  local hasDigit = false
  for (local i = 0; i < rawStr.len(); i++) {
    let ch = rawStr[i]
    if (ch >= 48 && ch <= 57) {
      acc = acc * 10 + (ch - 48)
      hasDigit = true
    }
  }
  if (!hasDigit) return 1
  return clampV(acc, 1, 99)
}

function setBurstVal(n) {
  let v = clampV(n.tointeger(), 1, 99)
  burstText.set(v.tostring())
  eventbus_send("WTOFFLINE.afcs.setBurstCount", { count = v, commit = true })
  return v
}

function attachExtraCanvasProps(canvas, c) {
  canvas.threatAlert <- !!(c?.threatAlert ?? true)
  let tEids = c?.threatEids ?? []
  let tc = clampV((c?.threatCnt ?? tEids.len()).tointeger(), 0, 8)
  canvas.threatCnt <- tc
  for (local i = 0; i < 8; i++)
    canvas[$"te{i}"] <- (i < tc ? (tEids?[i] ?? 0) : 0).tointeger()
  canvas.hoverEid <- (c?.hoverEid ?? 0).tointeger()
  canvas.aimState <- (c?.aimState ?? 0).tointeger()
  return canvas
}

function resetAllPanelPositions() {
  hudPos.set([defaultHudPos[0], defaultHudPos[1]])
  inspPos.set([defaultInspPos[0], defaultInspPos[1]])
  mapConsolePos.set(null)
  mapInspPos.set(null)
}

function attachScanProps(canvas, c) {
  canvas.liveScan <- !!(c?.liveScan ?? false)
  canvas.mmapOpen <- !!(c?.mmapOpen ?? false)
  let eids = c?.scanEids ?? []
  let states = c?.scanStates ?? []
  let n = clampV((c?.scanCnt ?? eids.len()).tointeger(), 0, 32)
  canvas.scanCnt <- n
  for (local i = 0; i < n; i++) {
    canvas[$"se{i}"] <- (eids?[i] ?? 0).tointeger()
    canvas[$"ss{i}"] <- (states?[i] ?? 0).tointeger()
  }
  return canvas
}

// 3D camera: mode 0 = relative to line of fire, mode 1 = absolute
let CAM_PRESETS = freeze([
  { label = "射向", mode = 0, yaw = 0.0, pitch = 22.0 },
  { label = "正", mode = 1, yaw = 90.0, pitch = 14.0 },
  { label = "侧", mode = 1, yaw = 0.0, pitch = 12.0 },
  { label = "顶", mode = 1, yaw = 90.0, pitch = 78.0 }
])
let camState = Watched({ mode = 0, yaw = 0.0, pitch = 22.0, zoom = 1.0 })
let pickState = Watched({ seq = 0, u = 0.5, v = 0.5 })
let viewBoxes = { f = { x = 0, y = 0, w = 0, h = 0 }, d = { x = 0, y = 0, w = 0, h = 0 } }
let dragInfo = { moved = 0.0 }

function camPresetIdx(c) {
  foreach (i, p in CAM_PRESETS) {
    if (p.mode == c.mode && fabs(p.yaw - c.yaw) < 0.5 && fabs(p.pitch - c.pitch) < 0.5)
      return i
  }
  return -1
}

function mkPresetItem(preset) {
  return { label = preset.label, onClick = @() camState.set({ mode = preset.mode, yaw = preset.yaw, pitch = preset.pitch, zoom = camState.get()?.zoom ?? 1.0 }) }
}

// =========================================================================
// World-space GPU symbology canvas
// =========================================================================
function afcsWorldCanvas() {
  let live = isTankLive.get()
  let c = canvasState.get()
  local child = null
  if (live) {
    child = {
      key = "afcs_world_gpu_canvas"
      size = FLEX
      rendObj = ROBJ_DAS_CANVAS
      script = getDasScriptByPath("%rGui/hud/offlineafcs_canvas.das")
      drawFunc = "draw_afcs_world"
      setupFunc = "setup_afcs_data"
      font = Fonts.tiny_text_hud
      fontSize = hdpxi(12)
      enabled = c?.enabled ?? true
      mapSpot = c?.mapSpot ?? true
      worldEsp = c?.worldEsp ?? true
      lockedEid = c?.lockedEid ?? 0
      aimActive = c?.aimActive ?? false
      navActive = c?.navActive ?? false
      fireMode = c?.fireMode ?? 0
      showAir = c?.showAir ?? true
      arcStatus = c?.arcStatus ?? 0
      aimValid = c?.aimValid ?? false
      aimX = c?.aimX ?? 0.0
      aimY = c?.aimY ?? 0.0
      aimZ = c?.aimZ ?? 0.0
      leadOffX = c?.leadOffX ?? 0.0
      leadOffY = c?.leadOffY ?? 0.0
      leadOffZ = c?.leadOffZ ?? 0.0
      gunErrDeg = c?.gunErrDeg ?? 99.0
      tableDist = c?.tableDist ?? 0.0
      tof = c?.tof ?? 0.0
      tgtSpdKmh = c?.tgtSpdKmh ?? 0.0
      impValid = c?.impValid ?? false
      impX = c?.impX ?? 0.0
      impY = c?.impY ?? 0.0
      impZ = c?.impZ ?? 0.0
      impAlongM = c?.impAlongM ?? 0.0
      impCrossM = c?.impCrossM ?? 0.0
      impHit = c?.impHit ?? false
    }
    attachScanProps(child, c)
    attachExtraCanvasProps(child, c)
  }
  return {
    watch = [canvasState, isTankLive]
    size = FLEX
    children = child
  }
}

// =========================================================================
// Simplified Draggable Console
// =========================================================================
function consoleAccent(p) {
  let st = (p?.aimState ?? 0).tointeger()
  if ((p?.guidMode ?? 0) >= 2) return C_AMBER
  if (p.fireMode == 2) return C_CORAL
  if (st == 5 || (isBlockedArc(p.arcStatus) && p.lockedEid != 0)) return C_CORAL
  if (st == 6) return C_MINT
  if (st == 2) return C_CYAN
  if (st == 1 || st == 3 || st == 4) return C_AMBER
  if (p.flyingCnt > 0) return C_AMBER
  if (p.navActive) return C_CYAN
  return C_INK3
}

function consoleBadge(p) {
  if ((p?.guidMode ?? 0) >= 2)
    return { txt = "制导禁用", tone = "amber" }
  if (p.fireMode == 2)
    return { txt = isBlockedArc(p.arcStatus) ? "待通视 · 持续" : "持续开火", tone = "coral" }
  if (p.salvoRemain > 0)
    return isBlockedArc(p.arcStatus)
      ? { txt = $"待通视 {p.salvoRemain}", tone = "amber" }
      : { txt = $"连射 {p.salvoRemain}", tone = "amber" }
  let st = (p?.aimState ?? 0).tointeger()
  if (st == 5) return { txt = "受阻", tone = "coral" }
  if (st == 6) return { txt = "已就绪", tone = "mint" }
  if (st == 4) return { txt = "装填中", tone = "amber" }
  if (st == 2) return { txt = "车体转向", tone = "cyan" }
  if (st == 3) return { txt = "稳枪中", tone = "amber" }
  if (st == 1) return { txt = "跟踪中", tone = "amber" }
  if (p.flyingCnt > 0) return { txt = $"在途 {p.flyingCnt}", tone = "amber" }
  if (p.navActive) return { txt = "航行", tone = "cyan" }
  return { txt = "待命", tone = "cyan" }
}

function mkAlignBar(p) {
  let locked = p.lockedEid != 0 && p.gunErrDeg < 90.0
  let q = locked ? clampV(1.0 - p.gunErrDeg / 4.0, 0.0, 1.0) : 0.0
  let onTgt = locked && (p?.aimState ?? 0).tointeger() == 6
  return {
    size = [FLEX, hdpx(3)]
    rendObj = ROBJ_BOX
    borderRadius = hdpx(1.5)
    fillColor = C_WELL_HI
    children = [
      {
        key = "afcs_align_fill"
        size = FLEX
        rendObj = ROBJ_BOX
        borderRadius = hdpx(1.5)
        fillColor = onTgt ? C_MINT : C_AMBER
        transform = { scale = [q, 1.0], pivot = [0.0, 0.5] }
        transitions = BAR_TRANS
      },
      { size = [hdpx(1), hdpx(7)], vplace = ALIGN_CENTER, hplace = ALIGN_RIGHT, pos = [0, 0], rendObj = ROBJ_SOLID, color = C_INK3 }
    ]
  }
}

function mkStatusToast(p) {
  let msg = p?.statusNotice ?? ""
  let st = p?.statusTone ?? "idle"
  if (msg == "" || st == "idle")
    return null
  let tone = st == "ok" ? "mint" : (st == "warn" ? "amber" : (st == "bad" ? "coral" : "cyan"))
  let ink = st == "muted" ? C_INK2 : toneInk(tone)
  let bg = st == "muted" ? C_WELL_HI : toneBg(tone)
  let bd = st == "muted" ? C_HAIR : toneBd(tone)
  return {
    key = $"afcs_toast_{p?.noticeSeq ?? 0}"
    size = [FLEX, SIZE_TO_CONTENT]
    padding = [hdpx(3), hdpx(7)]
    rendObj = ROBJ_BOX
    borderRadius = hdpx(6)
    fillColor = bg
    borderColor = bd
    borderWidth = hdpx(1)
    flow = FLOW_HORIZONTAL
    valign = ALIGN_CENTER
    gap = hdpx(5)
    clipChildren = true
    transform = {}
    animations = REVEAL_ANIMS
    children = [
      { size = [hdpxi(5), hdpxi(5)], rendObj = ROBJ_BOX, borderRadius = hdpx(2.5), fillColor = ink },
      mkTxt(msg, ink, F_MICRO)
    ]
  }
}

function mkEtaBanner(p) {
  if (p.etaTxt == "")
    return null
  return {
    key = "afcs_eta_banner"
    size = [FLEX, SIZE_TO_CONTENT]
    rendObj = ROBJ_BOX
    borderRadius = R_CTRL
    fillColor = C_AMBER_BG
    borderColor = C_AMBER_BD
    borderWidth = hdpx(1)
    clipChildren = true
    transform = {}
    animations = REVEAL_ANIMS
    children = [
      {
        size = [hdpx(42), FLEX]
        pos = [-hdpx(56), 0]
        rendObj = ROBJ_SOLID
        color = pcol(255, 220, 150, 26)
        transform = {}
        animations = [{ prop = AnimProp.translate, from = [0, 0], to = [CONTENT_W + hdpx(110), 0], duration = 1.6, play = true, loop = true, easing = InOutCubic }]
      },
      {
        size = [FLEX, SIZE_TO_CONTENT]
        padding = [hdpx(5), hdpx(9)]
        flow = FLOW_HORIZONTAL
        valign = ALIGN_CENTER
        gap = hdpx(7)
        children = [
          mkLed(C_AMBER, hdpxi(6)),
          mkTxt(p.etaTxt, C_AMBER, F_BODY)
        ]
      }
    ]
  }
}

function mkFireBar(p, pre, _contentW) {
  let inKey = pre == "afcs_m_" ? burstInputKeys.m : burstInputKeys.f
  let locked = p.lockedEid != 0
  let blocked = locked && isBlockedArc(p.arcStatus)
  let bursting = (p?.salvoRemain ?? 0) > 0
  let commitInput = function() {
    setBurstVal(parseBurst(burstText.get()))
    set_kb_focus(null)
  }
  return function() {
    let rawTxt = burstText.get()
    let cnt = parseBurst(rawTxt)
    let contOn = !!(p?.continuousFire ?? false)
    let contFiring = (p?.fireMode ?? 0) == 2
    let stepper = {
      size = [hdpxi(86), hdpxi(28)]
      flow = FLOW_HORIZONTAL
      valign = ALIGN_CENTER
      rendObj = ROBJ_BOX
      borderRadius = R_CTRL
      fillColor = C_WELL
      borderColor = C_HAIR
      borderWidth = hdpx(1)
      clipChildren = true
      children = [
        mkBtn($"{pre}bst_dec", "-", @() setBurstVal(parseBurst(burstText.get()) - 1), {
          size = [hdpxi(26), FLEX]
          pad = [0, 0]
          tone = "cyan"
          font = F_BODY
        }),
        {
          key = $"{pre}bst_wrap"
          size = [FLEX, FLEX]
          behavior = Behaviors.Button
          stopMouse = true
          skipDirPadNav = true
          onClick = @() set_kb_focus(inKey)
          halign = ALIGN_CENTER
          valign = ALIGN_CENTER
          rendObj = ROBJ_BOX
          fillColor = C_SCREEN
          borderColor = C_HAIR
          borderWidth = hdpx(1)
          children = {
            key = inKey
            size = FLEX
            rendObj = ROBJ_TEXT
            behavior = Behaviors.TextInput
            charMask = "0123456789"
            maxChars = 2
            halign = ALIGN_CENTER
            valign = ALIGN_CENTER
            font = F_BODY
            color = C_INK1
            text = rawTxt
            onChange = function(v) {
              burstText.set(v ?? "")
              let s = v == null ? "" : v.tostring()
              if (s.len() > 0)
                eventbus_send("WTOFFLINE.afcs.setBurstCount", { count = parseBurst(s), commit = false })
            }
            onBlur = commitInput
            onReturn = commitInput
            onEscape = commitInput
            onDetach = @() set_kb_focus(null)
          }
        },
        mkBtn($"{pre}bst_inc", "+", @() setBurstVal(parseBurst(burstText.get()) + 1), {
          size = [hdpxi(26), FLEX]
          pad = [0, 0]
          tone = "cyan"
          font = F_BODY
        })
      ]
    }

    let guidDisabled = (p?.guidMode ?? 0) >= 2
    let fireBtn = guidDisabled
      ? mkBtn($"{pre}fire_btn", "制导已禁用", @() null, { active = false, tone = "amber", size = [FLEX, hdpxi(28)], font = F_BODY })
      : (contFiring
      ? mkBtn($"{pre}fire_btn", "停火 · 持续中", function() {
          set_kb_focus(null)
          eventbus_send("WTOFFLINE.afcs.ceaseFire", {})
        }, { active = true, tone = "coral", size = [FLEX, hdpxi(28)], font = F_BODY })
      : (bursting
        ? mkBtn($"{pre}fire_btn", $"停火 · 剩 {p.salvoRemain}", function() {
            set_kb_focus(null)
            eventbus_send("WTOFFLINE.afcs.ceaseFire", {})
          }, { active = true, tone = "coral", size = [FLEX, hdpxi(28)], font = F_BODY })
        : (contOn
          ? mkBtn($"{pre}fire_btn", "持续开火", function() {
              set_kb_focus(null)
              eventbus_send("WTOFFLINE.afcs.fireBurst", { continuous = true })
            }, {
              active = locked
              tone = blocked ? "amber" : "mint"
              size = [FLEX, hdpxi(28)]
              font = F_BODY
            })
          : mkBtn($"{pre}fire_btn", cnt > 1 ? $"开火 ×{cnt}" : "开火", function() {
              let v = setBurstVal(parseBurst(burstText.get()))
              set_kb_focus(null)
              eventbus_send("WTOFFLINE.afcs.fireBurst", { count = v })
            }, {
              active = locked
              tone = blocked ? "amber" : "mint"
              size = [FLEX, hdpxi(28)]
              font = F_BODY
            }))))

    let contBtn = mkBtn($"{pre}cont_btn", "持续", function() {
      eventbus_send("WTOFFLINE.afcs.toggleFeature", { feature = "continuousFire" })
    }, { active = contOn, tone = "coral", size = [hdpxi(44), hdpxi(28)], pad = [0, hdpx(4)] })

    return {
      watch = burstText
      size = [FLEX, hdpxi(28)]
      flow = FLOW_HORIZONTAL
      valign = ALIGN_CENTER
      gap = hdpx(4)
      children = [stepper, fireBtn, contBtn]
    }
  }
}

function mkSettingsDrawer(p, pre) {
  let mkGroup = @(title, rowA, rowB) {
    size = [FLEX, SIZE_TO_CONTENT]
    flow = FLOW_VERTICAL
    gap = hdpx(3)
    children = [
      mkTxt(title, C_INK4, F_MICRO),
      { size = [FLEX, SIZE_TO_CONTENT], flow = FLOW_HORIZONTAL, gap = hdpx(4), children = rowA },
      rowB != null ? { size = [FLEX, SIZE_TO_CONTENT], flow = FLOW_HORIZONTAL, gap = hdpx(4), children = rowB } : null
    ]
  }
  let tog = @(feat) @() eventbus_send("WTOFFLINE.afcs.toggleFeature", { feature = feat })
  return {
    key = $"{pre}settings_drawer"
    size = [FLEX, SIZE_TO_CONTENT]
    padding = [hdpx(7), hdpx(8)]
    rendObj = ROBJ_BOX
    borderRadius = R_CTRL
    fillColor = C_SCREEN
    borderColor = C_HAIR
    borderWidth = hdpx(1)
    flow = FLOW_VERTICAL
    gap = hdpx(6)
    clipChildren = true
    transform = {}
    animations = REVEAL_ANIMS
    children = [
      mkGroup("显示",
        [
          mkSwitch($"{pre}s_spot", "地图点亮", !!(p?.mapSpot ?? true), tog("mapSpot"), "cyan"),
          mkSwitch($"{pre}s_esp", "世界标牌", !!(p?.worldEsp ?? true), tog("worldEsp"), "cyan")
        ],
        [
          mkSwitch($"{pre}s_air", "空中目标", !!(p?.showAir ?? true), tog("showAir"), "cyan"),
          mkSwitch($"{pre}s_thr", "炮口红圈", !!(p?.threatAlert ?? true), tog("threatAlert"), "coral")
        ]),
      mkGroup("火控",
        [
          mkSwitch($"{pre}s_aim", "自动瞄准", !!(p?.autoAim ?? true), tog("autoAim"), "mint"),
          mkSwitch($"{pre}s_cal", "自动校准", !!(p?.autoCal ?? true), tog("autoCal"), "mint")
        ],
        [
          mkSwitch($"{pre}s_zone", "自动热区", !!(p?.autoZone ?? true), tog("autoZone"), "cyan"),
          mkSwitch($"{pre}s_nav", "自动驾驶", !!(p?.autoNav ?? true), tog("autoNav"), "cyan")
        ]),
      mkGroup("车体",
        [
          mkSwitch($"{pre}s_ha", "车体辅转", !!(p?.hullAssist ?? true), tog("hullAssist"), "amber"),
          mkSwitch($"{pre}s_ht", "辅转给油", !!(p?.hullThrottle ?? false), tog("hullThrottle"), "amber")
        ], null),
      {
        size = [FLEX, SIZE_TO_CONTENT]
        flow = FLOW_HORIZONTAL
        halign = ALIGN_RIGHT
        children = mkBtn($"{pre}rst_pos", "重置窗口位置", resetAllPanelPositions, { tone = "cyan", pad = [hdpx(2), hdpx(7)] })
      }
    ]
  }
}

function mkCombatStatsCard(p, pre) {
  let fired = (p?.firedCount ?? 0).tointeger()
  let resolved = (p?.statResolved ?? p?.statImpacts ?? 0).tointeger()
  let pending = (p?.statPending ?? 0).tointeger()
  let calN = (p?.calSamples ?? 0).tointeger()
  let lastTxt = p?.lastImpTxt ?? ""
  if (fired == 0 && resolved == 0 && pending == 0 && calN == 0 && lastTxt == "")
    return null
  let streak = (p?.statStreak ?? 0).tointeger()
  let hitKind = (p?.impHitKind ?? (!!(p?.impHit ?? false) ? 2 : 0)).tointeger()
  let ledCol = hitKind == 2 ? C_MINT : (hitKind == 1 ? C_CYAN : C_AMBER)
  let topCol = hitKind == 2 ? C_MINT : (hitKind == 1 ? C_CYAN : C_INK2)
  let topLbl = lastTxt != "" ? lastTxt : $"战绩 · {fired} 发"
  let firedTxt = pending > 0 ? $"{fired}·{pending}途" : $"{fired}/{resolved}"
  return {
    key = $"{pre}combat_stats"
    size = [FLEX, SIZE_TO_CONTENT]
    padding = [hdpx(5), hdpx(7)]
    rendObj = ROBJ_BOX
    borderRadius = R_CTRL
    fillColor = C_WELL
    borderColor = C_HAIR
    borderWidth = hdpx(1)
    flow = FLOW_VERTICAL
    gap = hdpx(4)
    children = [
      {
        size = [FLEX, SIZE_TO_CONTENT]
        flow = FLOW_HORIZONTAL
        valign = ALIGN_CENTER
        gap = hdpx(4)
        children = [
          mkLed(ledCol, hdpxi(5)),
          mkTxt(topLbl, topCol, F_MICRO),
          streak >= 2 ? mkBadge($"连中 ×{streak}", "mint") : null,
          mkFlex(),
          mkBtn($"{pre}stat_rst", "清统计", @() eventbus_send("WTOFFLINE.afcs.resetStats", {}), { tone = "amber", pad = [hdpx(1), hdpx(4)] }),
          mkBtn($"{pre}cal_rst", "清校准", @() eventbus_send("WTOFFLINE.afcs.resetCal", {}), { tone = "cyan", pad = [hdpx(1), hdpx(4)] })
        ]
      },
      mkStatRow([
        mkStat("发射", firedTxt, pending > 0 ? C_AMBER : C_INK1),
        mkStat("命中", p?.hitRateTxt ?? "--", statusCol(p?.hitRateTone ?? "dim")),
        mkStat("均误", p?.avgErrTxt ?? "--", statusCol(p?.avgErrTone ?? "dim")),
        mkStat("校准", p?.calShortTxt ?? "待首射", statusCol(p?.calTone ?? "dim"))
      ], hdpxi(22))
    ]
  }
}

function buildConsole(p, widthPx, docked, posNow, dragWatch, dragFallback, isSettingsOpen = false) {
  let contentW = widthPx - 2 * PAD_X
  let accent = consoleAccent(p)
  let badge = consoleBadge(p)
  let locked = p.lockedEid != 0
  let pre = docked ? "afcs_m_" : "afcs_f_"

  let header = {
    size = [FLEX, SIZE_TO_CONTENT]
    flow = FLOW_HORIZONTAL
    valign = ALIGN_CENTER
    gap = hdpx(4)
    children = [
      mkDragArea(dragWatch, dragFallback, widthPx, hdpxi(280), [
        mkIcon("grip", C_INK4, hdpxi(11)),
        mkLed(accent, hdpxi(6)),
        mkTxt("AFCS", C_INK1, F_BODY),
        mkBadge(badge.txt, badge.tone),
        mkFlex()
      ]),
      docked ? mkBtn($"{pre}h3d", "模型", @() eventbus_send("WTOFFLINE.afcs.toggleInspector", {}), { active = p.showInspector, tone = "cyan", pad = [hdpx(2), hdpx(6)] }) : null,
      docked ? mkBtn($"{pre}hpa", "弹道", @() eventbus_send("WTOFFLINE.afcs.toggleFeature", { feature = "showParabola" }), { active = p.showParabola, tone = "amber", pad = [hdpx(2), hdpx(6)] }) : null,
      mkIconBtn($"{pre}gear", "gear", @() settingsOpen.set(!settingsOpen.get()), isSettingsOpen),
      docked ? null : mkIconBtn($"{pre}min", "min", function() {
        hudMinimized.set(true)
        eventbus_send("WTOFFLINE.afcs.setHudMinimized", { minimized = true })
      }),
      docked ? null : mkIconBtn($"{pre}close", "close", @() eventbus_send("WTOFFLINE.afcs.toggleHud", {}))
    ]
  }

  let targetRow = {
    key = $"{pre}tgt_{p.lockedEid}"
    size = [FLEX, SIZE_TO_CONTENT]
    flow = FLOW_HORIZONTAL
    valign = ALIGN_CENTER
    gap = hdpx(4)
    clipChildren = true
    transform = {}
    animations = REVEAL_ANIMS
    children = [
      mkTxt(locked ? p.lockedName : "未锁定", locked ? C_AMBER : C_INK3, F_BODY),
      mkFlex(),
      ((p?.guidMode ?? 0) >= 2) ? mkBadge("制导禁用", "amber") : null,
      locked ? mkBtn($"{pre}unlock", "解锁", @() eventbus_send("WTOFFLINE.afcs.unlockTarget", {}), { tone = "amber", pad = [hdpx(1), hdpx(6)] }) : null,
      mkTxt($"敌 {p.enemyCount}", C_INK3, F_MICRO)
    ]
  }

  let rangeStr = locked ? fmtThousands(p.horizR) : "----"
  let errStr = locked ? p.gunErrText : "--"
  let errCol = !locked ? C_INK3 : (p.gunErrDeg <= 0.85 ? C_MINT : C_AMBER)
  let readout = {
    size = [FLEX, SIZE_TO_CONTENT]
    flow = FLOW_VERTICAL
    gap = hdpx(5)
    children = [
      {
        size = [FLEX, SIZE_TO_CONTENT]
        flow = FLOW_HORIZONTAL
        valign = ALIGN_BOTTOM
        children = [
          {
            flow = FLOW_VERTICAL
            children = [
              p.tgtSpdKmh >= 4 ? mkTxt($"{p.tgtSpdKmh} km/h · 提前 {p.leadDistM} m", C_AMBER, F_MICRO) : null,
              {
                flow = FLOW_HORIZONTAL
                valign = ALIGN_BOTTOM
                gap = hdpx(3)
                children = [
                  mkTxt(rangeStr, locked ? C_INK1 : C_INK3, F_NUM),
                  { padding = [0, 0, hdpx(6), 0], children = mkTxt("m", C_INK3, F_MICRO) }
                ]
              }
            ]
          },
          mkFlex(),
          {
            flow = FLOW_VERTICAL
            halign = ALIGN_RIGHT
            children = [
              mkTxt("误差", C_INK4, F_MICRO),
              mkTxt(errStr, errCol, F_NUM_M)
            ]
          }
        ]
      },
      mkAlignBar(p)
    ]
  }

  let stats = {
    size = [FLEX, SIZE_TO_CONTENT]
    padding = [hdpx(6), 0]
    rendObj = ROBJ_BOX
    borderRadius = R_CTRL
    fillColor = C_WELL
    borderColor = C_HAIR
    borderWidth = hdpx(1)
    children = mkStatRow([
      mkStat("仰角", p.thetaDeg),
      mkStat("落角", p.impactDegText, p.isPlungeTop ? C_MINT : C_INK1),
      mkStat("飞行", p.tofText),
      mkStat("弹道", p.arcText, statusCol(p.arcTone))
    ], hdpxi(24))
  }

  let fireBar = mkFireBar(p, pre, contentW)

  let hasSec = !!(p?.hasSecondary ?? false)
  let hasSpc = !!(p?.hasSpecial ?? false)
  let weapItems = [
    { label = "自动", mode = 0, onClick = @() eventbus_send("WTOFFLINE.afcs.setWeaponMode", { mode = 0 }) },
    { label = "主炮", mode = 1, onClick = @() eventbus_send("WTOFFLINE.afcs.setWeaponMode", { mode = 1 }) }
  ]
  if (hasSec)
    weapItems.append({ label = "副炮", mode = 2, onClick = @() eventbus_send("WTOFFLINE.afcs.setWeaponMode", { mode = 2 }) })
  if (hasSpc)
    weapItems.append({ label = "特武", mode = 3, onClick = @() eventbus_send("WTOFFLINE.afcs.setWeaponMode", { mode = 3 }) })
  local weapSelIdx = 0
  foreach (wi, wItem in weapItems) {
    if (wItem.mode == p.weaponMode) {
      weapSelIdx = wi
      break
    }
  }
  let weapSeg = (hasSec || hasSpc)
    ? mkSegmented($"{pre}weap", weapItems, weapSelIdx, contentW, "cyan", hdpxi(22))
    : null

  let btnW = (contentW - 2 * hdpxi(5)) / 3
  let actions = {
    size = [FLEX, SIZE_TO_CONTENT]
    flow = FLOW_HORIZONTAL
    gap = hdpx(5)
    children = [
      mkBtn($"{pre}bscan", "实时通视", @() eventbus_send("WTOFFLINE.afcs.toggleFeature", { feature = "liveScan" }), { active = p?.liveScan ?? false, tone = "mint", size = [btnW, SIZE_TO_CONTENT] }),
      mkBtn($"{pre}bzone", "热区", @() eventbus_send("WTOFFLINE.afcs.requestZoneScan", {}), { active = p.zoneClearCount > 0, tone = "cyan", size = [btnW, SIZE_TO_CONTENT] }),
      mkBtn($"{pre}bstop", "急停", @() eventbus_send("WTOFFLINE.afcs.abortAll", {}), { tone = "coral", size = [btnW, SIZE_TO_CONTENT] })
    ]
  }

  let rows = [header]
  let toast = mkStatusToast(p)
  if (toast != null)
    rows.append(toast)
  rows.append(targetRow)
  rows.append(readout)
  let eta = mkEtaBanner(p)
  if (eta != null)
    rows.append(eta)
  if (p.navActive)
    rows.append({ flow = FLOW_HORIZONTAL, valign = ALIGN_CENTER, gap = hdpx(6), children = [mkLed(C_CYAN, hdpxi(5)), mkTxt(p.navText, C_CYAN, F_MICRO)] })
  rows.append(stats)
  rows.append(fireBar)
  if (weapSeg != null)
    rows.append(weapSeg)
  rows.append(actions)
  if (isSettingsOpen)
    rows.append(mkSettingsDrawer(p, pre))
  let statsCard = mkCombatStatsCard(p, pre)
  if (statsCard != null)
    rows.append(statsCard)

  return mkPanel(docked ? "afcs_console_docked" : "afcs_console_floating", widthPx, rows, { pos = posNow, accent = accent })
}

function buildMiniPill(p, posNow) {
  let accent = consoleAccent(p)
  let badge = consoleBadge(p)
  let locked = p.lockedEid != 0
  return {
    key = "afcs_mini_pill"
    pos = posNow
    size = SIZE_TO_CONTENT
    rendObj = ROBJ_BOX
    borderRadius = hdpx(16)
    fillColor = isInVr ? C_GLASS_VR : C_GLASS
    borderColor = C_RIM
    borderWidth = hdpx(1)
    clipChildren = true
    transform = {}
    animations = PANEL_ANIMS
    children = [
      {
        size = SIZE_TO_CONTENT
        padding = [hdpx(5), hdpx(6), hdpx(5), hdpx(10)]
        flow = FLOW_HORIZONTAL
        valign = ALIGN_CENTER
        gap = hdpx(6)
        children = [
          mkDragArea(hudPos, defaultHudPos, hdpxi(220), hdpxi(36), [
            mkLed(accent, hdpxi(6)),
            mkTxt("AFCS", C_INK1, F_BODY),
            mkBadge(badge.txt, badge.tone),
            locked ? mkTxt($"{fmtThousands(p.horizR)}m", C_INK2, F_MICRO) : null,
            locked ? mkTxt(p.gunErrText, p.gunErrDeg <= 0.85 ? C_MINT : C_AMBER, F_MICRO) : null
          ], false),
          mkIconBtn("afcs_pill_expand", "plus", function() {
            hudMinimized.set(false)
            eventbus_send("WTOFFLINE.afcs.setHudMinimized", { minimized = false })
          }),
          mkIconBtn("afcs_pill_close", "close", @() eventbus_send("WTOFFLINE.afcs.toggleHud", {}))
        ]
      }
    ]
  }
}

function buildSleepPill(posNow) {
  return {
    key = "afcs_sleep_pill"
    pos = posNow
    size = SIZE_TO_CONTENT
    rendObj = ROBJ_BOX
    borderRadius = hdpx(16)
    fillColor = isInVr ? C_GLASS_VR : C_GLASS
    borderColor = C_RIM
    borderWidth = hdpx(1)
    clipChildren = true
    transform = {}
    animations = PANEL_ANIMS
    children = [
      {
        size = SIZE_TO_CONTENT
        padding = [hdpx(5), hdpx(6), hdpx(5), hdpx(10)]
        flow = FLOW_HORIZONTAL
        valign = ALIGN_CENTER
        gap = hdpx(7)
        children = [
          mkDragArea(hudPos, defaultHudPos, hdpxi(160), hdpxi(36), [
            { size = [hdpxi(6), hdpxi(6)], rendObj = ROBJ_BOX, borderRadius = hdpx(3), fillColor = C_INK4 },
            mkTxt("AFCS", C_INK3, F_MICRO),
            mkTxt("F9", C_INK4, F_MICRO)
          ], false),
          mkBtn("afcs_wake_btn", "开启", @() eventbus_send("WTOFFLINE.afcs.toggleHud", {}), { active = true, tone = "cyan", pad = [hdpx(2), hdpx(8)] })
        ]
      }
    ]
  }
}

function afcsHudConsole() {
  let live = isTankLive.get()
  let s = hudState.get()
  let posNow = hudPos.get()
  let isSettingsOpen = settingsOpen.get()
  local child = null
  if (live) {
    if (!s.enabled)
      child = buildSleepPill(posNow)
    else if (s.active && s.panel != null)
      child = hudMinimized.get() ? buildMiniPill(s.panel, posNow) : buildConsole(s.panel, PANEL_W, false, posNow, hudPos, defaultHudPos, isSettingsOpen)
  }
  return {
    watch = [hudState, isTankLive, hudPos, hudMinimized, settingsOpen]
    size = FLEX
    children = child
  }
}

// =========================================================================
// 3D target hologram panel (draggable header, zero text clutter)
// =========================================================================
function pickWeakspot(m, kind) {
  if (kind == "auto") {
    eventbus_send("WTOFFLINE.afcs.selectPart", { kind = "auto", partIdx = -1, useLocal = false, label = "智能弱点" })
    return
  }
  let bbMin = m.bbMin
  let bbMax = m.bbMax
  if (kind == "roof") {
    eventbus_send("WTOFFLINE.afcs.selectPart", { kind = "roof", partIdx = -1, useLocal = true, lx = 0.0, ly = bbMax[1] - 0.12, lz = 0.0, label = "车顶攻顶" })
    return
  }
  if (kind == "lfp") {
    eventbus_send("WTOFFLINE.afcs.selectPart", { kind = "lfp", partIdx = -1, useLocal = true, lx = bbMax[0] * 0.72, ly = bbMin[1] + 0.55, lz = 0.0, label = "车体首下" })
    return
  }
  let wantCat = kind == "ammo" ? 4 : (kind == "breech" ? 5 : (kind == "crew" ? 6 : 7))
  let wantLbl = kind == "breech" ? "炮闩" : (kind == "eng" ? "发动机" : "")
  local pick = null
  if (wantLbl != "") {
    foreach (pt in (m?.parts ?? [])) {
      if (pt.label == wantLbl && pt.hp > 0.05) { pick = pt; break }
    }
  }
  if (pick == null) {
    foreach (pt in (m?.parts ?? [])) {
      if (pt.cat == wantCat && pt.hp > 0.05) { pick = pt; break }
    }
  }
  if (pick != null)
    eventbus_send("WTOFFLINE.afcs.selectPart", { kind = kind, partIdx = pick.ni, useLocal = false, label = pick.label })
}

function mkModel3dPanel(docked) {
  let vbKey = docked ? "d" : "f"
  let pre = docked ? "afcs_m3d_" : "afcs_f3d_"
  let dragWatch = docked ? mapInspPos : inspPos
  return function() {
    let m = model3dState.get()
    let showInsp = showInspectorW.get()
    if (!(m?.valid ?? false) || !showInsp)
      return { watch = [model3dState, showInspectorW] }
    let cam = camState.get()
    let pk = pickState.get()
    let partLocal = m?.partLocal ?? [0.0, 1.4, 0.0]

    let canvas = {
      key = $"{pre}canvas"
      size = FLEX
      rendObj = ROBJ_DAS_CANVAS
      script = getDasScriptByPath("%rGui/hud/offlineafcs_model3d.das")
      drawFunc = "draw_afcs_model3d"
      setupFunc = "setup_afcs_model3d"
      font = F_MICRO
      fontSize = hdpxi(11)
      eid = (m?.eid ?? 0).tointeger()
      lockGen = (m?.lockGen ?? -1).tointeger()
      xray = !!(m?.xrayMode ?? true)
      camMode = cam.mode.tointeger()
      camYaw = cam.yaw.tofloat()
      camPitch = cam.pitch.tofloat()
      camZoom = (cam?.zoom ?? 1.0).tofloat()
      selIdx = (m?.selectedIdx ?? -1).tointeger()
      selUseLocal = !!(m?.partUseLocal ?? false)
      selLx = (partLocal?[0] ?? 0.0).tofloat()
      selLy = (partLocal?[1] ?? 1.4).tofloat()
      selLz = (partLocal?[2] ?? 0.0).tofloat()
      pickSeq = pk.seq.tointeger()
      pickU = pk.u.tofloat()
      pickV = pk.v.tofloat()
    }

    let viewport = {
      key = $"{pre}viewport"
      size = [FLEX, VIEW3D_H]
      rendObj = ROBJ_BOX
      borderRadius = hdpx(7)
      fillColor = C_SCREEN
      borderColor = C_HAIR
      borderWidth = hdpx(1)
      clipChildren = true
      behavior = [Behaviors.RecalcHandler, Behaviors.MoveResize, Behaviors.WheelScroll]
      moveResizeModes = MR_AREA
      stopMouse = true
      skipDirPadNav = true
      function onRecalcLayout(_init, elem) {
        let b = viewBoxes[vbKey]
        b.x = elem.getScreenPosX()
        b.y = elem.getScreenPosY()
        b.w = elem.getWidth()
        b.h = elem.getHeight()
      }
      function onWheelScroll(delta) {
        if (delta == 0) return
        let c = camState.get()
        let z = clampV((c?.zoom ?? 1.0) * (delta > 0 ? 1.15 : (1.0 / 1.15)), 0.65, 2.80)
        camState.set({ mode = c.mode, yaw = c.yaw, pitch = c.pitch, zoom = z })
      }
      function onMoveResizeStarted(_x, _y, _bbox) {
        dragInfo.moved = 0.0
      }
      function onMoveResize(dx, dy, _dw, _dh) {
        dragInfo.moved += fabs(dx) + fabs(dy)
        if (dragInfo.moved > hdpx(3)) {
          let c = camState.get()
          camState.set({ mode = c.mode, yaw = c.yaw - dx * 0.45, pitch = clampV(c.pitch + dy * 0.30, -5.0, 85.0), zoom = c?.zoom ?? 1.0 })
        }
        return {}
      }
      function onMoveResizeFinished() {
        if (dragInfo.moved <= hdpx(3)) {
          let b = viewBoxes[vbKey]
          if (b.w > 10 && b.h > 10) {
            let cur = get_mouse_cursor_pos()
            let u = clampV((cur.x - b.x).tofloat() / b.w.tofloat(), 0.0, 1.0)
            let v = clampV((cur.y - b.y).tofloat() / b.h.tofloat(), 0.0, 1.0)
            pickState.set({ seq = pickState.get().seq + 1, u = u, v = v })
          }
        }
        dragInfo.moved = 0.0
      }
      children = [
        canvas,
        mkCornerTicks(pcol(120, 200, 240, 65)),
        fabs((cam?.zoom ?? 1.0) - 1.0) > 0.04 ? {
          key = $"{pre}zoom_reset"
          hplace = ALIGN_RIGHT
          vplace = ALIGN_BOTTOM
          pos = [-hdpx(6), -hdpx(6)]
          children = mkBtn($"{pre}zbtn", format("%.1f×", cam?.zoom ?? 1.0), function() {
            let c = camState.get()
            camState.set({ mode = c.mode, yaw = c.yaw, pitch = c.pitch, zoom = 1.0 })
          }, { active = true, tone = "cyan", pad = [hdpx(1), hdpx(5)] })
        } : null
      ]
    }

    let selName = m?.selectedLabel ?? "智能弱点"
    let xrayW = hdpxi(68)
    let segW = INSP_CW - xrayW - hdpxi(6)
    let presetItems = CAM_PRESETS.map(mkPresetItem)
    let viewRow = {
      size = [FLEX, SIZE_TO_CONTENT]
      flow = FLOW_HORIZONTAL
      valign = ALIGN_CENTER
      gap = hdpx(6)
      children = [
        mkSegmented($"{pre}view", presetItems, camPresetIdx(cam), segW, "cyan", hdpxi(24)),
        mkSwitch($"{pre}xray", "X光", m?.xrayMode ?? true, @() eventbus_send("WTOFFLINE.afcs.toggleFeature", { feature = "xrayMode" }), "cyan", xrayW)
      ]
    }

    let prefKind = m?.prefPartKind ?? "auto"
    let chipW = (INSP_CW - 5 * hdpxi(3)) / 6
    let wk = @(k, label, tone) mkBtn($"{pre}w_{k}", label, @() pickWeakspot(model3dState.get(), k),
      { active = prefKind == k, tone = tone, size = [chipW, SIZE_TO_CONTENT], pad = [hdpx(3), hdpx(2)] })
    let weakRow = {
      size = [FLEX, SIZE_TO_CONTENT]
      flow = FLOW_HORIZONTAL
      gap = hdpx(3)
      children = [
        wk("auto", "智能", "cyan"),
        wk("roof", "车顶", "mint"),
        wk("ammo", "弹药", "amber"),
        wk("breech", "炮闩", "cyan"),
        wk("lfp", "首下", "cyan"),
        wk("eng", "动力", "coral")
      ]
    }

    let dragFallback = docked ? mapInspDef.pos : defaultInspPos
    let header = {
      size = [FLEX, SIZE_TO_CONTENT]
      flow = FLOW_HORIZONTAL
      valign = ALIGN_CENTER
      gap = hdpx(5)
      children = [
        mkDragArea(dragWatch, dragFallback, INSP_W, hdpxi(340), [
          mkIcon("grip", C_INK4, hdpxi(11)),
          mkTxt("模型", C_INK1, F_BODY),
          mkBadge(selName, "mint"),
          mkFlex(),
          mkTxt(m?.name ?? "", C_AMBER, F_MICRO)
        ]),
        docked ? null : mkIconBtn($"{pre}close", "close", @() eventbus_send("WTOFFLINE.afcs.toggleInspector", {}))
      ]
    }

    return {
      watch = [model3dState, showInspectorW, camState, pickState]
      size = [INSP_W, SIZE_TO_CONTENT]
      children = mkPanel(docked ? "afcs_m3d_panel_docked" : "afcs_m3d_panel_floating", INSP_W, [header, viewport, viewRow, weakRow])
    }
  }
}

// =========================================================================
// Ballistic profile panel (draggable header, zero text clutter)
// =========================================================================
function mkTrajPanel(docked) {
  let pre = docked ? "afcs_mtj_" : "afcs_ftj_"
  let dragWatch = docked ? mapInspPos : inspPos
  return function() {
    let tr = trajState.get()
    let showPara = showParabolaW.get()
    if (!(tr?.valid ?? false) || !showPara || (tr?.paraY ?? []).len() < 24 || (tr?.terrY ?? []).len() < 32)
      return { watch = [trajState, showParabolaW] }

    let canvas = {
      key = $"{pre}canvas"
      size = FLEX
      rendObj = ROBJ_DAS_CANVAS
      script = getDasScriptByPath("%rGui/hud/offlineafcs_traj.das")
      drawFunc = "draw_afcs_traj"
      setupFunc = "setup_afcs_traj"
      font = F_MICRO
      fontSize = hdpxi(11)
      valid = true
      seq = (tr?.seq ?? 0).tointeger()
      shellSeq = (tr?.shellSeq ?? 0).tointeger()
      horizR = (tr?.horizR ?? 0.0).tofloat()
      startY = (tr?.startY ?? 0.0).tofloat()
      tgtY = (tr?.tgtY ?? 0.0).tofloat()
      apexY = (tr?.apexY ?? 0.0).tofloat()
      apexRelM = (tr?.apexRelM ?? 0.0).tofloat()
      tof = (tr?.tof ?? 0.0).tofloat()
      thetaDeg = (tr?.thetaDeg ?? 0.0).tofloat()
      impactDeg = (tr?.impactDeg ?? 0.0).tofloat()
      arcStatus = (tr?.arcStatus ?? 0).tointeger()
      blockFrac = (tr?.blockFrac ?? 0.0).tofloat()
    }
    for (local i = 0; i < 32; i++) {
      canvas[$"t{i}"] <- (tr.terrY?[i] ?? 0.0).tofloat()
      canvas[$"h{i}"] <- (tr?.hardY?[i] ?? (tr.terrY?[i] ?? 0.0)).tofloat()
    }
    for (local i = 0; i < 24; i++)
      canvas[$"p{i}"] <- (tr.paraY?[i] ?? 0.0).tofloat()

    local nShell = 0
    local inFlightCnt = 0
    local nearestEta = -1.0
    foreach (s in (tr?.shells ?? [])) {
      if (!(s?.sameTgt ?? true) || nShell >= 4)
        continue
      let isHit = !!(s?.hit ?? false)
      let e = (s?.eta ?? 0.0).tofloat()
      canvas[$"sf{nShell}"] <- (s?.frac ?? 0.0).tofloat()
      canvas[$"sy{nShell}"] <- (s?.y ?? 0.0).tofloat()
      canvas[$"hasSy{nShell}"] <- !!(s?.hasSy ?? false)
      canvas[$"sr{nShell}"] <- (s?.rate ?? 0.0).tofloat()
      canvas[$"se{nShell}"] <- e
      canvas[$"stf{nShell}"] <- (s?.tof ?? 0.0).tofloat()
      canvas[$"sel{nShell}"] <- (s?.elap ?? 0.0).tofloat()
      canvas[$"sh{nShell}"] <- isHit
      if (!isHit && e > 0.0) {
        inFlightCnt++
        if (nearestEta < 0.0 || e < nearestEta)
          nearestEta = e
      }
      nShell++
    }
    canvas.shellCnt <- nShell

    let blocked = isBlockedArc(tr?.arcStatus ?? 0)
    let impact = (tr?.impactDeg ?? 0.0).tofloat()
    let dragFallback = docked ? mapInspDef.pos : defaultInspPos

    let header = {
      size = [FLEX, SIZE_TO_CONTENT]
      flow = FLOW_HORIZONTAL
      valign = ALIGN_CENTER
      gap = hdpx(5)
      children = [
        mkDragArea(dragWatch, dragFallback, INSP_W, hdpxi(340), [
          mkIcon("grip", C_INK4, hdpxi(11)),
          mkTxt("弹道", C_INK1, F_BODY),
          mkFlex(),
          blocked ? mkBadge("遮挡", "coral") : null,
          mkBadge($"落角 {floor(impact + 0.5).tointeger()}°", impact >= 28.0 ? "mint" : "cyan")
        ])
      ]
    }

    let viewport = {
      key = $"{pre}viewport"
      size = [FLEX, TRAJ_H]
      rendObj = ROBJ_BOX
      borderRadius = hdpx(7)
      fillColor = C_SCREEN
      borderColor = blocked ? C_CORAL_BD : C_HAIR
      borderWidth = hdpx(1)
      clipChildren = true
      transitions = BOX_TRANS
      children = canvas
    }

    let inFlight = inFlightCnt > 0
    let footer = mkStatRow([
      mkStat("射程", $"{fmtThousands((tr?.horizR ?? 0.0).tofloat())}m"),
      mkStat("飞行", format("%.1fs", (tr?.tof ?? 0.0).tofloat())),
      mkStat("仰角", format("%.1f°", (tr?.thetaDeg ?? 0.0).tofloat())),
      mkStat(inFlight ? $"在途 {inFlightCnt}" : "状态", inFlight ? (nearestEta >= 0.0 ? format("%.1fs", nearestEta) : "结算") : (nShell > 0 ? "结算" : "待发"), inFlight ? C_AMBER : C_INK2)
    ], hdpxi(24))

    return {
      watch = [trajState, showParabolaW]
      size = [INSP_W, SIZE_TO_CONTENT]
      children = mkPanel(docked ? "afcs_traj_panel_docked" : "afcs_traj_panel_floating", INSP_W, [header, viewport, footer])
    }
  }
}

let model3dFloating = mkModel3dPanel(false)
let model3dDocked = mkModel3dPanel(true)
let trajFloating = mkTrajPanel(false)
let trajDocked = mkTrajPanel(true)

function floatingRightColumn() {
  let show = isTankLive.get() && !isMmapOpenW.get() && hudOn.get() && !hudMinimized.get()
  return {
    watch = [isTankLive, isMmapOpenW, hudOn, hudMinimized, inspPos]
    size = FLEX
    children = show ? {
      key = "afcs_floating_right_stack"
      pos = inspPos.get()
      size = [INSP_W, SIZE_TO_CONTENT]
      flow = FLOW_VERTICAL
      gap = hdpx(8)
      children = [model3dFloating, trajFloating]
    } : null
  }
}

// =========================================================================
// M-map command overlay (minimal pill toolbar + draggable panels)
// =========================================================================
function buildZoneAndPathVectorLayer() {
  let z = zoneState.get()
  if (!(z?.mapValid ?? false))
    return { watch = zoneState }
  let det = z.mapHx * z.mapVz - z.mapHz * z.mapVx
  if (fabs(det) < 10.0)
    return { watch = zoneState }

  let toPct = function(wx, wz) {
    let dx = wx - z.mapOx
    let dz = wz - z.mapOz
    let u = ((dx * z.mapVz - dz * z.mapVx) / det) * 100.0
    let v = ((z.mapHx * dz - z.mapHz * dx) / det) * 100.0
    return [u, v]
  }

  let clearCmds = [[VECTOR_WIDTH, 0.0]]
  let nearCmds  = [[VECTOR_WIDTH, 0.0]]
  let pathCmds  = [[VECTOR_WIDTH, hdpx(2.4)], [VECTOR_COLOR, C_CYAN]]

  if (z.valid && z.zoneStr.len() == 400) {
    let cellM = z.spanM / 20.0
    let halfS = z.spanM * 0.5
    for (local r = 0; r < 20; r++) {
      let rowOffset = r * 20
      let wzTop = z.originZ + halfS - r * cellM
      let wzBot = wzTop - cellM
      for (local c = 0; c < 20; c++) {
        let ch = z.zoneStr[rowOffset + c]
        if (ch != 50 && ch != 49) continue
        let wxL = z.originX - halfS + c * cellM
        let wxR = wxL + cellM
        let p0 = toPct(wxL, wzTop)
        let p1 = toPct(wxR, wzTop)
        let p2 = toPct(wxR, wzBot)
        let p3 = toPct(wxL, wzBot)
        if (p0[0] < -8.0 && p2[0] < -8.0) continue
        if (p0[0] > 108.0 && p2[0] > 108.0) continue
        if (p0[1] < -8.0 && p2[1] < -8.0) continue
        if (p0[1] > 108.0 && p2[1] > 108.0) continue
        let poly = [VECTOR_POLY, p0[0], p0[1], p1[0], p1[1], p2[0], p2[1], p3[0], p3[1]]
        if (ch == 50) clearCmds.append(poly)
        else nearCmds.append(poly)
      }
    }
  }

  if (z.navActive && z.navPoints.len() >= 2) {
    let lineCmd = [VECTOR_LINE]
    foreach (pt in z.navPoints) {
      let uv = toPct(pt[0], pt[1])
      lineCmd.append(uv[0])
      lineCmd.append(uv[1])
    }
    pathCmds.append(lineCmd)
  }

  return {
    watch = zoneState
    size = FLEX
    children = [
      clearCmds.len() > 1 ? { size = FLEX, rendObj = ROBJ_VECTOR_CANVAS, color = pcol(64, 226, 164, 70), fillColor = pcol(64, 226, 164, 48), commands = clearCmds } : null,
      nearCmds.len() > 1 ? { size = FLEX, rendObj = ROBJ_VECTOR_CANVAS, color = pcol(255, 196, 84, 60), fillColor = pcol(255, 196, 84, 36), commands = nearCmds } : null,
      pathCmds.len() > 2 ? { size = FLEX, rendObj = ROBJ_VECTOR_CANVAS, color = C_CYAN, fillColor = C_TRANS, commands = pathCmds } : null
    ]
  }
}

let fnHotkeys = freeze([
  ["^F7", { ignoreConsumerCallback = true, inputPassive = true, action = @() eventbus_send("WTOFFLINE.afcs.toggleInspector", {}) }],
  ["^F8", { ignoreConsumerCallback = true, inputPassive = true, action = @() eventbus_send("WTOFFLINE.afcs.abortAll", {}) }],
  ["^F9", { ignoreConsumerCallback = true, inputPassive = true, action = @() eventbus_send("WTOFFLINE.afcs.toggleHud", {}) }],
  ["^F10", {
    ignoreConsumerCallback = true
    inputPassive = true
    action = @() eventbus_send("WTOFFLINE.afcs.toggleFireHotkey", { count = parseBurst(burstText.get()) })
  }]
])

function mkMapTopBar(mx, my, mw) {
  return function() {
    let p = hudState.get()?.panel
    let z = zoneState.get()
    let topBar = {
      key = "afcs_map_topbar"
      size = SIZE_TO_CONTENT
      rendObj = ROBJ_BOX
      borderRadius = hdpx(14)
      fillColor = isInVr ? C_GLASS_VR : C_GLASS
      borderColor = C_RIM
      borderWidth = hdpx(1)
      clipChildren = true
      transform = {}
      animations = REVEAL_ANIMS
      children = [
        {
          padding = [hdpx(3), hdpx(6), hdpx(3), hdpx(9)]
          flow = FLOW_HORIZONTAL
          valign = ALIGN_CENTER
          gap = hdpx(5)
          children = [
            mkLed(p != null ? consoleAccent(p) : C_INK3, hdpxi(6)),
            mkBtn("afcs_map_scan", "实时通视", @() eventbus_send("WTOFFLINE.afcs.toggleFeature", { feature = "liveScan" }), { active = p?.liveScan ?? false, tone = "mint", pad = [hdpx(2), hdpx(8)] }),
            (z.valid && z.hasBest) ? mkBtn("afcs_map_best", "最优阵位", @() eventbus_send("WTOFFLINE.afcs.goBestZone", {}), { active = true, tone = "mint", pad = [hdpx(2), hdpx(8)] }) : null,
            mkBtn("afcs_map_zone", "热区", @() eventbus_send("WTOFFLINE.afcs.requestZoneScan", {}), { tone = "cyan", pad = [hdpx(2), hdpx(8)] }),
            mkBtn("afcs_map_stop", "急停", @() eventbus_send("WTOFFLINE.afcs.abortAll", {}), { tone = "coral", pad = [hdpx(2), hdpx(8)] })
          ]
        }
      ]
    }
    return {
      watch = [hudState, zoneState]
      pos = [mx, my + hdpxi(6)]
      size = [mw - hdpxi(8), SIZE_TO_CONTENT]
      halign = ALIGN_RIGHT
      children = topBar
    }
  }
}

function mkDockedConsole(leftW, cPos) {
  return function() {
    let p = hudState.get()?.panel
    let isSettingsOpen = settingsOpen.get()
    return {
      watch = [hudState, settingsOpen]
      size = FLEX
      children = p != null
        ? buildConsole(p, leftW, true, cPos, mapConsolePos, mapConsoleDef.pos, isSettingsOpen)
        : null
    }
  }
}

function mkMmapGpuCanvas() {
  return function() {
    let c = canvasState.get()
    let canvas = {
      key = "afcs_mmap_gpu_canvas"
      size = FLEX
      rendObj = ROBJ_DAS_CANVAS
      script = getDasScriptByPath("%rGui/hud/offlineafcs_canvas.das")
      drawFunc = "draw_afcs_mmap"
      setupFunc = "setup_afcs_data"
      font = Fonts.very_tiny_text_hud
      fontSize = hdpxi(11)
      enabled = c?.enabled ?? true
      mapSpot = c?.mapSpot ?? true
      worldEsp = c?.worldEsp ?? true
      lockedEid = c?.lockedEid ?? 0
      aimActive = c?.aimActive ?? false
      navActive = c?.navActive ?? false
      fireMode = c?.fireMode ?? 0
      showAir = c?.showAir ?? true
      arcStatus = c?.arcStatus ?? 0
      aimValid = c?.aimValid ?? false
      aimX = c?.aimX ?? 0.0
      aimY = c?.aimY ?? 0.0
      aimZ = c?.aimZ ?? 0.0
      tgtSpdKmh = c?.tgtSpdKmh ?? 0.0
      hasBest = c?.hasBest ?? false
      bestX = c?.bestX ?? 0.0
      bestZ = c?.bestZ ?? 0.0
      navGoalX = c?.navGoalX ?? 0.0
      navGoalZ = c?.navGoalZ ?? 0.0
      impValid = c?.impValid ?? false
      impX = c?.impX ?? 0.0
      impY = c?.impY ?? 0.0
      impZ = c?.impZ ?? 0.0
      impAlongM = c?.impAlongM ?? 0.0
      impCrossM = c?.impCrossM ?? 0.0
      impHit = c?.impHit ?? false
      flySeq = c?.flySeq ?? 0
      flyCnt = c?.flyCnt ?? 0
      mapValid = c?.mapValid ?? false
      mapOx = c?.mapOx ?? 0.0
      mapOz = c?.mapOz ?? 0.0
      mapHx = c?.mapHx ?? 1.0
      mapHz = c?.mapHz ?? 0.0
      mapVx = c?.mapVx ?? 0.0
      mapVz = c?.mapVz ?? 1.0
    }
    let fCnt = (c?.flyCnt ?? 0).tointeger()
    let fList = c?.flyShells ?? []
    for (local i = 0; i < fCnt && i < fList.len() && i < 4; i++) {
      let s = fList[i]
      canvas[$"ff{i}"] <- (s?.frac ?? 0.0).tofloat()
      canvas[$"fr{i}"] <- (s?.rate ?? 0.0).tofloat()
      canvas[$"fox{i}"] <- (s?.ox ?? 0.0).tofloat()
      canvas[$"foz{i}"] <- (s?.oz ?? 0.0).tofloat()
      canvas[$"ftx{i}"] <- (s?.tx ?? 0.0).tofloat()
      canvas[$"ftz{i}"] <- (s?.tz ?? 0.0).tofloat()
      canvas[$"fe{i}"] <- (s?.eta ?? 0.0).tofloat()
      canvas[$"ftf{i}"] <- (s?.tof ?? 0.0).tofloat()
      canvas[$"fel{i}"] <- (s?.elap ?? 0.0).tofloat()
      canvas[$"fh{i}"] <- !!(s?.hit ?? false)
    }
    attachScanProps(canvas, c)
    attachExtraCanvasProps(canvas, c)
    return {
      watch = canvasState
      size = FLEX
      children = canvas
    }
  }
}

function mapOverlay() {
  let live = isTankInBattle.get()
  let box = isInRespawnWnd.get() ? (respawnMapBox.get() ?? tacticalMapBox.get()) : (tacticalMapBox.get() ?? respawnMapBox.get())

  local content = null
  if (live && enabledW.get() && box != null && box.size[0] >= 100 && box.size[1] >= 100) {
    let mx = box.pos[0]
    let my = box.pos[1]
    let mw = box.size[0]
    let mh = box.size[1]

    let handleMapPointer = function(evt) {
      let cur = get_mouse_cursor_pos()
      let u = (cur.x - mx).tofloat() / mw.tofloat()
      let v = (cur.y - my).tofloat() / mh.tofloat()
      if (u < 0.0 || u > 1.0 || v < 0.0 || v > 1.0) return
      if (cur.x >= mx + mw - hdpxi(280) && cur.y <= my + hdpxi(34)) return
      if (evt.button == 0)
        eventbus_send("WTOFFLINE.afcs.mapLeftClick", { u = u, v = v, mw = mw, mh = mh })
      else if (evt.button == 1)
        eventbus_send("WTOFFLINE.afcs.mapRightClick", { u = u, v = v })
    }

    let handleMapMove = function(evt) {
      if (!(evt?.hit ?? false)) {
        if (mapHoverThrottle.lastU >= 0.0) {
          mapHoverThrottle.lastU = -1.0
          mapHoverThrottle.lastV = -1.0
          eventbus_send("WTOFFLINE.afcs.mapHover", { u = -1.0, v = -1.0, mw = mw, mh = mh })
        }
        return
      }
      let now = get_time_msec()
      if (now - mapHoverThrottle.lastMs < 45) return
      let px = evt.x
      let py = evt.y
      if (px >= mx + mw - hdpxi(280) && py <= my + hdpxi(34)) {
        if (mapHoverThrottle.lastU >= 0.0) {
          mapHoverThrottle.lastU = -1.0
          mapHoverThrottle.lastV = -1.0
          mapHoverThrottle.lastMs = now
          eventbus_send("WTOFFLINE.afcs.mapHover", { u = -1.0, v = -1.0, mw = mw, mh = mh })
        }
        return
      }
      let u = (px - mx).tofloat() / mw.tofloat()
      let v = (py - my).tofloat() / mh.tofloat()
      if (u < 0.0 || u > 1.0 || v < 0.0 || v > 1.0) return
      if (fabs(u - mapHoverThrottle.lastU) < 0.002 && fabs(v - mapHoverThrottle.lastV) < 0.002)
        return
      mapHoverThrottle.lastMs = now
      mapHoverThrottle.lastU = u
      mapHoverThrottle.lastV = v
      eventbus_send("WTOFFLINE.afcs.mapHover", { u = u, v = v, mw = mw, mh = mh })
    }

    let handleMapHover = function(on) {
      if (!on && mapHoverThrottle.lastU >= 0.0) {
        mapHoverThrottle.lastU = -1.0
        mapHoverThrottle.lastV = -1.0
        eventbus_send("WTOFFLINE.afcs.mapHover", { u = -1.0, v = -1.0, mw = mw, mh = mh })
      }
    }

    let topBarWrap = mkMapTopBar(mx, my, mw)

    let leftW = isInRespawnWnd.get() ? hdpxi(256) : PANEL_W
    let leftX = isInRespawnWnd.get() ? hdpxi(10) : max(hdpxi(10), mx - PANEL_W - hdpxi(12))
    mapConsoleDef.pos = [leftX, my]
    let cPos = mapConsolePos.get() ?? mapConsoleDef.pos

    let dockedX = min(sw(100) - INSP_W - hdpxi(10), mx + mw + hdpxi(12))
    mapInspDef.pos = [dockedX, my]
    let iPos = mapInspPos.get() ?? mapInspDef.pos

    let dockedConsole = mkDockedConsole(leftW, cPos)
    let mmapGpuCanvas = mkMmapGpuCanvas()

    let dockedStack = {
      key = "afcs_map_right_stack"
      pos = iPos
      size = [INSP_W, SIZE_TO_CONTENT]
      flow = FLOW_VERTICAL
      gap = hdpx(8)
      children = [model3dDocked, trajDocked]
    }

    content = [
      {
        key = "afcs_mmap_box"
        pos = [mx, my]
        size = [mw, mh]
        clipChildren = true
        onAttach = function() {
          set_kb_focus(null)
          eventbus_send("WTOFFLINE.afcs.setMmapOpen", { open = true })
        }
        onDetach = function() {
          set_kb_focus(null)
          mapHoverThrottle.lastU = -1.0
          mapHoverThrottle.lastV = -1.0
          eventbus_send("WTOFFLINE.afcs.setMmapOpen", { open = false })
        }
        children = [
          buildZoneAndPathVectorLayer,
          mmapGpuCanvas,
          {
            key = "afcs_mmap_click_catcher"
            size = FLEX
            behavior = [Behaviors.Button, Behaviors.ProcessPointingInput]
            stopMouse = false
            eventPassThrough = true
            skipDirPadNav = true
            onClick = handleMapPointer
            onPointerMove = handleMapMove
            onHover = handleMapHover
          }
        ]
      },
      topBarWrap,
      dockedConsole,
      dockedStack
    ]
  }

  return {
    watch = [isTankInBattle, isInRespawnWnd, tacticalMapBox, respawnMapBox, enabledW, mapConsolePos, mapInspPos]
    size = FLEX
    children = content
  }
}

let hotkeysNode = @() {
  key = "afcs_passive_hotkeys"
  watch = isTankInBattle
  hotkeys = isTankInBattle.get() ? fnHotkeys : []
}

let rootView = {
  size = FLEX
  children = [
    afcsWorldCanvas,
    hotkeysNode,
    afcsHudConsole,
    floatingRightColumn
  ]
}

return { rootView, mapOverlay }
