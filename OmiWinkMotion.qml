import QtQuick
import qs.Commons

// What the face does and when. It keeps one mode at a time and one deadline
// for it, so nothing can be left half done: every clip ends in settle().
Item {
  id: root
  visible: false

  property bool active: false
  // The native helper eases and draws, so only targets are kept.
  property bool useHelper: false
  property string personality: "normal"
  property real attentionSeconds: 3
  property real sleepMinutes: 1
  property bool musicPlaying: false
  property bool hovered: false
  property real bond: 0

  signal posed(var p)
  signal blinked(int loops)
  signal bored()
  signal bondChangedByUser(real value)

  // Tests move the clock and seed the dice.
  property real clockOffset: 0
  property int hourOverride: -1
  property var random: Math.random
  function now() { return Date.now() + clockOffset }

  // ---------------------------------------------------------------- state

  readonly property var ranks: ({
    held: 9, dizzy: 8, click: 7, treat: 7, party: 7, pet: 7, shake: 6, rush: 6, wake: 6,
    greet: 5, scroll: 4, follow: 3, music: 2, idle: 1, asleep: 0
  })
  property string mode: "follow"
  // The clip that plays, "" at rest.
  property string doing: ""
  readonly property bool reacting: ranks[mode] > ranks.follow
  readonly property bool asleep: mode === "asleep"
  readonly property bool held: mode === "held"
  // Attention. While interested the eyes rest on the pointer. About three
  // seconds after it stops interest fades, and they wander from one thing beside
  // it to the next until it moves again: resting straight ahead is a stare.
  property bool interested: true
  // The pointer is on its way; "still" or, without the helper, a pause ends it.
  property bool moving: false
  property bool justBored: false
  property bool falling: false
  property var frames: []
  property int step: 0
  // What a press on a dizzy face put on hold.
  property var tail: null
  property var last: ({})

  // Deadlines on the now() clock, 0 when there is none.
  property real dueAt: 0
  property real blinkAt: 0
  // When resting eyes move on.
  property real wanderAt: 0

  property real lastActivity: 0
  // Someone is at the computer, if only typing. Keeps it awake.
  property bool userActive: false
  property real sleptAt: 0
  onUserActiveChanged: {
    lastActivity = now()
    if (!active || !userActive) return
    if (asleep) wakeUp()
    // Typing, say: wide awake at once, without a look at the pointer.
    else if (falling || doing === "yawn" || doing === "nodoff") { falling = false; settle() }
    else if (resting && (last.lids || 0) > (restPose().lids || 0)) { pose(restPose()); arm() }
  }
  property real lastMove: 0
  property real perkUntil: 0
  // Slows the eyes down for one beat.
  property real slow: 1
  // Where the pointer is from the face, -1 to 1 each way.
  property real lookX: 0
  property real lookY: 0

  property real gazeX: 0
  property real gazeY: 0
  property real tilt: 0
  property real shiftX: 0
  property real shiftY: 0
  property real expression: 0
  property real pulse: 0
  property real wink: 0
  property real blinkProgress: 0
  property real smile: 0
  property real lids: 0
  property real spark: 0
  property real bubbles: 0
  // Only the helper draws these.
  property real blush: 0
  property real heart: 0
  property real zzz: 0
  property real note: 0
  property real bang: 0
  property real mouth: 0

  // ---------------------------------------------------------------- poses

  // Whether a beat leaves the eyes on the pointer. `peek` does so even
  // without interest.
  function watches(p) {
    return active && (p.peek === true || (interested && p.x === undefined && p.y === undefined))
  }

  function assign(p) {
    const free = watches(p)
    last = p
    slow = p.slow || 1
    gazeX = free ? lookX : p.x || 0
    gazeY = free ? lookY : p.y || 0
    tilt = p.turn || 0
    shiftX = p.lean || 0
    shiftY = p.lift || 0
    expression = p.look || 0
    pulse = p.stretch || 0
    wink = p.wink || 0
    smile = p.smile || 0
    lids = p.lids || 0
    spark = p.spark || 0
    bubbles = p.bubbles || 0
    blush = p.blush || 0
    heart = p.heart || 0
    zzz = p.zzz || 0
    note = p.note || 0
    bang = p.bang || 0
    mouth = p.mouth || 0
  }

  // Each beat replaces all pose targets. Behaviors retarget from the live pose.
  function pose(p) {
    assign(p)
    if (useHelper) posed(p)
  }

  function currentPose() { return last }

  // Late at night the lids hang a little, once nothing holds its attention.
  // The eyes are never straight ahead then.
  readonly property var spots: [[-0.75, 0.35], [0.8, 0.1], [0.55, 0.65], [-0.85, -0.1], [-0.4, 0.75], [0.7, -0.45]]
  property int spot: 0
  function restPose() {
    const p = !interested && night() ? {lids: 0.22} : {}
    if (!interested && drowsy() > 0) p.lids = Math.max(p.lids || 0, 0.28 + 0.34 * drowsy())
    if (interested) return p
    return Object.assign(p, {x: spots[spot][0], y: spots[spot][1], turn: 4 * spots[spot][0], slow: 1.6})
  }
  readonly property bool resting: active && mode === "idle" && doing === ""

  // On to another spot, never the same one twice.
  function wander() {
    wanderAt = 0
    if (!resting) return
    spot = (spot + 1 + Math.floor(random() * (spots.length - 1))) % spots.length
    pose(restPose())
    wanderAt = now() + (3000 + Math.floor(random() * 3000)) * (unseen() ? 2 : 1)
  }

  // How near sleep it is, 0 to 1: the lids sink over the last half of the wait,
  // half a minute at most.
  function sleepLimit() { return sleepMinutes * 60000 * (night() ? 0.5 : 1) }
  function drowsy() {
    const limit = sleepLimit()
    if (!(limit > 0) || userActive) return 0
    const span = Math.min(30000, limit / 2)
    return Math.max(0, Math.min(1, (now() - lastActivity - limit + span) / span))
  }
  // It yawned already, so it only nods off.
  property bool yawned: false

  // ------------------------------------------------------------ scheduling

  function due(ms) {
    dueAt = now() + ms
    arm()
  }

  function arm() {
    const t = now()
    // No wait is this long, so the wall clock was set back.
    if (dueAt > t + 90000) dueAt = t + 1000
    if (blinkAt > t + 90000) blinkAt = t + 1000
    if (wanderAt > t + 90000) wanderAt = t + 1000
    const next = Math.min(dueAt || Infinity, blinkAt || Infinity, wanderAt || Infinity)
    if (next === Infinity) { clock.stop(); return }
    clock.interval = Math.max(1, Math.ceil(next - t))
    clock.restart()
  }

  function pump() {
    if (!active) return
    const t = now()
    if (blinkAt && t >= blinkAt) maybeBlink()
    if (dueAt && t >= dueAt) {
      dueAt = 0
      advance()
    }
    if (wanderAt && t >= wanderAt) wander()
    arm()
  }
  onClockOffsetChanged: pump()
  Timer { id: clock; onTriggered: root.pump() }

  function advance() {
    if (mode === "held") release()
    else if (doing !== "") nextBeat()
    else if (moving) settle()
    else if (asleep) snore()
    else if (interested) loseInterest()
    else improvise()
  }

  function maybeBlink() {
    if (Math.abs(wink) < 0.1 && smile < 0.1 && lids < 0.3) {
      const loops = random() < 0.16 ? 2 : 1
      if (useHelper) blinked(loops)
      else {
        blink.loops = loops
        blink.start()
      }
    }
    blinkAt = now() + (3600 + Math.floor(random() * 4400)) * (unseen() ? 2 : 1)
  }

  // --------------------------------------------------------- state machine

  function outranked(m) { return !active || ranks[m] < ranks[mode] }

  // The only way in. A lower mode never interrupts a higher one.
  function enter(m, name, clip) {
    if (outranked(m)) return false
    begin(m, name, clip)
    return true
  }

  function begin(m, name, clip) {
    tail = null
    falling = false
    moving = false
    wanderAt = 0
    if (m === "asleep") blinkAt = 0
    else if (!blinkAt) blinkAt = now() + 2800
    frames = clip
    step = 0
    doing = name
    // Before the pose: `reacting` makes the widget stop the helper's own
    // following first.
    mode = m
    nextBeat()
  }

  function nextBeat() {
    if (!active) return
    if (step >= frames.length && !(mode === "pet" && morePetting())) {
      settle()
      return
    }
    const p = frames[step++]
    pose(p)
    due(p.ms)
  }

  // The only way out: back to watching, idling or sleeping.
  function settle() {
    if (!active) return
    const reaction = reacting
    const wasMusic = mode === "music"
    const toSleep = falling || asleep
    doing = ""
    frames = []
    step = 0
    tail = null
    falling = false
    moving = false
    wanderAt = 0
    startled = false
    shareBond()
    if (toSleep) {
      interested = false
      blinkAt = 0
      mode = "asleep"
      if (last !== sleepPose) pose(sleepPose)
      due(20000 + random() * 10000)
      return
    }
    if (reaction && (hovered || now() - lastMove < attentionSeconds * 1000)) interested = true
    mode = interested ? "follow" : "idle"
    // The helper forgot this while it was not tracking.
    if (reaction && !interested) bored()
    if (reaction && scrollMissed && now() - scrollMissedAt < 500) {
      const delta = scrollMissed
      scrollMissed = 0
      scrolled(delta)
      return
    }
    if (resting) wander()
    else pose(restPose())
    rest(wasMusic ? 1.4 : 1)
  }

  function rest(stretch) {
    if (interested) {
      // Counted from 650 ms after the pointer stopped.
      due(Math.max(300, attentionSeconds * 1000 - 950) + Math.floor(random() * 700))
      return
    }
    due(justBored ? 2000 + Math.floor(random() * 3000)
      : (6000 + Math.floor(random() * 7500)) * (unseen() ? 2.5 : 1) * pace() * (stretch || 1))
    justBored = false
  }

  // Someone is there.
  function touch(pointer) {
    lastActivity = now()
    if (pointer) lastMove = lastActivity
  }

  function pay() {
    touch(true)
    interested = true
  }

  // ------------------------------------------------------------ personality

  readonly property real temper: personality === "calm" ? -0.25 : personality === "lively" ? 0.25 : 0
  // Rises when played with and sinks back to 0.3 over some minutes.
  property real energyWas: 0.3
  property real energySince: 0
  function energy() {
    const minutes = Math.max(0, now() - energySince) / 60000
    return 0.3 + (energyWas - 0.3) * Math.pow(0.5, minutes / 3)
  }
  function excite(by) {
    energyWas = Math.min(1, energy() + by)
    energySince = now()
  }

  function night() {
    const hour = hourOverride >= 0 ? hourOverride : new Date(now()).getHours()
    return hour >= 23 || hour < 6
  }

  // 0 calm to 1 lively: which clips suit it now.
  function mood() {
    return Math.max(0, Math.min(1, energy() + temper - (night() ? 0.25 : 0)))
  }

  // Longer pauses when calm.
  // Nobody has touched anything for a while, so it keeps quieter.
  function unseen() { return !userActive && now() - lastActivity > 120000 }

  function pace() {
    return (1.5 - mood()) * (personality === "calm" ? 1.4 : personality === "lively" ? 0.75 : 1)
  }

  // Grows ever more slowly, and is only reported in steps worth saving.
  property real fondness: 0
  property real fondnessShared: 0
  onBondChanged: takeBond()
  function takeBond() {
    fondness = Math.max(0, Math.min(1, Number(bond) || 0))
    fondnessShared = fondness
  }
  function endear(by) { fondness += by * (1 - fondness) }
  function shareBond() {
    if (fondness - fondnessShared < 0.01) return
    fondness = Math.round(fondness * 1000) / 1000
    fondnessShared = fondness
    bondChangedByUser(fondness)
  }

  // ---------------------------------------------------------------- pointer

  // The helper follows the pointer by itself and reports when that starts.
  function trackingStarted() {
    if (!active) return
    touch(true)
    excite(0.01)
    if (asleep) { wakeUp(); return }
    if (reacting || hovered) return
    watch()
    // The helper set its own pose; nothing is sent.
    assign({})
    dueAt = 0
    arm()
  }

  function trackingStopped(lx, ly) {
    if (isFinite(lx) && isFinite(ly)) {
      lookX = lx
      lookY = ly
    }
    if (!active) return
    touch(true)
    if (moving) settle()
  }

  // Looks at the pointer again, for as long as attention lasts.
  function attend() {
    interested = true
    falling = false
    settle()
  }

  // Drops whatever idle clip plays and turns to the pointer.
  function watch() {
    interested = true
    doing = ""
    frames = []
    step = 0
    falling = false
    mode = "follow"
    moving = true
    wanderAt = 0
  }

  // Without the helper. dx, dy: from the face to the pointer.
  function cursorMoved(dx, dy) {
    const r = Math.max(60, Math.sqrt(dx*dx + dy*dy))
    if (!isFinite(r)) return
    lookX = dx / r
    lookY = dy / r
    if (!active) return
    touch(true)
    if (asleep) { wakeUp(); return }
    if (reacting || hovered) return
    if (!interested) perkUntil = now() + 220
    const perk = now() < perkUntil
    watch()
    pose({x:dx/r, y:dy/r, turn:4*dx/r, lean:0.6*dx/r,
          look:perk ? 0.9 : 0, stretch:perk ? 0.7 : 0, lift:perk ? -0.8 : 0})
    due(650)
  }

  onHoveredChanged: {
    strokes = [null, null]
    stirred = null
    contented = false
    if (!active) return
    touch(true)
    if (hovered) {
      // The helper stops tracking now, so its "still" may never come.
      if (moving) { moving = false; rest() }
    } else if (asleep) wakeUp()
    else if (!reacting) attend()
  }

  onUseHelperChanged: if (active && moving) settle()

  // Fast shaking and racing at the face, told by the helper.
  function shaken() {
    if (outranked("shake")) return
    pay()
    excite(0.15)
    enter("shake", "shake", shakeClip())
  }

  function rushed() {
    if (outranked("rush")) return
    pay()
    excite(0.15)
    enter("rush", "rush", rushClip())
  }

  function wakeUp() {
    interested = true
    enter("wake", "wake", wakeClip())
  }

  // ------------------------------------------------------- hover and buttons

  property int greeting: 0
  function greet() {
    if (!active) return
    touch(true)
    if (asleep) { wakeUp(); return }
    if (outranked("greet")) return
    interested = true
    excite(0.05)
    let clip = greetings()[greeting]
    greeting = (greeting + 1) % 4
    if (random() < 0.08 + 0.6 * fondness)
      clip = clip.map(p => Object.assign({blush: 0.8}, p))
        .concat([{smile:1, blush:1, heart:1, ms:620}])
    enter("greet", "greet", clip)
  }

  // Squashed for as long as a mouse button is down on the face.
  function press() {
    if (!active || held) return
    const rolling = mode === "dizzy" ? frames.slice(step) : null
    const drowsy = asleep
    pay()
    begin("held", "press", [{y:0.3, lids:0.4, lift:1.3, stretch:-1.3, ms:15000}])
    tail = rolling
    startled = drowsy
  }
  // Pressed awake; the click that follows makes it jump.
  property bool startled: false

  // A click plays its reaction instead; this is for a press that became a
  // drag. Also called after 15 s, in case nobody told us.
  function release() {
    if (!letGo()) return
    if (held) settle()
  }

  // Ends a press. False if that brought the dizziness back.
  function letGo() {
    if (!held || !tail) return true
    begin("dizzy", "dizzy", tail)
    return false
  }

  // A press only leads up to its click, so it does not outrank it.
  function clicked(m) {
    if (!active || !letGo()) return false
    if (!held && outranked(m)) return false
    if (asleep) startled = true
    pay()
    return true
  }

  function answer(m, name, clip) {
    startled = false
    begin(m, name, clip)
  }

  property int poked: 0
  property int pokeStreak: 0
  property real lastPoke: 0
  function poke() {
    if (!clicked("click")) return
    const t = now()
    pokeStreak = t - lastPoke < 900 ? pokeStreak + 1 : 1
    lastPoke = t
    excite(0.12)
    if (pokeStreak >= 5) {
      pokeStreak = 0
      answer("dizzy", "dizzy", dizzyClip())
      return
    }
    // Hammering on it does not make friends.
    if (pokeStreak < 3) endear(0.002)
    if (startled) {
      answer("click", "jolt", joltClip())
      return
    }
    answer("click", clickNames[poked], clicks()[poked])
    poked = (poked + 1) % clickNames.length
  }

  property int fed: 0
  property real lastTreat: 0
  function treat() {
    if (!clicked("treat")) return
    const t = now()
    fed = Math.max(0, fed - Math.floor((t - lastTreat) / 15000)) + 1
    lastTreat = t
    if (fed > 5) {
      fed = 5
      answer("treat", "full", fullClip())
      return
    }
    excite(0.1)
    endear(0.004)
    answer("treat", "treat", treatClip())
  }

  function party() {
    if (!clicked("party")) return
    excite(0.35)
    endear(0.002)
    answer("party", "party", partyClip())
  }

  // One nudge per burst of wheel events: more of them push it further, and
  // hold it there, but do not start over.
  property real scrollSum: 0
  property int scrollForce: 0
  property real scrollPosedAt: 0
  property real scrollMissed: 0
  property real scrollMissedAt: 0
  function scrolled(delta) {
    if (!active || !isFinite(delta) || !delta) return
    touch(true)
    if (asleep) { wakeUp(); return }
    if (outranked("scroll")) {
      scrollMissed = delta
      scrollMissedAt = now()
      return
    }
    const before = mode === "scroll" ? scrollSum : 0
    const turned = before * delta < 0
    const fresh = before !== 0 && Math.abs(now() - scrollPosedAt) < 90
    if (!before) excite(0.04)
    if (!turned || !fresh)
      scrollSum = Math.max(-3, Math.min(3, (turned ? 0 : before) + Math.max(-1, Math.min(1, delta / 120))))
    const force = Math.ceil(Math.abs(scrollSum))
    if (fresh || (before && !turned && step === 1 && force === scrollForce)) {
      due(230)
      return
    }
    scrollForce = force
    scrollPosedAt = now()
    interested = true
    enter("scroll", delta > 0 ? "scrollUp" : "scrollDown", scrollClip(delta > 0, force))
  }

  // Rubbing: the pointer turning round again and again on the face.
  property var strokes: [null, null]
  property real petUntil: 0
  property var stirred: null
  property bool contented: false
  function petMove(x, y) {
    if (!active || !hovered || !isFinite(x) || !isFinite(y)) return
    const t = now()
    touch(true)
    if (asleep) { wakeUp(); return }
    if (held) return
    const at = [x, y]
    // Looks up when the pointer stirs on it.
    if (!stirred || Math.abs(x - stirred[0]) + Math.abs(y - stirred[1]) >= 4) {
      const first = !stirred
      stirred = at
      if (!first && !reacting) {
        if (interested) rest()
        else attend()
      }
    }
    for (let i = 0; i < 2; ++i) {
      const s = strokes[i]
      if (!s) { strokes[i] = {far: at[i], way: 0, turns: []}; continue }
      const gone = at[i] - s.far
      if (s.way * gone > 0) s.far = at[i]
      // Less than 4 px is an unsteady hand.
      else if (Math.abs(gone) >= 4) {
        if (s.way) {
          s.turns = s.turns.filter(when => t - when < 1500 && when <= t).concat([t])
          if (mode === "pet") petUntil = t + 800
        }
        s.way = gone > 0 ? 1 : -1
        s.far = at[i]
        // Noise next to a click or a treat, which goes first.
        if (s.turns.length >= 3 && ranks[mode] < ranks.pet) {
          petUntil = t + 800
          interested = true
          excite(0.05)
          enter("pet", "pet", petClip())
        }
      }
    }
  }

  // At the end of a round: another one, or a last happy moment.
  function morePetting() {
    const more = now() < petUntil
    if (!more && doing === "petted") return false
    if (more) excite(0.03)
    endear(0.003)
    frames = more ? petClip() : [{smile:1, blush:0.7, lift:-0.4, ms:480}, {look:0.4, blush:0.4, ms:260}]
    doing = more ? "pet" : "petted"
    step = 0
    return true
  }

  // ------------------------------------------------------------------ music

  property real musicChanged: 0
  property real musicNews: 0
  onMusicPlayingChanged: {
    const t = now()
    // Between two tracks it stops for a moment.
    const flicker = musicChanged && t - musicChanged >= 0 && t - musicChanged < 10000
    musicChanged = t
    if (!active) return
    if (!musicPlaying) {
      musicNews = 0
      if (mode === "music") settle()
    } else if (!flicker) {
      if (asleep) enter("asleep", "sleepyMusic", drowsyMusicClip())
      else if (!enter("music", "music", musicClip())) musicNews = t
    }
  }

  // ------------------------------------------------------------------- idle

  function loseInterest() {
    interested = false
    justBored = true
    // First, so that the helper has it before anything moves.
    mode = "idle"
    bored()
    if (hovered && !contented) {
      contented = true
      enter("idle", "content", contentClip())
      return
    }
    const clips = exits()
    enter("idle", "exit", clips[Math.floor(random() * clips.length)])
  }

  // Not repeated soon.
  property var recent: []
  function improvise() {
    const limit = sleepLimit()
    if (userActive || lastActivity > now()) lastActivity = now()
    if (limit > 0 && now() - lastActivity >= limit) { fallAsleep(); return }
    if (drowsy() > 0) {
      if (!yawned) {
        yawned = true
        enter("idle", "yawn", yawnClip().concat([{lids:0.3, ms:280}]))
      } else enter("idle", "nodoff", nodOffClip())
      return
    }
    yawned = false
    if (musicPlaying) {
      const news = musicNews && now() - musicNews < 30000
      musicNews = 0
      if (news) { enter("music", "music", musicClip()); return }
      if (random() < 0.45) {
        const sways = swayClips()
        enter("music", "sway", sways[Math.floor(random() * sways.length)])
        return
      }
    }
    // Now and then, a quick look at what the pointer is up to.
    if (random() < 0.17) {
      enter("idle", "peek", [{peek:true, ms:650}, {peek:true, look:0.5, ms:450}])
      return
    }
    const clips = repertoire(random() < 0.5 ? -1 : 1).filter(c => recent.indexOf(c.name) < 0)
    const late = night(), m = mood()
    const weights = clips.map(c => Math.max(0.1, 1 - 1.5 * Math.abs(c.mood - m))
      * (late && c.sleepy ? 4 : 1) * (c.fond ? 0.5 + 1.5 * fondness : 1))
    let dart = random() * weights.reduce((sum, w) => sum + w, 0)
    let pick = 0
    while (pick < clips.length - 1 && (dart -= weights[pick]) > 0) ++pick
    recent = recent.concat([clips[pick].name]).slice(-10)
    enter("idle", clips[pick].name, clips[pick].clip)
  }

  function fallAsleep() {
    sleptAt = now()
    enter("idle", "sleep", (yawned ? [] : yawnClip()).concat([{lids:0.5, y:0.4, lift:0.4, ms:520}, {lids:0.25, ms:300},
      {lids:0.8, y:0.5, turn:-5, lift:0.8, ms:600}]))
    yawned = false
    falling = true
  }

  readonly property var sleepPose: ({y:0.5, lids:1, turn:-9, lift:1.1, ms:400})
  function snore() {
    // Now and then one sleepy look around instead.
    if (random() < 0.25) {
      const side = random() < 0.5 ? -1 : 1
      enter("asleep", "drowse", [{x:0.7*side, y:0.3, lids:0.4, turn:-5, lift:0.8, slow:1.6, ms:1100}, sleepPose])
      return
    }
    enter("asleep", "snore", [Object.assign({}, sleepPose, {zzz:1, stretch:0.5, ms:1500}), sleepPose])
  }

  // ------------------------------------------------------------------- IPC

  readonly property var clickNames: ["hop", "giggle", "startle", "cheeky"]
  readonly property var reactionNames: ["greet", "poke"].concat(clickNames, ["jolt", "dizzy", "pet", "treat",
    "full", "party", "scrollUp", "scrollDown", "shake", "rush", "content", "music", "sway", "sleep", "nodoff", "wake"])
  // Also accepted by react().
  readonly property var idleNames: repertoire(1).map(c => c.name)

  function react(name) {
    if (!active) return false
    const click = clickNames.indexOf(name)
    const clip = name === "greet" ? ["greet", greetings()[0]]
      : click >= 0 ? ["click", clicks()[click]]
      : name === "poke" ? ["click", clicks()[poked]]
      : name === "jolt" ? ["click", joltClip()]
      : name === "dizzy" ? ["dizzy", dizzyClip()]
      : name === "pet" ? ["pet", petClip()]
      : name === "treat" ? ["treat", treatClip()]
      : name === "full" ? ["treat", fullClip()]
      : name === "party" ? ["party", partyClip()]
      : name === "scrollUp" ? ["scroll", scrollClip(true, 2)]
      : name === "scrollDown" ? ["scroll", scrollClip(false, 2)]
      : name === "shake" ? ["shake", shakeClip()]
      : name === "rush" ? ["rush", rushClip()]
      : name === "wake" ? ["wake", wakeClip()]
      // Asked for, so it goes on when the pointer moves.
      : name === "content" ? ["greet", contentClip()] : null
    if (clip) {
      if (outranked(clip[0])) return false
      touch(false)
      if (name === "poke") poked = (poked + 1) % clickNames.length
      if (name === "pet") petUntil = 0
      if (name.startsWith("scroll")) scrollSum = 0
      return enter(clip[0], name, clip[1])
    }
    // The rest gives way to a moving pointer, and has to take its eyes off it.
    const idle = repertoire(random() < 0.5 ? -1 : 1).find(c => c.name === name)
    if (reacting || moving || !(idle || name === "sleep" || name === "music" || name === "sway" || name === "nodoff")) return false
    if (idle && mode === "music") return false
    if (name === "sleep" && asleep) return true
    if (name !== "sleep") touch(false)
    if (interested) {
      interested = false
      bored()
    }
    mode = "idle"
    if (name === "sleep") fallAsleep()
    else if (name === "nodoff") enter("idle", name, nodOffClip())
    else if (name === "music") enter("music", name, musicClip())
    else if (name === "sway") enter("music", name, swayClips()[0])
    else enter("idle", name, idle.clip)
    return true
  }

  // ----------------------------------------------------------------- on/off

  onActiveChanged: {
    doing = ""
    frames = []
    step = 0
    tail = null
    falling = false
    moving = false
    startled = false
    interested = true
    musicNews = 0
    strokes = [null, null]
    mode = "follow"
    if (active) {
      touch(false)
      blinkAt = now() + 2800
      pose({})
      rest()
    } else {
      dueAt = 0
      blinkAt = 0
      wanderAt = 0
      clock.stop()
      blink.stop()
      blinkProgress = 0
      pose({})
    }
  }

  // ------------------------------------------------------------------ clips
  // Accents and props sit at the upper right, so clips with them do not
  // mirror. Without x and y the eyes stay on the pointer, or straight ahead.

  function exits() {
    const away = lookX > 0 ? -1 : 1
    return [
      // Lids droop while watching, a blink, and the eyes are elsewhere.
      [{peek:true, lids:0.4, ms:480}, {x:0, lids:1, ms:210}],
      // Drift off with a small sigh.
      [{x:0, slow:5, ms:620}, {lift:0.7, stretch:-0.5, lids:0.25, ms:380}],
      // Something over there is more interesting.
      [{x:0.8*away, y:-0.15, turn:4*away, slow:1.6, ms:900}, {x:0.5*away, y:0.4, slow:2.5, ms:300}]
    ]
  }

  function greetings() {
    return [
      [{look:1,stretch:1,turn:-7,ms:420},{wink:1,turn:-7,ms:220}],
      [{lift:-1,look:1,ms:240},{smile:1,spark:1,ms:520}],
      [{turn:10,smile:1,ms:320},{turn:-9,smile:1,ms:330}],
      [{lids:1,lift:1,ms:240},{look:1,lift:-0.7,ms:240},{wink:-1,ms:270}]
    ]
  }

  function clicks() {
    return [
      // Happy hop, giggle, startled double blink, cheeky wink.
      [{lift:-1.65, look:1, stretch:1, ms:210}, {lift:0.8, stretch:-0.8, smile:1, ms:180},
       {smile:1, spark:1, ms:600}],
      [{smile:1, turn:-11, lift:-1, ms:160}, {smile:1, turn:11, lift:0.6, ms:160},
       {smile:1, turn:-9, lift:-1, ms:160}, {smile:1, turn:9, lift:0.6, ms:160}, {smile:1, ms:380}],
      [{look:1, stretch:1, lift:-1.4, ms:380}, {look:1, lids:1, ms:170}, {look:0.8, ms:180},
       {lids:1, ms:170}, {smile:1, turn:6, ms:480}],
      [{wink:1, turn:-12, lift:0.6, ms:220}, {wink:1, turn:-12, spark:1, ms:520}, {smile:1, ms:300}]
    ]
  }

  // Too much: the eyes roll, it sits down for a moment and shakes it off.
  function dizzyClip() {
    const spin = []
    for (let i = 0; i < 14; ++i) {
      const a = i * Math.PI / 3
      spin.push({x:Math.cos(a), y:Math.sin(a), turn:9*Math.sin(a), lean:Math.cos(a), look:0.4, ms:105})
    }
    return spin.concat([{lids:1, turn:-9, lift:1.2, bubbles:1, ms:900},
      {lids:0.5, turn:10, ms:170}, {lids:0.5, turn:-10, ms:170}, {turn:6, ms:150}, {look:0.8, stretch:0.6, ms:320}])
  }

  // Poked awake.
  function joltClip() {
    return [{lift:-1.65, look:1, stretch:1.2, bang:1, mouth:0.7, ms:340}, {lift:0.7, look:1, bang:1, mouth:0.5, ms:260},
      {x:-0.9, look:0.7, turn:-5, ms:260}, {x:0.9, look:0.7, turn:5, ms:260}, {lids:0.6, lift:0.6, stretch:-0.5, ms:420}]
  }

  // Leans into the hand, one way and the other.
  function petClip() {
    return [{smile:1, blush:1, heart:1, turn:-7, lean:-0.6, lift:0.3, ms:430},
      {smile:1, blush:1, heart:1, turn:7, lean:0.6, lift:0.3, stretch:-0.4, ms:430},
      {smile:1, blush:1, turn:-5, lean:-0.4, lift:0.3, ms:380}]
  }

  function treatClip() {
    const bite = {mouth:0.1, lids:0.35, lift:0.4, stretch:-0.7, blush:0.3, ms:150}
    const chew = {mouth:0.6, lids:0.2, lift:-0.2, stretch:0.3, blush:0.4, ms:150}
    return [{y:-0.4, look:0.8, mouth:1, lift:-0.7, stretch:0.5, ms:380}, bite, chew, bite, chew, bite, chew,
      {lids:1, lift:0.9, stretch:-0.5, blush:0.6, ms:220},
      {smile:1, blush:1, lift:-0.8, heart:fondness > 0.3 ? 1 : 0, ms:300},
      {smile:1, blush:1, heart:fondness > 0.3 ? 1 : 0, ms:560}]
  }

  // No more, thank you: turns away, stuffed.
  function fullClip() {
    return [{x:-0.9, turn:-9, lids:0.45, ms:240}, {x:0.9, turn:9, lids:0.45, ms:240},
      {x:-0.9, turn:-9, lids:0.45, ms:240}, {lids:0.7, stretch:-1.4, lift:0.9, blush:0.7, mouth:0.25, ms:720}]
  }

  function partyClip() {
    return [{lids:1, lift:1.2, stretch:-1.3, ms:190}, {look:1, lift:-1.65, stretch:1.2, mouth:0.9, spark:1, ms:300},
      {smile:1, turn:-15, lean:-1, lift:0.4, note:1, ms:290}, {smile:1, turn:15, lean:1, lift:-1, note:1, ms:290},
      {smile:1, turn:-15, lean:-1, lift:0.4, heart:1, blush:0.7, ms:290},
      {smile:1, turn:15, lean:1, lift:-1, heart:1, blush:0.7, ms:290},
      {look:1, lift:-1.65, stretch:1.2, mouth:0.9, spark:1, ms:300}, {smile:1, lift:0.6, stretch:-0.6, blush:0.7, ms:200},
      {smile:1, spark:1, blush:0.7, ms:520}]
  }

  function scrollClip(up, force) {
    return up
      ? [{y:-0.8, lift:-0.6-0.35*force, stretch:0.3+0.3*force, look:0.25*force, mouth:force > 2 ? 0.6 : 0, ms:230},
         {y:-0.2, lift:0.5, stretch:-0.5, ms:150}]
      : [{y:0.8, lift:0.6+0.33*force, stretch:-0.3-0.4*force, lids:0.12*force, ms:230},
         {y:0.2, lift:-0.5, stretch:0.4, ms:150}]
  }

  // Rattled, then cross about it. The click one rolls its eyes instead.
  function shakeClip() {
    return [{lids:0.6, turn:-15, lean:-1.3, ms:120}, {lids:0.6, turn:15, lean:1.3, ms:120},
      {lids:0.6, turn:-13, lean:-1.1, ms:120}, {lids:0.6, turn:11, lean:0.9, ms:120},
      {x:-0.7, y:0.5, turn:-6, mouth:0.4, look:0.3, ms:270}, {x:0.6, y:-0.3, turn:5, mouth:0.4, look:0.3, ms:270},
      {lids:0.82, stretch:-1, lift:0.7, turn:-5, ms:800}, {look:0.5, stretch:0.4, ms:240}]
  }

  function rushClip() {
    const away = lookX > 0 ? -1 : 1
    return [{look:1, lift:-1.65, stretch:1.4, bang:1, mouth:0.9, ms:300},
      {look:1, lean:1.2*away, lift:0.4, turn:5*away, bang:1, mouth:0.8, ms:430},
      {look:0.7, lean:0.8*away, mouth:0.35, ms:300}, {lids:1, lift:0.8, stretch:-0.7, ms:260}, {smile:1, ms:340}]
  }

  // After a nap it just opens its eyes, already looking at the pointer. After
  // a long sleep: stretch, yawn, blink.
  function wakeClip() {
    if (now() - sleptAt < 20 * 60000)
      return [{peek:true, lids:0.45, ms:140}, {peek:true, look:0.8, lift:-0.8, stretch:0.6, ms:260}, {peek:true, lids:1, ms:110}]
    return [{lids:0.55, ms:260}, {lids:1, lift:-1.2, stretch:1.4, turn:6, ms:430},
      {lids:0.85, lift:-0.7, stretch:1, mouth:1, ms:560}, {lids:0.4, mouth:0.1, ms:170}, {lids:1, ms:150},
      {look:0.6, ms:170}, {lids:1, ms:130}, {look:0.5, stretch:0.3, ms:240}]
  }

  function contentClip() {
    return [{peek:true, lids:0.35, blush:0.5, ms:520}, {smile:1, blush:0.9, turn:-4, lift:0.4, ms:760},
      {smile:1, blush:0.9, turn:4, lift:0.4, ms:760}, {smile:1, blush:0.6, ms:420}]
  }

  function musicClip() {
    return [{look:0.9, lift:-1, stretch:0.7, note:1, ms:420}, {smile:1, note:1, turn:-8, lean:-0.6, ms:430},
      {smile:1, note:1, turn:8, lean:0.6, ms:430}, {smile:1, ms:320}]
  }

  // A few seconds of moving along, at its own speed.
  function swayClips() {
    const side = s => ({smile:1, note:1, turn:8*s, lean:0.7*s, ms:620})
    const nod = down => ({lids:0.9, note:1, lift:down ? 1 : -0.5, stretch:down ? -0.5 : 0.3, ms:460})
    const hum = s => ({lids:1, note:1, mouth:s > 0 ? 0.35 : 0.1, turn:5*s, ms:640})
    return [
      [side(-1), side(1), side(-1), side(1), {smile:1, ms:300}],
      [nod(true), nod(false), nod(true), nod(false), nod(true), nod(false), {look:0.4, ms:260}],
      [hum(-1), hum(1), hum(-1), hum(1), {ms:200}]
    ]
  }

  function drowsyMusicClip() {
    return [-6, -12, -6].map(turn => Object.assign({}, sleepPose, {turn: turn, note:1, ms:640})).concat([sleepPose])
  }

  // The head sinks, and it catches itself.
  function nodOffClip() {
    return [{lids:0.7, y:0.5, turn:-4, lift:0.6, slow:1.6, ms:900}, {lids:1, y:0.5, turn:-7, lift:1.1, slow:1.6, ms:900},
      {look:0.3, lift:-0.5, x:0.5, ms:280}, {lids:0.35, x:0.5, y:0.3, ms:400}]
  }

  function yawnClip() {
    return [{lids:0.35, ms:340}, {lids:0.7, mouth:0.5, lift:-0.5, stretch:0.6, ms:330},
      {lids:1, mouth:1, lift:-0.9, stretch:1.2, turn:-4, ms:780}, {lids:0.8, mouth:0.2, lift:0.3, ms:240},
      {lids:1, ms:190}]
  }

  // mood: 0 calm to 1 lively. sleepy: more at night. fond: more once it knows you.
  function repertoire(d) {
    return [
      {name:"glance", mood:0.5, clip:[{x:d, ms:175}, {x:d, turn:7*d, lean:d, look:0.6, ms:490}]},
      {name:"doubleTake", mood:0.8, clip:[{x:-d, turn:-5*d, ms:410}, {x:d, y:-0.35, ms:160},
       {x:d, turn:9*d, look:1, stretch:0.7, ms:480}]},
      {name:"slyWink", mood:0.5, clip:[{turn:-8*d, look:0.6, ms:255}, {turn:-8*d, wink:d, ms:245}]},
      {name:"bob", mood:0.8, clip:[{y:0.6, lift:1, stretch:-1, look:-0.8, ms:250},
       {y:-0.75, lift:-1, stretch:1, look:1, ms:360}]},
      {name:"cock", mood:0.6, clip:[{x:d, y:-0.5, turn:13*d, lean:0.7*d, ms:430},
       {x:-0.55*d, turn:-9*d, look:0.7, ms:430}]},
      {name:"sulk", mood:0.3, clip:[{y:0.65, look:-1, turn:5*d, ms:480},
       {y:0.45, lift:1, stretch:-1, look:-1, ms:370},
       {look:1, stretch:1, ms:320}]},
      {name:"lookUp", mood:0.2, clip:[{y:-0.9, ms:285}, {x:0.8*d, y:-0.7, turn:6*d, ms:450}]},
      // Giggle, nod twice, puzzled head shake.
      {name:"chuckle", mood:0.8, clip:[{smile:1,lift:-1,ms:205},{smile:1,lift:0.8,stretch:-0.6,ms:190},
       {smile:1,lift:-1,ms:210},{smile:1,ms:370}]},
      {name:"nod", mood:0.4, clip:[{y:0.8,lift:1,lids:0.5,ms:245},{y:-0.4,ms:230},
       {y:0.7,lift:0.8,lids:0.4,ms:245}]},
      {name:"puzzled", mood:0.6, clip:[{x:d,turn:8*d,ms:240},{x:-d,turn:-8*d,ms:235},
       {x:0.65*d,turn:5*d,ms:215},{look:0.7,ms:370}]},
      // Follow an arc, spy something bright, settle into a micro-nap.
      {name:"arc", mood:0.4, clip:[{x:-d,y:0.3,ms:290},{x:-0.7*d,y:-0.7,turn:-5*d,ms:210},
       {y:-1,ms:180},{x:0.7*d,y:-0.7,turn:5*d,ms:210},{x:d,y:0.3,ms:400}]},
      {name:"spy", mood:0.6, clip:[{x:0.75,y:-0.7,ms:260},{x:0.75,y:-0.7,look:1,spark:1,ms:530},
       {smile:1,turn:-5,ms:450}]},
      {name:"microNap", mood:0.05, sleepy:true, clip:[{lids:0.45,y:0.5,ms:410},{lids:1,turn:-9,lift:1,ms:340},
       {lids:1,turn:-9,lift:1,bubbles:1,ms:860},
       {lids:1,turn:-6,ms:260},{look:1,stretch:1,ms:350}]},
      // Side step, little bow, peek with one eye.
      {name:"sideStep", mood:0.7, clip:[{lean:-d,turn:-7*d,ms:250},{lean:d*1.6,lift:-1,turn:9*d,ms:320},
       {lean:d*1.4,smile:1,ms:440}]},
      {name:"bow", mood:0.5, clip:[{y:0.8,ms:185},{lids:1,lift:1.4,stretch:-1,ms:480},
       {smile:1,lift:-0.4,ms:365}]},
      {name:"oneEye", mood:0.4, clip:[{lids:1,ms:340},{wink:d,x:-0.6*d,turn:7*d,ms:570},
       {lids:1,ms:240},{look:0.8,ms:310}]},
      // Sneeze, slowly inspect the floor, sway to a beat.
      {name:"sneeze", mood:0.5, clip:[{y:-0.8,look:1,stretch:1,ms:390},{lids:1,lift:1.5,stretch:-1,ms:245},
       {lids:0.6,turn:4*d,ms:295},{look:0.7,ms:330}]},
      {name:"floor", mood:0.3, clip:[{x:d,y:0.7,turn:6*d,ms:440},{y:1,lift:1,ms:400},
       {x:-d,y:0.7,turn:-6*d,ms:440}]},
      {name:"dance", mood:0.9, clip:[{turn:-14*d,lean:-d,smile:1,ms:320},{turn:14*d,lean:d,smile:1,ms:320},
       {turn:-10*d,lean:-d,smile:1,ms:320},{turn:7*d,smile:1,ms:310}]},
      // Suspicious squint, startled hop, shy retreat.
      {name:"squint", mood:0.4, clip:[{lids:0.55,x:d,ms:510},{lids:0.55,x:-d,ms:460},{turn:-8*d,ms:380}]},
      {name:"jump", mood:1, clip:[{lids:0.7,stretch:-1,ms:270},{look:1,lift:-1.65,stretch:1,ms:250},
       {lift:0.8,stretch:-0.8,ms:220},{look:0.8,ms:360}]},
      {name:"shy", mood:0.4, clip:[{x:d,lean:d,ms:320},{x:-d,y:0.7,turn:11*d,lean:-d,ms:460},
       {turn:11*d,smile:1,ms:480}]},
      // Send a sparkle, track a falling dot, stretch side to side.
      {name:"twinkle", mood:0.6, clip:[{turn:-5,wink:1,ms:210},{turn:-5,wink:1,spark:1,ms:280},
       {smile:1,spark:0.65,ms:320}]},
      {name:"dot", mood:0.5, clip:[{x:0.8,y:-0.7,bubbles:1,ms:550},{x:0.9,y:-0.4,bubbles:0.5,ms:260},
       {x:0.9,y:0.7,turn:7,ms:320},{y:0.8,lids:0.4,ms:300}]},
      {name:"sideStretch", mood:0.15, sleepy:true, clip:[{lids:1,turn:-16*d,stretch:1,ms:490},{lids:1,stretch:1,ms:280},
       {lids:1,turn:16*d,stretch:1,ms:490},{smile:1,ms:380}]},

      {name:"yawn", mood:0.05, sleepy:true, clip:yawnClip().concat([{lids:0.2, ms:280}])},
      {name:"hum", mood:0.45, clip:[{smile:1, note:1, mouth:0.3, turn:-6, ms:460}, {smile:1, note:1, turn:5, ms:400},
       {smile:1, note:1, mouth:0.3, turn:-4, ms:460}, {smile:1, turn:3, ms:360}]},
      {name:"daydream", mood:0.2, fond:true, clip:[{x:0.6, y:-0.8, slow:2.5, ms:780}, {x:0.6, y:-0.8, lids:0.3, blush:0.6, ms:480},
       {smile:1, blush:1, heart:1, turn:5, ms:1000}, {lids:1, blush:0.3, ms:190}]},
      // Aah, aah, tchoo.
      {name:"achoo", mood:0.6, clip:[{y:-0.6, lids:0.3, mouth:0.4, lift:-0.4, ms:320}, {y:-0.7, lids:0.2, mouth:0.2, ms:200},
       {y:-0.9, lids:0.7, mouth:0.9, lift:-1.2, stretch:1, ms:420}, {lids:1, mouth:0.2, lift:1.6, stretch:-1.5, bubbles:1, ms:230},
       {lids:1, lift:0.7, ms:210}, {look:0.6, blush:0.5, ms:400}]},
      // The clock is to its left. That late already?
      {name:"clock", mood:0.35, sleepy:true, clip:[{x:-1, turn:-5, slow:1.4, ms:560}, {x:-1, lids:0.4, turn:-8, lean:-0.8, ms:520}]
       .concat(night() ? yawnClip() : [{x:-1, look:0.9, turn:-5, mouth:0.4, ms:420}, {turn:3, ms:240}])},
      {name:"stretch", mood:0.25, sleepy:true, clip:[{lids:0.6, lift:0.9, stretch:-0.9, ms:320},
       {lids:1, lift:-1.4, stretch:1.6, mouth:0.4, ms:560}, {lids:1, lift:-1.4, stretch:1.6, mouth:0.4, turn:8*d, ms:380},
       {smile:1, lift:0.4, stretch:-0.4, ms:360}]},
      {name:"whistle", mood:0.55, clip:[{x:-0.7, y:-0.5, mouth:0.3, note:1, ms:460}, {x:-0.3, y:-0.8, mouth:0.15, ms:260},
       {x:-0.7, y:-0.5, mouth:0.35, note:1, turn:-4, ms:460}, {x:0.3, y:-0.6, ms:280}]},
      {name:"hiccup", mood:0.75, clip:[{look:0.7, lift:-1.2, stretch:0.9, mouth:0.7, ms:150}, {y:0.1, ms:560},
       {look:0.7, lift:-1.3, stretch:0.9, mouth:0.7, ms:150}, {lids:0.5, blush:0.4, ms:480},
       {look:1, lift:-1.6, stretch:1.2, mouth:0.9, ms:170}, {lids:0.3, blush:0.8, ms:460}]},
      {name:"idea", mood:0.7, clip:[{x:-0.5, y:-0.6, lids:0.4, slow:1.5, ms:640}, {x:0.2, y:-0.8, lids:0.5, ms:460},
       {look:1, lift:-1.3, stretch:1, bang:1, ms:520}, {smile:1, spark:1, ms:520}]},
      // Caught looking at you.
      {name:"bashful", mood:0.4, fond:true, clip:[{peek:true, ms:420}, {x:-0.7*d, y:0.6, turn:-6*d, blush:1, ms:600},
       {peek:true, turn:-5*d, blush:1, ms:360}, {smile:1, blush:1, ms:540}]}
    ]
  }

  // ----------------------------------------------- easing without the helper

  SequentialAnimation {
    id: blink
    NumberAnimation {
      target: root; property: "blinkProgress"; to: 1
      duration: Style.duration(78); easing.type: Easing.OutCubic
    }
    PauseAnimation { duration: Style.duration(38) }
    NumberAnimation {
      target: root; property: "blinkProgress"; to: 0
      duration: Style.duration(126); easing.type: Easing.OutCubic
    }
    PauseAnimation { duration: Style.duration(110) }
  }

  component Drift: NumberAnimation {
    duration: Style.duration(245)
    easing.type: Easing.OutCubic
  }
  Behavior on gazeX { enabled: !root.useHelper; Drift { duration: Style.duration(135) * root.slow } }
  Behavior on gazeY { enabled: !root.useHelper; Drift { duration: Style.duration(135) * root.slow } }
  Behavior on tilt { enabled: !root.useHelper; Drift {} }
  Behavior on shiftX { enabled: !root.useHelper; Drift {} }
  Behavior on shiftY { enabled: !root.useHelper; Drift {} }
  Behavior on pulse { enabled: !root.useHelper; Drift { duration: Style.duration(185) } }
  Behavior on expression { enabled: !root.useHelper; Drift { duration: Style.duration(180) } }
  Behavior on spark { enabled: !root.useHelper; Drift { duration: Style.duration(190) } }
  Behavior on bubbles { enabled: !root.useHelper; Drift { duration: Style.duration(295) } }
  Behavior on lids { enabled: !root.useHelper; Drift { duration: Style.duration(210) } }
  Behavior on smile { enabled: !root.useHelper; Drift { duration: Style.duration(175) } }
  Behavior on wink { enabled: !root.useHelper; Drift { duration: Style.duration(125) } }
}
