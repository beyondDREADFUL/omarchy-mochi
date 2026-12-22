import QtQuick

// The interface the widget is written against, and a record of its calls.
Item {
  id: root
  visible: false
  property bool active: false
  property bool useHelper: false
  property string personality: "normal"
  property real attentionSeconds: 3
  property real sleepMinutes: 5
  property bool musicPlaying: false
  property bool userActive: false
  property bool hovered: false
  property real bond: 0
  property bool reacting: false
  property bool interested: true
  property bool asleep: false
  readonly property var reactionNames: ["hop", "love"]
  signal posed(var p)
  signal blinked(int loops)
  signal bored()
  signal bondChangedByUser(real value)
  // What the plain face reads.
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

  property var calls: []
  property var last: ({})
  function note(what) { calls = calls.concat([what]) }
  function pose(p) { last = p; posed(p) }
  function watches(p) { return active && interested && p.x === undefined && p.y === undefined }
  function currentPose() { return last }
  function trackingStarted() { note("started") }
  function trackingStopped(x, y) { note("stopped " + x + " " + y) }
  function shaken() { note("shaken") }
  function rushed() { note("rushed") }
  function greet() { note("greet") }
  function press() { note("press") }
  function release() { note("release") }
  function poke() { note("poke") }
  function treat() { note("treat") }
  function party() { note("party") }
  function scrolled(delta) { note("scrolled " + delta) }
  function petMove(x, y) { note("pet " + x + " " + y) }
  function cursorMoved(dx, dy) { note("cursor") }
  function react(name) { note("react " + name); return reactionNames.indexOf(name) !== -1 }
}
