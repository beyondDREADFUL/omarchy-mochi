import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import qs.Commons as Commons

// Every case is a widget with its own copy of the plugin, on a bar strip
// behind everything else. The test drives them with JavaScript over IPC.
ShellRoot {
  id: shell
  readonly property var cases: JSON.parse(Quickshell.env("OW_CASES"))
  property var made: ({})
  Component.onCompleted: Commons.Style.reduceMotionOverride = false
  Variants {
    model: Quickshell.screens
    PanelWindow {
      id: strip
      required property var modelData
      screen: modelData
      anchors { bottom: true; left: true; right: true }
      implicitHeight: 26
      exclusionMode: ExclusionMode.Ignore
      WlrLayershell.layer: WlrLayer.Background
      WlrLayershell.namespace: "omiwink-test"
      mask: Region {}
      color: "transparent"
      Repeater {
        model: shell.cases.filter(c => (c.screen || 0) === Quickshell.screens.indexOf(strip.modelData))
        Item {
          id: slot
          required property var modelData
          required property int index
          function screensChanged() { Quickshell.screensChanged() }
          x: 40 + index * 40
          width: 40; height: 26
          property QtObject bar: QtObject {
            property color barForeground: "#d8dee9"
            property color background: "#2e3440"
            property color urgent: "#bf616a"
            property int barSize: 26
            property bool vertical: false
            property string position: "bottom"
            property bool barHidden: false
            function hideTooltip(t) {}
            function showTooltip(t, x) {}
          }
          Component.onCompleted: {
            const c = Qt.createComponent("file://" + modelData.dir + "/OmiWinkBarWidget.qml")
            const w = c.createObject(slot, Object.assign({ bar: bar, settings: modelData.settings || {} }, modelData.props || {}))
            if (!w) { console.error("CASE", modelData.name, c.errorString()); return }
            const kids = Array.from(w.children)
            shell.made[modelData.name] = { w: w, slot: slot, bar: bar,
              b: kids.find(k => k.triggerPress), m: kids.find(k => k.watches) }
          }
        }
      }
    }
  }
  IpcHandler {
    target: "test"
    function run(name: string, code: string): string {
      const o = shell.made[name]
      if (!o) return "NO CASE " + name
      try {
        const r = (new Function("w", "m", "b", "slot", "bar", "all", code))(o.w, o.m, o.b, o.slot, o.bar, shell.made)
        return r === undefined ? "null" : JSON.stringify(r)
      } catch (e) { return "THREW " + e }
    }
  }
}
