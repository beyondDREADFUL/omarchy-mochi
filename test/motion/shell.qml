import QtQuick
import Quickshell
import qs.Commons
import "pet" as Pet

ShellRoot {
  id: root
  property int checks: 0
  property int failed: 0
  function info(s) { console.log("INFO " + s) }
  function check(ok, what) {
    ++checks
    if (ok) return true
    if (++failed <= 40) console.log("FAIL " + what)
    return false
  }

  Component { id: maker; Helper {} }
  function dice(seed) {
    let s = seed >>> 0
    return () => {
      s = s + 0x6D2B79F5 | 0
      let t = Math.imul(s ^ s >>> 15, 1 | s)
      t = t + Math.imul(t ^ t >>> 7, 61 | t) ^ t
      return ((t ^ t >>> 14) >>> 0) / 4294967296
    }
  }
  property var made: []
  function fresh(options) {
    const h = maker.createObject(root)
    made.push(h)
    const m = h.motion
    m.random = dice(checks + 7)
    m.hourOverride = 12
    for (const k in options || {}) m[k] = options[k]
    m.active = true
    return h
  }
  function sweep() { for (const h of made) h.destroy(); made = [] }
  function clean(h, what) {
    check(!h.trouble.length, what + ": " + h.trouble.slice(0, 3).join("; "))
    const s = h.stuck()
    check(s === "", what + ": " + s)
  }

  // Interest lost, nothing playing.
  function toIdle(h) {
    const m = h.motion
    for (let i = 0; i < 60 && !(m.mode === "idle" && m.doing === ""); ++i) h.next()
    return h
  }
  function toSleep(h) {
    const m = h.motion
    m.react("sleep")
    h.finish()
    return h
  }
  function rub(m, turns) {
    for (let i = 0; i < turns; ++i) {
      m.petMove(i % 2 ? 6 : -6, 0)
      m.clockOffset += 120
    }
  }

  // The spec's order, written out again on purpose.
  readonly property var order: ({held:9, dizzy:8, click:7, treat:7, party:7, pet:7, shake:6, rush:6, wake:6, greet:5,
    scroll:4, follow:3, music:2, idle:1, asleep:0})
  function bring(h, mode) {
    const m = h.motion
    if (mode === "held") m.press()
    else if (mode === "dizzy") for (let i = 0; i < 5; ++i) { m.clockOffset += 100; m.poke() }
    else if (mode === "click") m.poke()
    else if (mode === "treat") m.treat()
    else if (mode === "party") m.party()
    else if (mode === "pet") { m.hovered = true; m.greet(); rub(m, 6) }
    else if (mode === "shake") m.shaken()
    else if (mode === "rush") m.rushed()
    else if (mode === "wake") { toSleep(h); h.moves() }
    else if (mode === "greet") m.greet()
    else if (mode === "scroll") m.scrolled(120)
    else if (mode === "follow") h.moves()
    else if (mode === "music") { toIdle(h); m.musicPlaying = true }
    else if (mode === "idle") { toIdle(h); m.react("puzzled") }
    else if (mode === "asleep") toSleep(h)
  }
  function intrude(h, mode) {
    const m = h.motion
    if (mode === "held") m.press()
    else if (mode === "dizzy") m.react("dizzy")
    else if (mode === "click") m.react("hop")
    else if (mode === "treat") { if (m.mode === "held") m.react("treat"); else m.treat() }
    else if (mode === "party") { if (m.mode === "held") m.react("party"); else m.party() }
    else if (mode === "pet") m.react("pet")
    else if (mode === "shake") m.shaken()
    else if (mode === "rush") m.rushed()
    else if (mode === "wake") m.react("wake")
    else if (mode === "greet") m.greet()
    else if (mode === "scroll") m.scrolled(-120)
    else if (mode === "follow") { if (h.track) h.moves(); else m.trackingStarted() }
    else if (mode === "music") m.musicPlaying = !m.musicPlaying
    else if (mode === "idle") m.react("yawn")
    else if (mode === "asleep") m.react("sleep")
  }

  function testReactions() {
    const names = Array.from(fresh().motion.reactionNames).concat(Array.from(made[0].motion.idleNames))
    const seen = {}
    const lengths = []
    for (const name of names) {
      const h = toIdle(fresh()), m = h.motion
      h.poses = []
      const t = m.now()
      if (!check(m.react(name) === true, name + " refused")) continue
      check(m.doing !== "", name + " plays nothing")
      check(h.finish(), name + " never ends")
      const took = Math.round(m.now() - t)
      lengths.push(name + " " + (took / 1000).toFixed(1))
      check(took >= 300 && took <= 5600, name + " takes " + took + " ms")
      check(!m.reacting && ["idle", "asleep"].indexOf(m.mode) >= 0, name + " leaves mode " + m.mode)
      check((name === "sleep") === m.asleep, name + " asleep " + m.asleep)
      const end = h.poses[h.poses.length - 1]
      if (name !== "sleep") check(Math.abs(end.x) >= 0.4 && !end.lids && !end.smile, name + " ends in " + JSON.stringify(end))
      if (name !== "poke") {
        const look = JSON.stringify(h.poses)
        check(seen[look] === undefined, name + " looks like " + seen[look])
        seen[look] = name
      }
      clean(h, name)
      // And from sleep, and unknown to a face that is off.
      const s = toSleep(fresh())
      check(s.motion.react(name) === true, name + " refused asleep")
      s.finish()
      clean(s, name + " from sleep")
      s.motion.active = false
      check(s.motion.react(name) === false, name + " plays while off")
      sweep()
    }
    const h = fresh()
    check(h.motion.react("nonsense") === false && h.motion.react("") === false && h.motion.react(undefined) === false, "nonsense accepted")
    info("lengths in s: " + lengths.join(", "))
  }

  function testPriority() {
    let pairs = 0
    for (const now in order) for (const then in order) {
      const h = fresh(), m = h.motion
      bring(h, now)
      if (!check(m.mode === now, "could not reach " + now + ", is " + m.mode)) continue
      const before = m.doing, step = m.step
      intrude(h, then)
      ++pairs
      const what = then + " during " + now + " gives " + m.mode + "/" + m.doing
      if (now === "asleep") {
        const woken = {follow:"wake", greet:"wake", scroll:"wake", music:"asleep"}
        check(m.mode === (woken[then] || then), what)
      } else if (then === "asleep" && ["follow", "music", "idle"].indexOf(now) >= 0) {
        // Asked for by name: allowed, unless the pointer is moving.
        check(now === "follow" ? m.mode === now : m.mode === "idle" && m.doing === "sleep", what)
      } else if (order[then] < order[now]) check(m.mode === now && m.doing === before && m.step === step, what)
      else if (now === "held" && then === "held") check(m.mode === "held", what)
      else if (now === "music" && then === "music") check(m.mode === "idle", what)
      else check(m.mode === then, what)
      clean(h, what)
      // Whatever it was, it comes to rest.
      m.release()
      h.stops(0.5, 0.5)
      h.pass(9000)
      check(!m.reacting, what + " then stays in " + m.mode)
      clean(h, what + " afterwards")
      sweep()
    }
    info(pairs + " priority pairs")
  }

  function testFlow() {
    // About three seconds to boredom, all three ways out, a perk afterwards.
    const ways = {}
    let shortest = 1e9, longest = 0
    for (let i = 0; i < 60; ++i) {
      const h = fresh(), m = h.motion
      m.random = dice(i)
      h.moves()
      check(m.mode === "follow" && m.interested && !m.dueAt, "moving: " + m.mode)
      h.stops(0.7, -0.2)
      const t = m.now()
      while (m.interested) h.next()
      shortest = Math.min(shortest, m.now() - t + 650)
      longest = Math.max(longest, m.now() - t + 650)
      ways[JSON.stringify(m.frames)] = true
      check(h.helperBored, "bored is not told")
      h.finish()
      clean(h, "boredom")
      sweep()
    }
    check(Object.keys(ways).length === 3, "ways out: " + Object.keys(ways).length)
    check(shortest > 2500 && longest < 3700, "boredom after " + shortest + " to " + longest)
    info("interest lost " + (shortest / 1000).toFixed(2) + " to " + (longest / 1000).toFixed(2) + " s after the pointer stops")
    for (const s of [1, 15]) {
      const h = fresh({attentionSeconds: s}), m = h.motion
      const t = m.now()
      while (m.interested) h.next()
      check(Math.abs(m.now() - t + 650 - s * 1000) < 800, s + " s of attention lasts " + (m.now() - t))
    }

    // Movement ends an idle clip at once and leaves a reaction alone.
    let h = toIdle(fresh()), m = h.motion
    m.react("yawn")
    h.next()
    h.poses = []
    h.moves()
    check(m.mode === "follow" && m.doing === "" && m.mouth === 0 && !h.poses.length, "movement in idle: " + m.mode)
    check(Object.keys(m.currentPose()).length === 0, "current pose is stale")
    h.stops(0, 1)
    m.poke()
    const doing = m.doing
    m.trackingStarted()
    m.trackingStopped(0.4, 0.3)
    check(m.doing === doing && m.lookX === 0.4, "movement ends a click")
    check(h.finish() && m.mode === "follow" && m.interested, "after a click: " + m.mode)
    clean(h, "after a click")

    // The order the widget relies on.
    h = toIdle(fresh()); m = h.motion
    h.events = []
    m.react("party")
    check(m.mode === "party" && !h.track, "tracked during a reaction")
    h.finish()
    check(h.events.join() === "reacting true,reacting false,bored", "events: " + h.events.join())

    // Hovering while following: "still" never comes.
    for (const greets of [true, false]) {
      h = fresh(); m = h.motion
      h.moves()
      m.hovered = true
      if (greets) m.greet()
      clean(h, "hover while following")
      h.pass(4000)
      check(m.contented === true, "a long hover is not enjoyed")
      m.hovered = false
      check(m.interested && m.mode === "follow", "leaving: " + m.mode)
      clean(h, "leaving")
    }
  }

  function testClicks() {
    // Four reactions in turn.
    let h = fresh(), m = h.motion
    const got = []
    for (let i = 0; i < 8; ++i) { m.press(); m.poke(); m.release(); got.push(m.doing); h.pass(3000) }
    check(got.join() === "hop,giggle,startle,cheeky,hop,giggle,startle,cheeky", "clicks: " + got.join())

    // The bug of the version before: leaving a dizzy face made it deaf.
    h = fresh(); m = h.motion
    m.hovered = true
    m.greet()
    for (let i = 0; i < 5; ++i) { m.press(); h.pass(60); m.poke(); m.release(); h.pass(90) }
    check(m.mode === "dizzy", "five clicks: " + m.mode)
    h.pass(400)
    const step = m.step
    m.hovered = false
    m.trackingStarted()
    h.moves()
    check(m.mode === "dizzy" && m.step === step, "leaving ends the dizziness: " + m.mode)
    m.poke()
    check(m.mode === "dizzy", "a click ends the dizziness")
    check(h.finish() && !m.reacting, "still dizzy")
    m.poke()
    check(m.mode === "click", "deaf after the dizziness: " + m.mode)
    clean(h, "dizzy")

    // Pressed while dizzy: squashed, and then on with it. Hammering ends too.
    h = fresh(); m = h.motion
    bring(h, "dizzy")
    m.press()
    check(m.held, "no squash while dizzy")
    m.poke()
    m.release()
    check(m.mode === "dizzy", "the press ended the dizziness: " + m.mode)
    let n = 0
    while (m.mode === "dizzy" && ++n < 50) { m.press(); h.pass(20); m.poke(); m.release(); h.pass(20) }
    check(n < 25 && !m.held, "hammering keeps it dizzy: " + n)
    clean(h, "hammering")

    // A drag, and a release nobody told about.
    h = fresh(); m = h.motion
    m.press()
    h.pass(5000)
    check(m.held && m.pulse < -1, "not squashed")
    m.release()
    check(m.mode === "follow" && m.pulse === 0, "after a drag: " + m.mode)
    m.press()
    h.pass(16000)
    check(!m.held, "held for ever")
    clean(h, "drag")

    // Fed too much, and hungry again later.
    h = fresh(); m = h.motion
    const meals = []
    for (let i = 0; i < 7; ++i) { m.treat(); meals.push(m.doing); h.pass(3500) }
    check(meals.join() === "treat,treat,treat,treat,treat,full,full", "meals: " + meals.join())
    h.pass(90000)
    m.treat()
    check(m.doing === "treat", "never hungry again")

    // A click wakes it with a jump.
    h = toSleep(fresh()); m = h.motion
    m.press(); m.poke(); m.release()
    check(m.doing === "jolt", "poked awake: " + m.doing)
    h.pass(3000)
    m.press(); m.poke()
    check(m.doing !== "jolt", "jumps twice")
  }

  function testPetting() {
    let h = fresh(), m = h.motion
    // Not hovered, crossing, trembling, too slow: none is petting.
    rub(m, 8)
    check(m.mode !== "pet", "petted from afar")
    m.hovered = true
    m.greet()
    h.pass(1500)
    for (let x = -9; x < 9; ++x) m.petMove(x, x / 2)
    for (let i = 0; i < 30; ++i) m.petMove(i % 2, 0)
    check(m.mode !== "pet", "crossing is petting")
    for (let i = 0; i < 8; ++i) { m.petMove(i % 2 ? 6 : -6, 0); h.pass(900) }
    check(m.mode !== "pet", "slow is petting")
    m.petMove(NaN, 0); m.petMove(undefined, undefined)
    // Up and down counts as well, and it lasts as long as the hand does.
    for (let i = 0; i < 6; ++i) { m.petMove(0, i % 2 ? 5 : -5); m.clockOffset += 100 }
    check(m.mode === "pet", "not petted: " + m.mode)
    for (let i = 0; i < 60; ++i) { m.petMove(i % 2 ? 5 : -5, 0); h.pass(150); if (!check(m.mode === "pet", "stops at " + i)) break }
    check(m.blush > 0 && m.smile > 0, "does not look happy")
    const t = m.now()
    while (m.mode === "pet" && h.next()) {}
    check(m.now() - t < 3500 && m.now() - t > 500, "ends after " + (m.now() - t))
    check(m.mode === "follow", "after petting: " + m.mode)
    clean(h, "petting")
    // Leaving in the middle, and a click on top.
    rub(m, 6)
    check(m.mode === "pet", "not petted again")
    m.poke()
    check(m.mode === "click", "a click does not get through")
    rub(m, 4)
    check(m.mode === "click", "petting ends a click")
    h.pass(1500); rub(m, 6)
    m.hovered = false
    h.pass(4000)
    check(!m.reacting, "petted for ever")
    clean(h, "left while petting")
    sweep()
  }

  function testScroll() {
    const h = fresh(), m = h.motion
    m.hovered = true
    m.greet()
    m.scrolled(120)
    check(m.mode === "greet", "scroll ends a greeting")
    h.finish()
    check(m.mode === "follow" || m.mode === "scroll", "after the greeting: " + m.mode)
    h.pass(2000)
    h.count = 0
    for (let i = 0; i < 200; ++i) { m.scrolled(i % 3 ? 15 : 120); m.clockOffset += 5 }
    check(m.mode === "scroll" && m.shiftY < -1 && m.gazeY < 0, "scrolled up: " + m.shiftY)
    const up = h.count
    for (let i = 0; i < 200; ++i) { m.scrolled(-120); m.clockOffset += 5 }
    check(m.shiftY > 1 && m.gazeY > 0, "scrolled down: " + m.shiftY)
    check(h.count <= 14, "400 wheel events gave " + h.count + " poses")
    info("400 wheel events in 2 s gave " + h.count + " poses")
    h.pass(500)
    check(m.mode === "follow", "after scrolling: " + m.mode)
    m.scrolled(0); m.scrolled(NaN); m.scrolled(undefined)
    check(m.mode === "follow", "nothing scrolled")
    clean(h, "scroll")
    sweep()
  }

  function testSleep() {
    // After sleepMinutes, sooner at night, never with 0.
    const slept = (options, max) => {
      const h = fresh(options), m = h.motion
      const t = m.now()
      while (!m.asleep && m.now() - t < max && h.next()) {}
      return {h: h, m: m, minutes: m.asleep ? (m.now() - t) / 60000 : -1}
    }
    const day = slept({}, 1e7), late = slept({hourOverride: 2}, 1e7), never = slept({sleepMinutes: 0}, 3 * 3600e3)
    check(day.minutes > 1 && day.minutes < 1.8, "asleep after " + day.minutes)
    check(late.minutes > 0.5 && late.minutes < 1.4, "at night after " + late.minutes)
    check(never.minutes < 0, "sleeps with 0")
    info("asleep after " + day.minutes.toFixed(1) + " min, at night " + late.minutes.toFixed(1))

    // Nothing between the z bursts: count every wakeup for an hour.
    const h = day.h, m = day.m
    h.count = 0
    h.blinks = 0
    let drowses = 0, wakeups = 0, bursts = 0, shortest = 1e9, longest = 0, still = m.now()
    const t = m.now()
    while (m.now() - t < 3600e3) {
      const quiet = m.doing === ""
      if (quiet) still = m.now()
      if (!h.next()) break
      ++wakeups
      if (quiet) {
        ++bursts
        shortest = Math.min(shortest, m.now() - still)
        longest = Math.max(longest, m.now() - still)
        check((m.zzz === 1 || m.doing === "drowse") && m.asleep, "a burst without z")
        if (m.doing === "drowse") ++drowses
      }
    }
    h.finish()
    check(shortest > 19000 && longest < 31000, "bursts " + shortest + " to " + longest)
    check(drowses > bursts * 0.1 && drowses < bursts * 0.45, drowses + " sleepy looks in " + bursts)
    check(!h.blinks && !m.blinkAt, "blinks asleep")
    check(wakeups <= bursts * 3 + 3, wakeups + " wakeups for " + bursts + " bursts")
    check(m.lids === 1 && m.zzz === 0, "not a sleeping face")
    info("asleep for an hour: " + bursts + " z bursts, " + wakeups + " timer wakeups, " + h.count + " poses, quiet gaps "
      + (shortest / 1000).toFixed(0) + " to " + (longest / 1000).toFixed(0) + " s")

    // Movement wakes it, once, and it follows again.
    h.moves()
    check(m.mode === "wake" && m.reacting && !h.track, "moved awake: " + m.mode)
    h.finish()
    check(m.mode === "follow" && m.interested, "awake: " + m.mode)
    h.moves()
    check(m.mode === "follow", "wakes twice")
    clean(h, "wake")
    h.stops(0, 0)

    // Typing keeps it awake: an hour of a key now and then, no pointer.
    const typing = toIdle(fresh()), tm = typing.motion
    let dozed = false
    for (let i = 0; i < 240; ++i) {
      tm.userActive = true; typing.pass(1000); tm.userActive = false; typing.pass(14000)
      dozed = dozed || tm.asleep
    }
    check(!dozed, "sleeps while someone types")
    // And the first key wakes it, briefly after a nap, with the eyes on the pointer.
    const nap = toSleep(fresh()), nm = nap.motion
    nm.userActive = true
    check(nm.mode === "wake" && nm.wakeClip().reduce((sum, f) => sum + f.ms, 0) < 600 && nm.wakeClip().every(f => f.peek), "nap: " + nm.mode)
    nap.finish()
    check(!nm.asleep && !nm.reacting, "stuck after a nap")
    nm.sleptAt = nm.now() - 30 * 60000
    check(nm.wakeClip().some(f => f.mouth === 1), "no yawn after a long sleep")

    // Movement while dozing off keeps it awake, without the whole ceremony.
    toIdle(h)
    m.react("sleep")
    h.next(); h.next()
    h.moves()
    check(m.mode === "follow", "dozing: " + m.mode)
    h.stops(0, 0)
    h.pass(20000)
    check(!m.asleep, "falls asleep after all")
    // A moving pointer does not let it be sent to sleep.
    toIdle(h)
    h.moves()
    check(m.react("sleep") === false && m.react("yawn") === false, "sleeps while following")

    // Heavy lids at night, only once it is not interested; it still blinks.
    const n = fresh({hourOverride: 23}), k = n.motion
    check(k.lids === 0, "heavy lids while interested")
    toIdle(n)
    check(k.lids > 0.1 && k.lids < 0.35, "lids at night: " + k.lids)
    k.sleepMinutes = 0
    n.blinks = 0
    n.pass(120000)
    check(n.blinks > 5, "no blinks at night: " + n.blinks)
    for (const [hour, dark] of [[22, false], [23, true], [0, true], [5, true], [6, false]]) {
      k.hourOverride = hour
      check(k.night() === dark, hour + " h")
    }
    sweep()
  }

  // At rest it looks at one thing after another, never straight ahead.
  function testWander() {
    for (const options of [{}, {useHelper: false}, {hourOverride: 2}]) {
      const h = toIdle(fresh(Object.assign({sleepMinutes: options.busy ? 1 : 0}, options))), m = h.motion
      let since = m.now(), was = "", longest = 0, spots = {}
      const t = m.now()
      while (m.now() - t < 1800e3 && h.next()) {
        const p = m.currentPose(), at = p.x + " " + p.y
        if (at !== was) { was = at; since = m.now() }
        longest = Math.max(longest, m.now() - since)
        if (!m.resting) continue
        spots[at] = true
        if (!check(Math.abs(p.x) >= 0.4, "stares: " + at)) break
      }
      check(Object.keys(spots).length === 6, "spots: " + Object.keys(spots).length)
      check(longest < 12500, "one look for " + longest)
      check(!m.asleep, "asleep")
      clean(h, "wander")
    }
    sweep()
  }

  // It gets sleepy before it sleeps, and any key wakes it up at once.
  function testDrowsy() {
    for (const options of [{}, {useHelper: false}, {hourOverride: 2}]) {
      const h = toIdle(fresh(options)), m = h.motion
      let lids = [], yawns = 0, was = ""
      while (!m.asleep && h.next()) {
        if (m.resting && lids[lids.length - 1] !== m.currentPose().lids) lids.push(m.currentPose().lids || 0)
        if (m.doing !== was && (m.doing === "yawn" || m.doing === "sleep" && m.frames.length > 4)) ++yawns
        was = m.doing
      }
      check(m.asleep && lids.length > 2 && Math.max.apply(null, lids) > 0.25, "no slow dozing: " + lids)
      check(lids.every((l, i) => !i || l >= lids[i - 1]), "the lids go up by themselves: " + lids)
      check(yawns >= 1, "no yawn")
      clean(h, "drowsy")
    }
    for (const clip of ["rest", "yawn", "nodoff", "sleep"]) {
      const h = toIdle(fresh()), m = h.motion
      m.lastActivity = m.now() - 55000
      if (clip === "rest") m.wander(); else m.react(clip)
      if (clip !== "rest") m.lastActivity = m.now() - 55000
      check(m.drowsy() > 0.5, clip + " not drowsy: " + m.drowsy())
      m.userActive = true
      check(m.resting && !(m.currentPose().lids > 0) && !m.falling, "typing leaves it drowsy in " + clip)
      clean(h, "typing in " + clip)
      h.pass(5 * 60000)
      check(!m.asleep && m.drowsy() === 0, "drowsy while someone types")
    }
    const off = toIdle(fresh({sleepMinutes: 0})).motion
    off.lastActivity -= 3600e3
    check(off.drowsy() === 0, "drowsy though it never sleeps")
    sweep()
  }
  function testMusic() {
    let h = toIdle(fresh()), m = h.motion
    m.musicPlaying = true
    check(m.mode === "music" && m.note === 1, "music starts: " + m.mode)
    check(!m.reacting && h.track, "deaf to the pointer")
    h.moves()
    check(m.mode === "follow", "movement during music: " + m.mode)
    h.stops(1, 0)
    // It may flicker between two tracks.
    toIdle(h)
    m.musicPlaying = false; m.musicPlaying = true
    check(m.mode === "idle", "every track is news")
    // Following when it starts: noticed once there is time.
    h = fresh(); m = h.motion
    m.musicPlaying = true
    check(m.mode === "follow", "music ends following")
    while (m.mode !== "music" && m.now() < Date.now() + m.clockOffset + 1 && h.next() && h.count < 60) {}
    check(m.doing === "music", "missed the music: " + m.doing)
    m.musicPlaying = false
    check(m.mode === "idle" && m.note === 0, "dances to silence")
    clean(h, "music")

    // Sways in short stretches with quiet between them.
    h = fresh({musicPlaying: true, sleepMinutes: 0, userActive: true}); m = h.motion
    let sways = 0, others = 0, longest = 0, moving = 0, began = 0, was = ""
    const t = m.now()
    while (m.now() - t < 3600e3) {
      h.next()
      if (m.doing === was) continue
      if (was) { const d = m.now() - began; moving += d; if (was === "sway") longest = Math.max(longest, d) }
      if (m.doing === "sway") ++sways
      else if (m.doing) ++others
      was = m.doing
      began = m.now()
    }
    check(sways > 60 && others > 60, sways + " sways, " + others + " others")
    check(longest < 4500 && moving < 0.35 * 3600e3, "sways " + longest + " ms, busy " + moving)
    info("an hour of music: " + sways + " sways, " + others + " other clips, playing " + (moving / 36000).toFixed(0) + "% of the time")

    // Asleep, a sleepy note and on with the nap.
    h = toSleep(fresh()); m = h.motion
    m.musicPlaying = true
    check(m.asleep && m.note === 1, "music asleep: " + m.mode)
    h.finish()
    check(m.asleep && m.note === 0, "woken by music")
    clean(h, "sleepy music")
    sweep()
  }

  function testOff() {
    for (const mode in order) for (const when of [0, 1, 2]) {
      const h = fresh(), m = h.motion
      bring(h, mode)
      for (let i = 0; i < when; ++i) h.next()
      m.active = false
      const what = "off during " + mode
      const p = h.poses[h.poses.length - 1]
      check(Object.keys(p).length === 0 && m.smile === 0 && m.lids === 0 && m.tilt === 0 && m.heart === 0 && !m.watches({}), what + " not neutral")
      clean(h, what)
      h.count = 0
      h.blinks = 0
      m.trackingStarted(); m.trackingStopped(1, 1); m.shaken(); m.rushed(); m.greet(); m.press(); m.poke(); m.release()
      m.treat(); m.party(); m.scrolled(120); m.cursorMoved(50, 50); m.musicPlaying = !m.musicPlaying; m.musicPlaying = !m.musicPlaying
      m.hovered = !m.hovered; rub(m, 6); m.hovered = false
      h.pass(3600e3)
      check(h.count === 0 && !h.blinks, what + " but moves: " + h.count)
      m.active = true
      check(m.mode === "follow" && m.interested, "back on after " + mode + ": " + m.mode)
      clean(h, "back on after " + mode)
      m.poke()
      check(m.mode === "click", "deaf after off during " + mode)
      sweep()
    }
  }

  function testPersonality() {
    // How often clips play in half an hour, and how lively they are.
    const run = options => {
      const h = fresh(Object.assign({sleepMinutes: 0}, options)), m = h.motion
      const moods = {}
      for (const c of m.repertoire(1)) moods[c.name] = c.mood
      let clips = 0, sum = 0, rated = 0, was = "", close = 0, yawns = 0
      const before = []
      const t = m.now()
      h.count = 0
      while (m.now() - t < 7200e3) {
        h.next()
        if (m.doing === was) continue
        was = m.doing
        if (!was) continue
        ++clips
        if (moods[was] === undefined) continue
        ++rated
        sum += moods[was]
        if (was === "yawn") ++yawns
        if (before.slice(-8).indexOf(was) >= 0) ++close
        before.push(was)
      }
      check(close === 0, close + " repeats too soon")
      const all = Object.keys(moods).filter(name => before.indexOf(name) < 0)
      const result = {perMinute: clips / 120, mood: sum / rated, poses: h.count / 120, yawns: yawns / rated, missing: all}
      clean(h, "personality")
      sweep()
      return result
    }
    const here = o => run(Object.assign({userActive: true}, o))
    const calm = here({personality: "calm"}), normal = here({}), lively = here({personality: "lively"}), late = here({hourOverride: 1}), away = run({})
    const line = r => r.perMinute.toFixed(1) + " clips/min, mood " + r.mood.toFixed(2) + ", " + r.poses.toFixed(1) + " poses/min"
    info("calm: " + line(calm)); info("normal: " + line(normal)); info("lively: " + line(lively)); info("night: " + line(late))
    check(calm.perMinute < normal.perMinute && normal.perMinute < lively.perMinute, "not livelier")
    check(away.perMinute < 0.6 * normal.perMinute, "as busy with nobody there: " + away.perMinute)
    check(calm.mood < normal.mood - 0.03 && normal.mood < lively.mood - 0.03, "not other clips")
    check(late.perMinute < normal.perMinute && late.yawns > 1.5 * normal.yawns, "not sleepier: " + late.yawns + " " + normal.yawns)
    // The liveliest are rare in a normal mood, and can miss two hours by chance.
    const missing = normal.missing.filter(name => lively.missing.indexOf(name) >= 0)
    check(missing.length === 0, "never seen: " + missing.join())

    // Energy: up with play, down over minutes.
    const h = fresh(), m = h.motion
    const e0 = m.energy()
    m.party(); m.poke(); m.poke()
    const e1 = m.energy()
    m.clockOffset += 180000
    const e2 = m.energy()
    m.clockOffset += 1800000
    check(e1 > e0 + 0.4 && e1 <= 1 && e2 < e1 - 0.2 && Math.abs(m.energy() - 0.3) < 0.01, "energy " + [e0, e1, e2, m.energy()])

    // Bond: slow, reported seldom, and it warms the greeting.
    const b = fresh({bond: 0.2}), n = b.motion
    for (let i = 0; i < 100; ++i) { n.treat(); b.pass(20000) }
    const told = b.events.filter(e => e.startsWith("bond"))
    const last = Number(told[told.length - 1].split(" ")[1])
    check(told.length >= 5 && told.length < 40 && last > 0.3 && last < 0.6, told.length + " bond reports, last " + last)
    info("100 treats take bond from 0.20 to " + last + " in " + told.length + " reports")
    const warm = bond => {
      const h = fresh({bond: bond}), m = h.motion
      let hearts = 0
      for (let i = 0; i < 200; ++i) { m.greet(); if (m.frames.some(p => p.heart)) ++hearts; h.finish() }
      return hearts
    }
    const cold = warm(0), fond = warm(1)
    check(cold < 40 && fond > 100, "hearts " + cold + " " + fond)
    info("greetings with a heart: " + cold / 2 + "% at bond 0, " + fond / 2 + "% at bond 1")
    sweep()
  }

  function testClock() {
    // Set back an hour, or a laptop that slept for a day.
    const h = toIdle(fresh()), m = h.motion
    m.clockOffset -= 3600e3
    check(m.dueAt < m.now() + 90000, "frozen until the old time")
    clean(h, "set back")
    m.react("dizzy")
    m.clockOffset -= 3600e3
    check(h.finish(), "dizzy until the old time")
    h.count = 0
    m.clockOffset += 86400e3
    check(h.count <= 2, "catches up on a day: " + h.count)
    h.pass(30000)
    check(m.asleep, "not asleep after a day")
    clean(h, "a day later")
    sweep()
  }

  function testMonkey() {
    const modes = {}
    let calls = 0
    for (const seed of [1, 2, 3, 4, 5, 6]) {
      const r = dice(seed), pick = list => list[Math.floor(r() * list.length)]
      const h = fresh({useHelper: seed % 3 !== 0}), m = h.motion
      m.random = dice(seed + 100)
      const names = Array.from(m.reactionNames).concat(Array.from(m.idleNames), ["nonsense"])
      const things = {
        moves: () => { if (m.useHelper) h.moves() }, stops: () => h.stops(r() * 2 - 1, r() * 2 - 1),
        started: () => { if (m.reacting || m.hovered || !m.active) m.trackingStarted() },
        stopped: () => m.trackingStopped(pick([0.3, NaN, undefined]), 0.1),
        shaken: () => m.shaken(), rushed: () => m.rushed(), greet: () => m.greet(),
        hover: () => { m.hovered = !m.hovered; if (m.hovered && r() < 0.8) m.greet() },
        press: () => m.press(), release: () => m.release(), poke: () => m.poke(), treat: () => m.treat(), party: () => m.party(),
        click: () => { m.press(); m.poke(); m.release() },
        clicks: () => { for (let i = 0; i < 6; ++i) { m.press(); m.poke(); m.release() } },
        scroll: () => m.scrolled(pick([120, -120, 15, -15, 0, NaN, 1e9])),
        rub: () => { m.hovered = true; rub(m, 5) }, petMove: () => m.petMove(r() * 20 - 10, pick([r() * 20 - 10, NaN])),
        cursor: () => { if (!m.useHelper) m.cursorMoved(pick([r() * 2000 - 1000, NaN, 0]), r() * 2000 - 1000) },
        react: () => m.react(pick(names)), music: () => m.musicPlaying = !m.musicPlaying,
        active: () => { if (r() < 0.3) m.active = !m.active; else m.active = true },
        hour: () => m.hourOverride = Math.floor(r() * 25) - 1, person: () => m.personality = pick(["calm", "normal", "lively", "odd"]),
        minutes: () => m.sleepMinutes = pick([0, 1, 5, 60]), attention: () => m.attentionSeconds = pick([1, 3, 15]),
        bond: () => m.bond = pick([0, 0.5, 1, NaN]),
        helper: () => { if (r() < 0.1) { h.helperMoving = false; m.useHelper = !m.useHelper; m.useHelper = !m.useHelper } },
        wait: () => m.clockOffset += r() * 400, next: () => h.next(), pass: () => h.pass(r() * 8000),
        long: () => { if (r() < 0.2) h.pass(400000) }, sleep: () => { if (m.react("sleep")) h.finish() }
      }
      const keys = Object.keys(things)
      const trail = []
      for (let i = 0; i < 2000; ++i) {
        const k = r() < 0.3 ? pick(["wait", "next", "pass"]) : pick(keys)
        trail.push(k)
        things[k]()
        ++calls
        modes[m.mode] = (modes[m.mode] || 0) + 1
        const why = h.stuck() || h.trouble[0]
        if (why) { check(false, "seed " + seed + " call " + i + ": " + why + " after " + trail.slice(-6).join(" ")); break }
        ++checks
      }
      // It always comes round, and still listens.
      m.active = true
      m.release()
      h.stops(0, 0)
      m.hovered = false
      h.pass(12000)
      check(!m.reacting, "seed " + seed + " ends in " + m.mode)
      m.poke()
      check(m.mode === "click", "seed " + seed + " is deaf: " + m.mode)
      h.finish()
      if (m.useHelper) h.moves(); else m.cursorMoved(300, 100)
      check(m.mode === "follow" && m.interested && m.gazeX !== undefined, "seed " + seed + " does not follow: " + m.mode)
      clean(h, "seed " + seed)
      sweep()
    }
    check(Object.keys(modes).length === 15, "modes seen: " + Object.keys(modes).join())
    info("monkey: " + calls + " calls, modes " + Object.keys(modes).map(k => k + " " + modes[k]).join(", "))
  }

  // The version before, if there: nothing the user liked is lost, and it
  // does not ask for more drawing.
  function testPrevious() {
    const c = Qt.createComponent("old/OmiWinkMotion.qml")
    if (c.status !== Component.Ready) { info("no earlier version to compare with"); return }
    const old = c.createObject(root, {useHelper: true})
    old.active = true
    const h = fresh({sleepMinutes: 0}), m = h.motion
    let kept = 0
    for (const d of [-1, 1]) {
      const now = m.repertoire(d).map(c => JSON.stringify(c.clip))
      for (const clip of old.repertoire(d)) if (now.indexOf(JSON.stringify(clip)) >= 0) ++kept
    }
    check(kept === 50, "idle clips kept: " + kept / 2)
    info("idle clips: " + old.repertoire(1).length + " before, " + m.repertoire(1).length + " now, unchanged " + kept / 2)
    // Each pose costs a short burst of frames, a quarter of a second or so.
    let poses = 0, ms = 0
    for (let i = 0; i < 3000; ++i) {
      old.improvise()
      poses += old.frames.length + 1
      ms += old.frames.reduce((sum, p) => sum + p.ms, 0) + 7100
    }
    old.active = false
    old.destroy()
    toIdle(h)
    h.count = 0
    const t = m.now()
    while (m.now() - t < 7200e3) h.next()
    const was = poses / ms * 60000, is = h.count / 120
    info("idle poses per minute: " + was.toFixed(1) + " before, " + is.toFixed(1) + " now")
    check(is <= was * 1.02, "more drawing at rest than before: " + is + " > " + was)
    sweep()
  }

  Component.onCompleted: {
    // The probe for reduced motion would otherwise answer half way through.
    Style.reduceMotionOverride = false
    const t = Date.now()
    for (const f of [testReactions, testPriority, testFlow, testClicks, testPetting, testScroll, testSleep, testWander, testDrowsy, testMusic, testOff,
        testPersonality, testClock, testMonkey, testPrevious]) {
      const before = checks
      try { f() } catch (e) { check(false, "threw: " + e + "\n" + e.stack) }
      sweep()
      info("- " + f.name + ": " + (checks - before) + " checks")
    }
    info("fake clock part took " + (Date.now() - t) + " ms")
    real.start()
  }

  // The same with real timers and without the helper, where Behaviors ease.
  Helper { id: live }
  Pet.OmiWinkMotion { id: plain; hourOverride: 12 }
  property var trail: []
  property int blinks: 0
  Connections { target: plain; function onBlinkProgressChanged() { if (plain.blinkProgress === 1) ++root.blinks } }
  SequentialAnimation {
    id: real
    ScriptAction { script: {
      live.motion.hourOverride = 12
      live.motion.active = true
      live.motion.react("dizzy")
      plain.active = true
      plain.cursorMoved(-300, 0)
      root.check(plain.gazeX > -0.5, "the fallback does not ease")
    } }
    PauseAnimation { duration: 500 }
    ScriptAction { script: {
      root.check(plain.gazeX < -0.95 && plain.tilt < -3, "the fallback does not follow: " + plain.gazeX)
      plain.poke()
      plain.cursorMoved(300, 0)
      root.check(plain.mode === "click", "a moving pointer ends a click in the fallback")
    } }
    PauseAnimation { duration: 700 }
    ScriptAction { script: root.check(plain.smile > 0.9 && plain.spark > 0, "no smile in the fallback: " + plain.smile) }
    PauseAnimation { duration: 3000 }
    ScriptAction { script: {
      root.check(!live.motion.reacting && live.count > 15, "real time: " + live.motion.mode + " " + live.count)
      root.clean(live, "real time")
      root.check(!plain.reacting && plain.smile < 0.05, "the fallback does not settle: " + plain.mode)
      root.check(root.blinks > 0, "no blink in the fallback")
      console.log("DONE " + root.checks + " checks, " + root.failed + " failed")
      Qt.quit()
    } }
  }
}
