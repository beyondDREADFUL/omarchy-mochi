import QtQuick
import "pet" as Pet

// The motion with what surrounds it: the widget's wiring and the part of the
// native helper that decides whether "moving" and "still" are sent at all.
QtObject {
  id: root
  property var poses: []
  property int count: 0
  property var trouble: []
  property var events: []
  property int blinks: 0
  property bool track: false
  property bool helperMoving: false
  property bool helperBored: false

  readonly property Item motion: Pet.OmiWinkMotion {
    id: m
    useHelper: true
    onActiveChanged: root.syncTrack()
    onReactingChanged: { root.events.push("reacting " + reacting); root.syncTrack() }
    onHoveredChanged: root.syncTrack()
    onPosed: p => { root.syncTrack(); root.take(p) }
    onBored: { root.events.push("bored"); root.helperBored = true }
    onBlinked: loops => { ++root.blinks; if (loops !== 1 && loops !== 2) root.trouble.push("blink " + loops) }
    onBondChangedByUser: v => { root.events.push("bond " + v); if (!(v >= 0 && v <= 1)) root.trouble.push("bond " + v) }
  }

  function syncTrack() {
    track = m.active && !m.hovered && !m.reacting
    if (!track) helperMoving = helperBored = false
  }

  readonly property var limits: ({x:1.7, y:1.7, turn:20, lean:1.7, lift:1.7, look:1.7, stretch:1.7, wink:1.7,
    smile:1.7, lids:1.7, spark:1.7, bubbles:1.7})
  readonly property var props: ["blush", "heart", "zzz", "note", "bang", "mouth"]
  function wrong(p) {
    for (const k in p) {
      const v = p[k]
      if (k === "peek") continue
      if (typeof v !== "number" || !isFinite(v)) return k + "=" + v
      if (k === "ms") { if (v < 100 && v !== 0 || v > 15000) return "ms " + v }
      else if (k === "slow") { if (v <= 0 || v > 10) return "slow " + v }
      else if (props.indexOf(k) >= 0) { if (v < 0 || v > 1) return k + "=" + v }
      else if (limits[k] === undefined) return "unknown " + k
      else if (Math.abs(v) > limits[k]) return k + "=" + v
    }
    return ""
  }
  function take(p) {
    ++count
    if (poses.length < 400) poses.push(p)
    const w = wrong(p)
    if (w) trouble.push(m.mode + "/" + m.doing + ": " + w)
    for (const k of ["gazeX", "gazeY", "tilt", "shiftX", "shiftY", "expression", "pulse", "wink", "smile", "lids",
        "spark", "bubbles", "blush", "heart", "zzz", "note", "bang", "mouth"])
      if (!isFinite(m[k])) trouble.push("channel " + k + "=" + m[k])
  }

  // The real pointer.
  function moves() {
    if (!track || helperMoving) return
    helperMoving = true
    helperBored = false
    m.trackingStarted()
  }
  function stops(x, y) {
    if (!helperMoving) return
    helperMoving = false
    m.trackingStopped(x, y)
  }

  function soonest() {
    const at = Math.min(m.dueAt || Infinity, m.blinkAt || Infinity, m.wanderAt || Infinity)
    return at === Infinity ? 0 : at
  }
  // To the next thing it planned. False if there is none.
  function next() {
    const at = soonest()
    if (!at) return false
    m.clockOffset += Math.max(0, at - m.now()) + 0.5
    return true
  }
  // Everything planned within so many ms.
  function pass(ms) {
    const end = m.now() + ms
    for (let i = 0; i < 100000; ++i) {
      const at = soonest()
      if (!at || at > end) break
      next()
    }
    if (m.now() < end) m.clockOffset += end - m.now()
  }
  // To the end of the clip.
  function finish() {
    let i = 0
    while (m.doing !== "" && i++ < 400 && next()) {}
    return m.doing === ""
  }

  // Why it could be stuck, or "".
  function stuck() {
    if (!m.active) return m.dueAt || m.blinkAt || m.wanderAt || m.reacting || m.asleep ? "busy while off" : ""
    if (m.moving && m.useHelper) {
      if (!helperMoving) return "waits for a still that never comes"
    } else if (!m.dueAt) return "nothing planned in " + m.mode
    if (m.dueAt > m.now() + 90000) return "planned too far ahead"
    if (m.asleep !== !m.blinkAt) return "blinking and asleep disagree"
    if (m.wanderAt && !m.resting) return "looks around during " + m.mode + "/" + m.doing
    if (m.asleep && m.interested) return "asleep and interested"
    if (m.useHelper && track && !m.interested && !m.asleep && !helperBored) return "the helper does not know it is bored"
    if (m.doing === "" && ["follow", "idle", "asleep"].indexOf(m.mode) < 0) return m.mode + " without a clip"
    return ""
  }
}
