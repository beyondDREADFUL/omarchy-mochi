import QtQuick
import QtTest
import Quickshell
import qs.Commons as Commons

// Real pointer events, on Qt's offscreen platform where there is no desktop
// to touch: the widget in a slot with the bar's own drag area over it, as
// Bar.qml's modulePointer is, prints what reaches the face.
ShellRoot {
  FloatingWindow {
    id: window
    implicitWidth: 200; implicitHeight: 26
    QtObject {
      id: fakeBar
      property color barForeground: "#d8dee9"
      property color background: "#2e3440"
      property color urgent: "#bf616a"
      property int barSize: 26
      property bool vertical: false
      property string position: "top"
      property bool barHidden: false
      function hideTooltip(t) {}
      function showTooltip(t, x) {}
    }
    Item {
      id: slot
      x: 50; width: 40; height: 26
      property var w: null
      property var b: null
      HoverHandler {}
      Item { id: holder; anchors.fill: parent }
      MouseArea {
        property bool dragged: false
        anchors.fill: parent
        acceptedButtons: Qt.LeftButton
        propagateComposedEvents: true
        onPressed: { dragged = false; slot.b.heldButtons = Qt.LeftButton }
        onPositionChanged: function(mouse) { if (mouse.x > 26) { dragged = true; slot.b.heldButtons = 0 } }
        onReleased: slot.b.heldButtons = 0
        onClicked: if (!dragged) slot.b.triggerPress(Qt.LeftButton)
      }
    }
    TestEvent { id: ev }
    Component.onCompleted: {
      Commons.Style.reduceMotionOverride = false
      const c = Qt.createComponent("file://" + Quickshell.env("OW_DIR") + "/OmiWinkBarWidget.qml")
      slot.w = c.createObject(holder, { bar: fakeBar, settings: {}, useHelper: false, mediaPlayers: [], statePath: "/dev/null" })
      if (!slot.w) { console.log("ROUTE", c.errorString()); Qt.quit(); return }
      slot.b = Array.from(slot.w.children).find(k => k.triggerPress)
      go.start()
    }
    Timer {
      id: go
      interval: 500
      onTriggered: {
        const m = Array.from(slot.w.children).find(k => k.watches)
        const x = slot.w.width / 2 // the middle of the face
        const step = (name, act) => { m.calls = []; act(); ev.mouseMove(slot, x + 1, 13, 30, 0, 0); console.log("ROUTE", name, m.calls.filter(c => !/^pet/.test(c)).join(",")) }
        ev.mouseMove(slot, x, 13, 10, 0, 0)
        console.log("ROUTE hover", m.hovered, m.calls.join(","))
        ev.mouseMove(slot, x + 4, 10, 10, 0, 0)
        console.log("ROUTE pet", m.calls[m.calls.length - 1])
        step("left", () => ev.mouseClick(slot, x, 13, Qt.LeftButton, 0, 10))
        step("right", () => ev.mouseClick(slot, x, 13, Qt.RightButton, 0, 10))
        step("middle", () => ev.mouseClick(slot, x, 13, Qt.MiddleButton, 0, 10))
        step("wheel", () => ev.mouseWheel(slot, x, 13, 0, 0, 0, 120, 10))
        step("drag", () => { ev.mousePress(slot, x, 13, Qt.LeftButton, 0, 10); ev.mouseMove(slot, 30, 13, 10, Qt.LeftButton, 0); ev.mouseRelease(slot, 30, 13, Qt.LeftButton, 0, 10) })
        ev.mouseMove(slot, 120, 13, 30, 0, 0)
        console.log("ROUTE left-slot", m.hovered)
        Qt.quit()
      }
    }
  }
}
