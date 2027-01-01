import QtQuick
import QtQml
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Services.Mpris
import Quickshell.Wayland
import qs.Ui
import qs.Commons
import qs.Commons as Commons

BarWidget {
  id: root
  moduleName: "beyond.mochi"

  readonly property string cursorReaderPath: decodeURIComponent(
    String(Qt.resolvedUrl("omiwink_cursor_reader.py")).replace(/^file:\/\//, ""))
  readonly property var hostWindow: root.QsWindow.window
  readonly property string hostScreenName: hostWindow && hostWindow.screen
    ? String(hostWindow.screen.name || "") : ""
  // Local patch: `screen` in shell.json lists preferred monitors, by model or
  // connector. The first one connected gets the face, else the first screen.
  readonly property var primaryScreen: {
    var screens = Quickshell.screens
    var wanted = String(setting("screen", "") || "").split(",")
    for (var i = 0; i < wanted.length; i++) {
      var name = wanted[i].trim()
      if (name === "") continue
      for (var j = 0; j < screens.length; j++)
        if (screens[j].name === name || String(screens[j].model || "").trim() === name)
          return screens[j]
    }
    return screens.length > 0 ? screens[0] : null
  }
  readonly property bool cursorReaderOwner: primaryScreen !== null
    && root.hostScreenName === String(root.primaryScreen.name || "")
  readonly property bool faceVisible: root.cursorReaderOwner
    && root.monitorIsPowered(root.hostScreenName)

  // ------------------------------------------------------------- settings
  //
  // From this widget's entry in shell.json. `omarchy bar set` stores plain
  // strings, so "5" and "false" count too. Anything else is the default.
  function choice(name, allowed, fallback) {
    var value = String(setting(name, fallback)).trim().toLowerCase()
    return allowed.indexOf(value) !== -1 ? value : fallback
  }
  function flag(name, fallback) {
    var value = String(setting(name, fallback)).trim().toLowerCase()
    return value === "true" ? true : value === "false" ? false : fallback
  }
  function whole(name, least, most, fallback) {
    var value = setting(name, fallback)
    if (typeof value === "string" && value.trim() !== "") value = Number(value)
    if (typeof value !== "number" || !isFinite(value)) return fallback
    return Math.max(least, Math.min(most, Math.round(value)))
  }
  readonly property string personality: choice("personality", ["calm", "normal", "lively"], "normal")
  readonly property string sizeName: choice("size", ["small", "normal", "large"], "normal")
  readonly property bool colorful: flag("colorful", true)
  readonly property int attentionSeconds: whole("attentionSeconds", 1, 15, 3)
  readonly property int sleepMinutes: whole("sleepMinutes", 0, 60, 1)
  readonly property bool musicWanted: flag("music", true)
  // Off goes from pose to pose, which spares the compositor most of its work.
  readonly property bool smooth: flag("smooth", true)
  // Leaves 2 px of bar on each side, for the hops. 14 is the helper's least.
  readonly property int faceSize: Math.max(14, Math.min(
    ({ small: 16, normal: 18, large: 21 })[root.sizeName], root.barSize - 4))
  readonly property real slotExtra: Math.max(0, root.faceSize - 18)

  // -------------------------------------------------------- native helper
  //
  // Local patch: a small native helper (native/) draws the face on its own
  // surface over this slot and reads the cursor. A Qt window costs ~1 ms of
  // CPU per frame, the helper a few percent of that. One that dies is started
  // again; if it is missing, of another version or keeps dying, the original
  // QML face and Python reader take over.
  property string helperPath: decodeURIComponent(
    String(Qt.resolvedUrl("native/omiwink-face")).replace(/^file:\/\//, ""))
  property bool useHelper: true
  property bool helperReady: false
  // The waits before each restart. A healthy run of a minute clears the count.
  property var restartDelays: [500, 2000, 8000]
  property int healthyMs: 60000
  property int handshakeMs: 5000
  property int crashes: 0
  property bool helperStarted: false
  // Told to stop, so its exit is no crash even if it is wanted again by then.
  property bool helperStopping: false
  property real readyAt: 0
  readonly property bool helperWanted: root.useHelper && root.cursorReaderOwner && !restart.running
  // The last line sent of each kind, so only changes are sent.
  property var sent: ({})
  // A `moving` without its `still` yet, and where the pointer last rested.
  property bool moveOpen: false
  property real lastLookX: 0
  property real lastLookY: 0
  // Asks the bar to say when a fullscreen window covers it.
  readonly property bool acceptsUnderFullscreen: true

  onHelperWantedChanged: if (!helperWanted && helper.running) helperStopping = true

  function send(line) {
    if (root.helperReady) helper.write(line + "\n")
  }

  function sync(kind, line) {
    if (!root.helperReady || root.sent[kind] === line) return
    root.sent[kind] = line
    root.send(line)
  }

  function giveUp(why) {
    console.warn("mochi: native face " + why + ", using the QML face")
    root.helperReady = false
    root.useHelper = false
  }

  // Missing or of another version: offer to build it. The script asks first.
  property string setupPath: decodeURIComponent(
    String(Qt.resolvedUrl("native/setup.sh")).replace(/^file:\/\//, ""))
  property int setupDelayMs: 4000
  function offerSetup(why) {
    root.giveUp(why)
    if (root.cursorReaderOwner && !setup.running) setupDelay.restart()
  }
  Timer { id: setupDelay; interval: root.setupDelayMs; onTriggered: setup.running = true }
  Process {
    id: setup
    command: ["bash", root.setupPath]
    stderr: SplitParser { onRead: function(line) { console.warn("mochi setup: " + line) } }
    onExited: function(code) {
      if (code !== 0) return
      root.crashes = 0
      root.useHelper = true
    }
  }

  function helperStopped() {
    var asked = root.helperStopping
    var started = root.helperStarted
    if (root.helperReady && Date.now() - root.readyAt >= root.healthyMs) root.crashes = 0
    root.helperReady = false
    root.helperStarted = false
    root.helperStopping = false
    // Its `still` will never come, and the face would wait for it for ever.
    if (root.moveOpen) {
      root.moveOpen = false
      mascotMotion.trackingStopped(root.lastLookX, root.lastLookY)
    }
    if (asked || !root.useHelper || !root.cursorReaderOwner) return
    // Quickshell reports a missing binary by dropping `running` alone.
    if (!started) { root.offerSetup("could not be started"); return }
    if (root.crashes >= root.restartDelays.length) { root.giveUp("keeps stopping"); return }
    restart.interval = root.restartDelays[root.crashes]
    root.crashes += 1
    console.warn("mochi: native face stopped, starting it again in " + restart.interval + " ms")
    restart.start()
  }

  Timer { id: restart }
  // Alive but silent is as good as dead. SIGKILL, since it may be stuck.
  Timer {
    interval: root.handshakeMs
    running: root.helperStarted && !root.helperReady
    onTriggered: helper.signal(9)
  }

  // Where the face belongs on the output, or "hide".
  function placeLine() {
    var at = root.faceCentre()
    var screen = hostWindow ? hostWindow.screen : null
    if (!root.faceVisible || !screen || !faceContainer.visible || root.underFullscreen
        || (root.bar && root.bar.barHidden)) return "hide"
    for (var item = faceContainer; item; item = item.parent) {
      if (item.opacity < 0.5) return "hide"
      // Folded away in a drawer: the helper's surface knows nothing of clips.
      if (item.clip) {
        var inside = faceContainer.mapToItem(item, faceContainer.width / 2, faceContainer.height / 2)
        if (inside.x <= 0 || inside.y <= 0 || inside.x >= item.width || inside.y >= item.height) return "hide"
      }
    }
    return "place " + screen.name + " " + at.x.toFixed(2) + " " + at.y.toFixed(2)
      + " " + screen.x + " " + screen.y
  }

  // The middle of the face, in logical pixels on its output.
  function faceCentre() {
    var screen = hostWindow ? hostWindow.screen : null
    if (!screen) return Qt.point(0, 0)
    // Whole pixels, as centerIn places the QML face.
    var half = root.faceSize / 2
    var at = faceContainer.mapToItem(null, Math.round(faceContainer.width / 2 - half) + half,
      Math.round(faceContainer.height / 2 - half) + half)
    var position = root.bar ? String(root.bar.position || "top") : "top"
    var x = at.x + (position === "right" ? screen.width - hostWindow.width : 0)
    var y = at.y + (position === "bottom" ? screen.height - hostWindow.height : 0)
    return Qt.point(x, y)
  }

  function syncPlace() { root.sync("place", root.placeLine()) }
  function syncColors() {
    root.sync("color", "color " + [root.faceColor, root.eyeColor, root.accentColor, root.heartColor].join(" "))
  }
  function syncSize() { root.sync("size", "size " + root.faceSize) }
  function syncSmooth() { if (!root.smooth || root.sent.smooth) root.sync("smooth", "smooth " + (root.smooth ? 1 : 0)) }
  function syncPause() { root.sync("pause", displayIdle.isIdle ? "pause" : "resume") }
  function syncTracking() {
    root.sync("track", "track " + (mascotMotion.active && !pointer.hovered && !mascotMotion.reacting ? 1 : 0))
  }

  function poseLine(p) {
    var gaze = mascotMotion.watches(p) ? ["nan", "nan"] : [p.x || 0, p.y || 0]
    return "pose " + gaze.concat([p.turn, p.lean, p.lift, p.look, p.stretch, p.wink, p.smile, p.lids,
      p.spark, p.bubbles, p.blush, p.heart, p.zzz, p.note, p.bang, p.mouth].map(v => v || 0),
      p.slow || 1).join(" ")
  }

  // A started or restarted helper knows nothing: tell it everything, and
  // show the face last.
  function helperIsReady() {
    root.sent = ({})
    root.readyAt = root.lastFresh = Date.now()
    root.helperReady = true
    root.findAncestors()
    root.syncSize()
    root.syncColors()
    root.syncSmooth()
    root.send(root.poseLine(mascotMotion.currentPose() || {}))
    root.syncPause()
    root.syncTracking()
    if (mascotMotion.active && !mascotMotion.interested) root.send("bored")
    root.syncPlace()
  }

  function handleHelperLine(line) {
    // The last words of one that is gone or going say nothing about the next.
    if (!helper.running || root.helperStopping) return
    if (!root.helperReady) {
      var hello = line.match(/^ready(?: (\S+))?$/)
      if (!hello) return
      if (hello[1] === "2") root.helperIsReady()
      else root.offerSetup("speaks protocol " + (hello[1] || "1") + ", not 2")
      return
    }
    if (!mascotMotion.active) return
    // Racing at the face usually ends on it.
    if (line === "rush") { mascotMotion.rushed(); return }
    if (pointer.hovered) return
    if (line === "moving") {
      root.moveOpen = true
      mascotMotion.trackingStarted()
    } else if (line === "shake") mascotMotion.shaken()
    else if (line.startsWith("still ")) {
      var at = line.split(" ")
      var x = parseFloat(at[1])
      var y = parseFloat(at[2])
      if (at.length !== 3 || !isFinite(x) || !isFinite(y)) return
      root.moveOpen = false
      root.lastLookX = x
      root.lastLookY = y
      mascotMotion.trackingStopped(x, y)
    }
  }

  readonly property color faceColor: root.bar ? root.bar.barForeground : "#e6e6e8"
  readonly property color eyeColor: root.bar ? root.bar.background : "#1f2029"
  // For the props: sparkle, note, bang and z, and hearts and blush.
  // A black and white theme has no color to lend, so they bring their own.
  readonly property bool onLightBar: root.eyeColor.hslLightness > 0.6
  function vivid(themed, own) { return themed.hsvSaturation < 0.2 ? own : themed }
  readonly property color accentColor: !root.colorful ? root.faceColor
    : root.vivid(Commons.Color.accent, root.onLightBar ? "#d18f00" : "#ffd84a")
  readonly property color heartColor: !root.colorful ? root.faceColor
    : root.vivid(root.bar && root.bar.urgent ? root.bar.urgent : Commons.Color.urgent, root.onLightBar ? "#e8447a" : "#ff7da3")
  onFaceColorChanged: Qt.callLater(root.syncColors)
  onEyeColorChanged: Qt.callLater(root.syncColors)
  onAccentColorChanged: Qt.callLater(root.syncColors)
  onHeartColorChanged: Qt.callLater(root.syncColors)
  onSmoothChanged: syncSmooth()
  onFaceSizeChanged: { syncSize(); placeSoon() }
  onFaceVisibleChanged: syncPlace()
  onUnderFullscreenChanged: syncPlace()

  // A neighbour changing width moves the slot through one of its ancestors.
  property var ancestors: []
  function placeSoon() { Qt.callLater(root.syncPlace) }
  function findAncestors() {
    var list = []
    for (var item = faceContainer; item; item = item.parent) list.push(item)
    if (list.length !== ancestors.length || list.some((it, i) => it !== ancestors[i])) ancestors = list
  }
  Instantiator {
    model: root.helperReady ? root.ancestors.length : 0
    delegate: Connections {
      required property int index
      target: root.ancestors[index] || null
      function onXChanged() { root.placeSoon() }
      function onYChanged() { root.placeSoon() }
      function onWidthChanged() { root.placeSoon() }
      function onHeightChanged() { root.placeSoon() }
      function onScaleChanged() { root.placeSoon() }
      function onVisibleChanged() { root.placeSoon() }
      function onOpacityChanged() { root.placeSoon() }
      // Dragged to another slot, or lent to one by the bar.
      function onParentChanged() { Qt.callLater(root.placeAgain) }
    }
  }
  function placeAgain() { root.findAncestors(); root.syncPlace() }
  // A safety net, should some move give no signal: look again when the user
  // stops or starts doing something, at most every five seconds. Every half
  // minute the place is told afresh, which brings back a surface that the
  // compositor closed.
  property real lastLook: 0
  property real lastFresh: 0
  function placeNow() {
    var now = Date.now()
    if (!root.helperReady || now - root.lastLook < 5000) return
    root.lastLook = now
    if (now - root.lastFresh >= 30000) root.placeAfresh()
    else root.placeAgain()
  }
  function placeAfresh() {
    root.lastFresh = Date.now()
    delete root.sent.place
    root.placeAgain()
  }
  Connections {
    target: Quickshell
    function onScreensChanged() { Qt.callLater(root.placeAfresh) }
  }
  Connections {
    target: root.bar
    ignoreUnknownSignals: true
    function onBarHiddenChanged() { root.syncPlace() }
    function onPositionChanged() { root.placeSoon() }
  }
  onHostWindowChanged: Qt.callLater(root.placeAgain)
  Connections {
    target: root.hostWindow
    ignoreUnknownSignals: true
    function onWidthChanged() { root.placeSoon() }
    function onHeightChanged() { root.placeSoon() }
    function onScreenChanged() { root.placeSoon() }
  }
  Connections {
    target: root.hostWindow ? root.hostWindow.screen : null
    ignoreUnknownSignals: true
    function onGeometryChanged() { Qt.callLater(root.placeAfresh) }
  }

  Process {
    id: helper
    command: [root.helperPath]
    // Only through this property, so the binding outlives every exit.
    running: root.helperWanted
    stdinEnabled: true
    stdout: SplitParser {
      onRead: function(line) { root.handleHelperLine(String(line)) }
    }
    stderr: SplitParser {
      onRead: function(line) { console.warn("omiwink-face: " + line) }
    }
    onStarted: root.helperStarted = true
    onRunningChanged: if (!running) root.helperStopped()
  }

  property real cursorX: 0
  property real cursorY: 0
  property bool cursorInitialized: false
  property var monitorPowerStates: ({})
  property bool cursorReaderErrorLogged: false

  implicitWidth: faceButton.implicitWidth
  implicitHeight: faceButton.implicitHeight

  function monitorIsPowered(name) {
    var key = String(name || "")
    if (root.monitorPowerStates[key] !== undefined)
      return root.monitorPowerStates[key] === true
    return true
  }

  function anyMonitorIsPowered() {
    var screens = Quickshell.screens
    if (screens.length === 0) return false
    for (var i = 0; i < screens.length; i++) {
      if (root.monitorIsPowered(screens[i].name)) return true
    }
    return false
  }

  function refreshMonitorPowerStates() {
    if (!root.cursorReaderOwner) return

    try {
      Hyprland.refreshMonitors()
      Qt.callLater(function() {
        var states = ({})
        var monitors = Hyprland.monitors.values
        for (var i = 0; i < monitors.length; i++) {
          var monitor = monitors[i]
          var data = monitor.lastIpcObject
          var dpms = data ? data.dpmsStatus : undefined
          var isOn = dpms === undefined || dpms === true || dpms === 1
            || dpms === "1" || dpms === "true"
          states[String(monitor.name || "")] = isOn
        }
        var screens = Quickshell.screens
        for (var j = 0; j < screens.length; j++) {
          var name = String(screens[j].name || "")
          if (states[name] === undefined) states[name] = true
        }
        root.monitorPowerStates = states
      })
    } catch (error) {
      console.warn("mochi: unable to refresh display power state")
    }
  }

  function markDisplaysAwake() {
    var states = ({})
    var screens = Quickshell.screens
    for (var i = 0; i < screens.length; i++)
      states[String(screens[i].name || "")] = true
    root.monitorPowerStates = states
  }

  function handleIdleState(isIdle) {
    if (!root.cursorReaderOwner) return
    if (root.useHelper) {
      root.syncPause()
      root.placeNow()
      // A display that was off when this loaded is on once there is input.
      if (!isIdle && !root.faceVisible) root.markDisplaysAwake()
      return
    }
    if (isIdle) {
      cursorReader.write("pause\n")
      root.refreshMonitorPowerStates()
    } else {
      root.markDisplaysAwake()
      cursorReader.write("resume\n")
    }
  }

  function handleCursorLine(line) {
    try {
      var position = JSON.parse(String(line))
      var nextX = Number(position.x)
      var nextY = Number(position.y)
      if (!isFinite(nextX) || !isFinite(nextY)) return

      var hadPosition = root.cursorInitialized
      root.cursorX = nextX
      root.cursorY = nextY
      root.cursorInitialized = true

      if (hadPosition && !pointer.hovered) {
        var face = root.faceCentre()
        var screen = root.hostWindow.screen
        mascotMotion.cursorMoved(nextX - screen.x - face.x, nextY - screen.y - face.y)
      }
    } catch (error) {
      if (!root.cursorReaderErrorLogged) {
        root.cursorReaderErrorLogged = true
        console.warn("mochi: cursor reader data rejected: " + String(error))
      }
    }
  }

  WidgetButton {
    id: faceButton
    anchors.fill: root
    bar: root.bar
    text: ""
    horizontalMargin: 0
    // A large face takes the room it needs along the bar.
    fixedWidth: Style.bar.iconSlot + (root.vertical ? 0 : root.slotExtra)
    fixedHeight: root.barSize + (root.vertical ? root.slotExtra : 0)
    hasVisualContent: true
    labelVisible: false
    // The bar sets heldButtons while a button is down, then sends the click.
    onHeldButtonsChanged: {
      if (heldButtons) mascotMotion.press()
      else Qt.callLater(mascotMotion.release)
    }
    onPressed: function(button) {
      if (button === Qt.RightButton) mascotMotion.treat()
      else if (button === Qt.MiddleButton) mascotMotion.party()
      else mascotMotion.poke()
    }
    onWheelMoved: function(delta) { if (delta) mascotMotion.scrolled(delta) }
  }

  Item {
    id: faceContainer
    anchors.fill: parent

    visible: root.faceVisible

    HoverHandler {
      id: pointer
      onHoveredChanged: {
        root.syncTracking()
        if (hovered) {
          root.moveOpen = false
          mascotMotion.greet()
        }
      }
      // Petting: where the pointer is from the middle of the face, in pixels.
      onPointChanged: if (hovered && !faceButton.heldButtons)
        mascotMotion.petMove(point.position.x - faceContainer.width / 2, point.position.y - faceContainer.height / 2)
    }

    Loader {
      anchors.fill: parent
      active: !root.useHelper
      sourceComponent: Item {
        OmiWinkFace {
          id: barFace
          anchors.centerIn: parent
          transform: Translate { x: mascotMotion.shiftX; y: mascotMotion.shiftY }
          rotation: mascotMotion.tilt
          faceSize: root.faceSize
          gazeX: mascotMotion.gazeX
          gazeY: mascotMotion.gazeY
          blinkProgress: mascotMotion.blinkProgress
          wink: mascotMotion.wink
          expression: mascotMotion.expression
          pulse: mascotMotion.pulse
          smile: mascotMotion.smile
          lids: mascotMotion.lids
          faceColor: root.faceColor
          eyeColor: root.eyeColor
        }

        // Keep accents stationary relative to the slot as the head turns.
        Item {
          anchors.centerIn: parent
          width: 24
          height: 24
          scale: root.faceSize / 18
          Item {
            readonly property real amount: mascotMotion.spark
            visible: amount > 0
            opacity: amount
            x: 19
            y: 1 - amount
            width: 5
            height: 5
            rotation: (1 - amount) * 45
            scale: 0.55 + amount * 0.45
            Repeater {
              model: 2
              Rectangle {
                required property int index
                anchors.centerIn: parent
                width: 1.35
                height: 5
                radius: 0.7
                rotation: index * 90
                color: barFace.faceColor
                antialiasing: true
              }
            }
          }
          Repeater {
            model: 2
            Rectangle {
              required property int index
              readonly property real progress: Math.max(0, Math.min(1,
                mascotMotion.bubbles * 1.6 - index * 0.6))
              visible: progress > 0
              opacity: progress
              width: index ? 3.2 : 2
              height: width
              radius: width / 2
              x: 18 + index * 3
              y: 5 - index * 2.8 - progress * 2
              color: barFace.faceColor
              antialiasing: true
            }
          }
        }
      }
    }
  }

  OmiWinkMotion {
    id: mascotMotion
    // Nothing to play for while covered; it starts afresh when it shows again.
    active: root.faceVisible && !root.underFullscreen && !(root.bar && root.bar.barHidden === true) && !Style.reduceMotion
    userActive: root.cursorReaderOwner && !displayIdle.isIdle
    useHelper: root.useHelper
    personality: root.personality
    attentionSeconds: root.attentionSeconds
    sleepMinutes: root.sleepMinutes
    musicPlaying: root.musicPlaying
    hovered: pointer.hovered
    bond: root.bond
    onActiveChanged: root.syncTracking()
    onReactingChanged: root.syncTracking()
    onPosed: function(p) {
      // First, or the pointer could overwrite a reaction's opening pose.
      root.syncTracking()
      root.send(root.poseLine(p))
    }
    onBored: root.send("bored")
    onBlinked: function(loops) { root.send("blink " + loops) }
    onBondChangedByUser: function(value) { root.keepBond(value) }
  }

  // ---------------------------------------------------------------- music
  //
  // A plain binding on the players' own signals; nothing is polled.
  property var mediaPlayers: Mpris.players ? Mpris.players.values : []
  readonly property bool musicPlaying: root.musicWanted && root.faceVisible && root.hasMusic(root.mediaPlayers)

  // playerctld only repeats another player, and rain in the background is
  // nothing to dance to.
  function isMusic(player) {
    if (!player || !player.isPlaying) return false
    var title = String(player.trackTitle || "").trim()
    if (title === "" || /^unknown( (track|title))?$/i.test(title)) return false
    var who = [player.dbusName, player.desktopEntry, player.identity].join(" ")
    if (/playerctld|blanket|anoise|noisedash|moodist/i.test(who)) return false
    // In a browser only music sites name an album; the rest are videos.
    return !/chrom|firefox|helium|brave|vivaldi|opera|edge|zen|librewolf|browser/i.test(who)
      || String(player.trackAlbum || "").trim() !== ""
  }
  function hasMusic(players) {
    for (var i = 0; players && i < players.length; i++)
      if (root.isMusic(players[i])) return true
    return false
  }

  // ----------------------------------------------------------------- bond
  //
  // How well it knows the user, 0 to 1. Read once and written at most once a
  // minute, by the instance that shows the face alone.
  property string statePath: Quickshell.env("OMIWINK_STATE")
    || Quickshell.env("HOME") + "/.local/state/omarchy/mochi.json"
  property int bondSaveMs: 60000
  property real bond: 0
  property bool bondLoaded: false
  property real bondSaved: 0
  // The newest value not on disk yet, or -1.
  property real bondUnsaved: -1

  onCursorReaderOwnerChanged: {
    if (cursorReaderOwner) {
      // Later, so an instance handing the face over has saved its value.
      Qt.callLater(root.readBond)
      return
    }
    root.saveBond()
    root.bondLoaded = false
  }
  function readBond() {
    if (!root.cursorReaderOwner || root.bondLoaded) return
    var value = 0
    bondFile.reload()
    try { value = JSON.parse(bondFile.text()).bond } catch (error) { }
    root.bondSaved = typeof value === "number" && isFinite(value) ? Math.max(0, Math.min(1, value)) : 0
    root.bond = root.bondSaved
    root.bondLoaded = true
    if (root.bondUnsaved >= 0 && !bondHold.running) root.saveBond()
  }

  function keepBond(value) {
    if (!root.cursorReaderOwner || typeof value !== "number" || !isFinite(value)) return
    root.bondUnsaved = Math.max(0, Math.min(1, value))
    if (!bondHold.running) root.saveBond()
  }

  function saveBond() {
    if (!root.bondLoaded || root.bondUnsaved < 0) return
    var value = Number(root.bondUnsaved.toFixed(4))
    root.bondUnsaved = -1
    if (value === root.bondSaved) return
    root.bondSaved = value
    bondFile.setText(JSON.stringify({ bond: value }) + "\n")
    bondHold.restart()
  }

  Timer { id: bondHold; interval: root.bondSaveMs; onTriggered: root.saveBond() }
  FileView {
    id: bondFile
    path: root.statePath
    preload: false
    watchChanges: false
    atomicWrites: true
    // Under a hundred bytes, and a save can be the last thing this does.
    blockLoading: true
    blockWrites: true
    printErrors: false
  }

  // Only where the face is: every monitor's bar has an instance, and two
  // handlers of one target conflict.
  IpcHandler {
    target: "beyond.mochi"
    enabled: root.cursorReaderOwner
    function react(name: string): string {
      if (!mascotMotion.active) return "inactive: the face is hidden or motion is reduced"
      return mascotMotion.react(name) ? "ok" : "unknown reaction, or busy: " + name
    }
    function reactions(): string { return Array.from(mascotMotion.reactionNames || []).join("\n") }
  }

  IdleMonitor {
    id: displayIdle
    enabled: root.cursorReaderOwner
    timeout: 0.25
    respectInhibitors: false
    onIsIdleChanged: root.handleIdleState(isIdle)
  }

  Timer {
    id: monitorPowerPoll
    interval: 1000
    repeat: true
    running: !root.useHelper && root.cursorReaderOwner && displayIdle.isIdle && root.anyMonitorIsPowered()
    onTriggered: root.refreshMonitorPowerStates()
  }

  Process {
    id: cursorReader
    command: ["python3", root.cursorReaderPath]
    running: !root.useHelper && root.cursorReaderOwner && root.cursorReaderPath !== ""
    stdinEnabled: true
    stdout: SplitParser {
      onRead: function(line) { root.handleCursorLine(line) }
    }
    stderr: SplitParser {
      onRead: function(line) { console.warn("omiwink cursor reader: " + line) }
    }
    onStarted: write(displayIdle.isIdle ? "pause\n" : "resume\n")
  }

  Component.onCompleted: {
    root.refreshMonitorPowerStates()
    if (displayIdle.isIdle) root.handleIdleState(true)
    if (root.cursorReaderOwner) Qt.callLater(root.readBond)
  }
  Component.onDestruction: root.saveBond()
}
