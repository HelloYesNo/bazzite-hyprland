import QtQuick
import Quickshell.Io

// Local AI bar widget: shows the gufo Qwen4 service state + decode speed,
// toggles it on click, opens the model browser on right-click.
Item {
  id: root

  property var bar
  property string moduleName
  property var settings

  readonly property string unit: "gufo-serve-qwen4.service"
  readonly property string altUnit: "gufo-serve-qwen4-iq2s.service"
  readonly property string modelLabel: "Qwen4-35B-A3B (gufo)"

  property bool active: false
  property real tps: 0
  property string robot: "󰙜"

  implicitWidth: row.implicitWidth + 18
  implicitHeight: bar ? bar.barSize : 26

  Process {
    id: stateProc
    // The served model has two interchangeable units (IQ3_XXS / IQ2_S quants,
    // same DFlash2 draft + mmproj); only one runs at a time, so the widget is
    // active when either is up.
    command: ["bash", "-c",
      "systemctl --user is-active --quiet " + root.unit + " && echo active || " +
      "{ systemctl --user is-active --quiet " + root.altUnit + " && echo active || echo inactive; }"]
    stdout: StdioCollector {
      id: stateOut
      waitForEnd: true
      onStreamFinished: root.applyState(stateOut.text)
    }
  }

  function applyState(text) {
    root.active = String(text || "").trim() === "active"
  }

  Process {
    id: statusProc
    // status.json is kept in step by gufo-agents-status.timer; it carries the
    // latest measured decode speed from the service journal.
    command: ["bash", "-c", "cat $HOME/.local/state/omarchy/agent-local/status.json 2>/dev/null"]
    stdout: StdioCollector {
      id: statusOut
      waitForEnd: true
      onStreamFinished: root.applyStatus(statusOut.text)
    }
  }

  function applyStatus(text) {
    try {
      var models = JSON.parse(text).models
      for (var id in models) {
        root.tps = Number(models[id].decode_tok_s) || 0
        break
      }
    } catch (e) {
      root.tps = 0
    }
  }

  function probe() {
    if (!stateProc.running) stateProc.running = true
    if (!statusProc.running) statusProc.running = true
  }

  function toggle() {
    // Stop is a no-op on an inactive unit, so stopping both is safe whichever
    // of the two quants is running; starting always brings up the default one.
    if (root.active)
      bar.run("systemctl --user stop " + root.unit + "; systemctl --user stop " + root.altUnit)
    else
      bar.run("systemctl --user start " + root.unit)
    refresh.restart()
  }

  Timer {
    id: poll
    interval: 2000
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: root.probe()
  }
  Timer {
    id: refresh
    interval: 1200
    onTriggered: root.probe()
  }

  Rectangle {
    id: hoverBg
    anchors.centerIn: parent
    width: row.implicitWidth + 16
    height: parent.height - 4
    radius: 6
    color: mouseArea.containsMouse ? (bar ? bar.foreground : "white") : "transparent"
    opacity: mouseArea.containsMouse ? 0.12 : 0
    Behavior on opacity { NumberAnimation { duration: 120 } }
  }

  Row {
    id: row
    anchors.centerIn: parent
    spacing: 6

    Text {
      text: root.robot
      visible: !bar || !bar.vertical
      color: bar ? bar.foreground : "white"
      opacity: root.active ? 1 : 0.45
      font.family: bar ? bar.fontFamily : "monospace"
      font.pixelSize: 13
    }

    Text {
      text: root.active
        ? (root.tps > 0 ? root.tps.toFixed(0) + " t/s" : "on")
        : "off"
      visible: !bar || !bar.vertical
      color: root.active
        ? (bar ? bar.foreground : "white")
        : (bar ? bar.urgent : "#f38ba8")
      font.family: bar ? bar.fontFamily : "monospace"
      font.pixelSize: 12
    }
  }

  MouseArea {
    id: mouseArea
    anchors.fill: parent
    hoverEnabled: true
    acceptedButtons: Qt.LeftButton | Qt.RightButton
    onClicked: function (mouse) {
      if (mouse.button === Qt.RightButton)
        bar.run("omarchy-launch-floating-terminal-with-presentation gufo-models-menu")
      else
        root.toggle()
    }
    onEntered: if (bar) bar.showTooltip(root, "Local AI: " + root.modelLabel +
      (root.active ? " — running, click to stop" : " — stopped, click to start") +
      " · right-click: model browser")
    onExited: if (bar) bar.hideTooltip(root)
  }
}