import QtQuick
import Quickshell.Io

// System resources bar widget: CPU / GPU / RAM / GPU-memory (GTT) readout,
// btop-style. Data comes from sys-resources (sysfs + /proc), resolved on PATH
// (~/.local/bin here; /usr/bin in the baked image),
// polled every 3s. A small Canvas sparkline keeps the recent CPU/GPU/RAM
// history; clicking opens the full btop TUI; the hover tooltip shows the
// per-core breakdown as block bars.
Item {
  id: root

  property var bar
  property string moduleName
  property var settings

  property int cpu: 0
  property int gpu: 0
  property real ramUsed: 0
  property real ramTotal: 0
  property real gttUsed: 0
  property real gttTotal: 0
  property real vramUsed: 0
  property real vramTotal: 0
  property string load: ""
  property var cores: []

  // Rolling history for the sparkline (newest last).
  readonly property int histMax: 38
  property var histCpu: []
  property var histGpu: []
  property var histRam: []

  implicitWidth: row.implicitWidth + 18
  implicitHeight: bar ? bar.barSize : 26

  function gib(bytes) {
    return (Number(bytes) / 1073741824).toFixed(1)
  }

  function pushHist(arr, value) {
    arr.push(value)
    if (arr.length > root.histMax) arr.shift()
  }

  Process {
    id: proc
    command: ["bash", "-c", "sys-resources"]
    stdout: StdioCollector {
      id: resOut
      waitForEnd: true
      onStreamFinished: root.applyStats(resOut.text)
    }
  }

  function applyStats(text) {
    var parts = String(text || "").trim().split(/\s+/)
    for (var i = 0; i < parts.length; i++) {
      var eq = parts[i].indexOf("=")
      if (eq < 0) continue
      var key = parts[i].slice(0, eq)
      var val = parts[i].slice(eq + 1)
      if (key === "cpu") root.cpu = parseInt(val, 10) || 0
      else if (key === "gpu") root.gpu = parseInt(val, 10) || 0
      // sys-resources reports RAM in KiB (proc/meminfo), unlike the byte
      // values the sysfs memory fields carry; normalize to bytes here.
      else if (key === "ram_used") root.ramUsed = (Number(val) || 0) * 1024
      else if (key === "ram_total") root.ramTotal = (Number(val) || 0) * 1024
      else if (key === "vram_used") root.vramUsed = Number(val) || 0
      else if (key === "vram_total") root.vramTotal = Number(val) || 0
      else if (key === "gtt_used") root.gttUsed = Number(val) || 0
      else if (key === "gtt_total") root.gttTotal = Number(val) || 0
      else if (key === "cores") {
        var list = []
        var nums = val.split(",")
        for (var j = 0; j < nums.length; j++) list.push(parseInt(nums[j], 10) || 0)
        root.cores = list
      }
      else if (key === "load") root.load = val
    }
    root.pushHist(root.histCpu, root.cpu)
    root.pushHist(root.histGpu, root.gpu)
    root.pushHist(root.histRam, root.ramTotal > 0 ? (root.ramUsed / root.ramTotal) * 100 : 0)
    graph.requestPaint()
  }

  Timer {
    id: poll
    interval: 3000
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: if (!proc.running) proc.running = true
  }

  // --- btop-style hover detail: per-core block bars + memory totals ---------
  function coreBar(pct) {
    var n = Math.round(pct / 12.5)
    if (n > 8) n = 8
    if (n < 0) n = 0
    var s = ""
    for (var i = 0; i < 8; i++) s += i < n ? "\u2588" : "\u2591"
    return s
  }

  function pad(n, w) {
    var s = String(n)
    while (s.length < w) s = " " + s
    return s
  }

  readonly property string detail: {
    var lines = ["CPU " + root.cpu + "% avg \u00b7 " + root.cores.length + " cores"]
    for (var i = 0; i < root.cores.length; i += 2) {
      var l = "  " + pad(i, 2) + " " + root.coreBar(root.cores[i]) + " " + pad(root.cores[i], 3) + "%"
      if (i + 1 < root.cores.length)
        l += "    " + pad(i + 1, 2) + " " + root.coreBar(root.cores[i + 1]) + " " + pad(root.cores[i + 1], 3) + "%"
      lines.push(l)
    }
    lines.push("GPU " + root.gpu + "% \u00b7 VRAM " + root.gib(root.vramUsed) + "/" + root.gib(root.vramTotal) +
               " GiB \u00b7 GTT " + root.gib(root.gttUsed) + "/" + root.gib(root.gttTotal) + " GiB")
    lines.push("RAM " + root.gib(root.ramUsed) + "/" + root.gib(root.ramTotal) + " GiB \u00b7 load " + root.load)
    lines.push("click: open btop")
    return lines.join("\n")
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
    spacing: 8

    // Sparkline: CPU filled area, GPU and RAM as lines; newest sample at the
    // right edge. Colors follow the bar theme where possible.
    Canvas {
      id: graph
      visible: !bar || !bar.vertical
      width: 78
      height: 16
      onPaint: {
        var ctx = getContext("2d")
        ctx.clearRect(0, 0, width, height)
        var w = width
        var h = height
        var step = w / (root.histMax - 1)
        var fg = bar ? bar.foreground : "#c0caf5"

        function drawSeries(arr, fill, stroke, alpha) {
          var n = arr.length
          if (n < 2) return
          var x0 = w - (n - 1) * step
          ctx.beginPath()
          ctx.moveTo(x0, h - (arr[0] / 100) * h)
          for (var i = 1; i < n; i++)
            ctx.lineTo(x0 + i * step, h - (arr[i] / 100) * h)
          if (fill) {
            ctx.save()
            ctx.globalAlpha = 0.18
            ctx.lineTo(w, h)
            ctx.lineTo(x0, h)
            ctx.closePath()
            ctx.fillStyle = stroke
            ctx.fill()
            ctx.restore()
          }
          ctx.save()
          ctx.globalAlpha = alpha
          ctx.strokeStyle = stroke
          ctx.lineWidth = 1
          ctx.lineJoin = "round"
          ctx.stroke()
          ctx.restore()
        }

        drawSeries(root.histCpu, true, fg, 0.9)
        drawSeries(root.histGpu, false, "#bb9af7", 0.9)
        drawSeries(root.histRam, false, "#9ece6a", 0.75)
      }
      onWidthChanged: requestPaint()
      onHeightChanged: requestPaint()
    }

    Text {
      id: label
      text: bar && bar.vertical
        ? root.cpu + "\u00b7" + root.gpu + "\u00b7" + (root.ramUsed / 1073741824).toFixed(0)
        : "CPU " + root.cpu + "%  GPU " + root.gpu + "%  RAM " +
          (root.ramUsed / 1073741824).toFixed(1) + "/" + (root.ramTotal / 1073741824).toFixed(1) + "G  GTT " +
          (root.gttUsed / 1073741824).toFixed(1) + "G"
      color: (root.cpu > 85 || root.gpu > 85)
        ? (bar ? bar.urgent : "#f38ba8")
        : (bar ? bar.foreground : "white")
      font.family: bar ? bar.fontFamily : "monospace"
      font.pixelSize: 12
    }
  }

  MouseArea {
    id: mouseArea
    anchors.fill: parent
    hoverEnabled: true
    onClicked: if (bar) bar.run("omarchy-launch-or-focus-tui btop")
    onEntered: if (bar) bar.showTooltip(root, root.detail)
    onExited: if (bar) bar.hideTooltip(root)
  }
}