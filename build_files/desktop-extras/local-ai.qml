import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell.Io
import Quickshell.Hyprland
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Local AI bar widget + model-store popout.
//
//   left-click   opens the store panel: pick a runner (gufo / llama.cpp Vulkan),
//                run/stop/reload a downloaded model, edit its per-runner settings
//                (context, sampling, speculative drafter, mmproj, vision), search
//                Hugging Face and install new GGUF repos, and launch the
//                Unsloth Studio desktop app.
//   right-click  quick toggle of the LAST-used model: start it if stopped,
//                unload it if running, using its saved settings + runner.
//
// All model actions go through the `gufo-store` CLI (catalog / run / stop /
// reload / set / toggle-last / search / studio), resolved on PATH (~/.local/bin
// here, /usr/bin in the baked image). The catalog is polled so the status pills
// and the on/off readout stay live. The Vulkan runner uses the Unsloth-managed
// llama.cpp build (~/.unsloth/llama.cpp), which Unsloth refreshes itself.
//
// A running model is accented in tokyo-night green (#9ece6a) so it stands out
// from stopped/incomplete entries; incomplete downloads get a red marker and
// their run button is disabled.
Item {
  id: root

  property var bar
  property string moduleName
  property var settings

  property string robot: "󰙜"

  // Running-model accent (tokyo-night green). Commons.Color has no green token,
  // so this is pinned deliberately to read as "this model is live".
  readonly property color runAccent: "#9ece6a"
  readonly property color brokenColor: "#f38ba8"

  // ---- live state -------------------------------------------------------
  property var catalog: null            // parsed `gufo-store catalog` JSON
  property bool active: false           // any model server unit running
  property real tps: 0                  // displayed decode speed (live while generating)
  property real lastTps: 0              // last completed decode speed (idle fallback)
  property real lastLiveMs: 0           // wall-clock ms of the last live in-flight sample
  property int activePort: 0            // port of the currently-running server
  property real prevTokens: -1          // previous tokens_predicted_total counter
  property real prevTime: 0             // wall-clock ms of the previous sample
  property string lastLabel: ""         // label of the last-used model

  // ---- panel state ------------------------------------------------------
  property bool panelOpen: false
  property bool grabArmed: false
  property string selectedRunner: "gufo"
  property bool runnerChosen: false
  property string expandedModel: ""     // id whose settings editor is open
  property string statusMsg: ""

  // ---- HF search --------------------------------------------------------
  property string searchQuery: ""
  property var searchResults: []
  property bool searching: false

  // ---- settings draft (edited per model+runner) -------------------------
  property string dCtx: ""
  property string dPort: ""
  property string dTemp: ""
  property string dTopK: ""
  property string dTopP: ""
  property string dNgl: ""
  property string dBatch: ""
  property string dThreads: ""
  property string dSpec: ""
  property string dDflash: ""           // speculative drafter GGUF path (gufo)
  property string dMmproj: ""           // vision mmproj GGUF path (gufo)
  property string dVision: ""           // "on" | "off" (gufo)
  property string dMaxTokens: ""        // gufo: default new-token limit
  property string dThink: ""            // gufo: reasoning mode on|off|auto
  property string dEffort: ""           // gufo: reasoning effort level
  property string dSeed: ""             // gufo: RNG seed (-1 random)
  property string dMinP: ""             // gufo: min-p sampling cutoff
  property string dRepeatPenalty: ""    // gufo: repetition penalty
  property string dSessions: ""         // gufo: preallocated GPU sessions
  property string dYarn: ""             // "on" | "off" (gufo YaRN)
  property string dCacheRam: ""         // gufo: RAM-cache bytes, or off
  property string dExtra: ""            // extra server flags, verbatim (both runners)

  readonly property var models: (catalog && catalog.models) ? catalog.models : []

  // Each runner has its own store: gufo lists models gufo installed (plus
  // custom/farm dirs), while llama.cpp lists the GGUFs Unsloth Studio
  // downloaded into the Hugging Face cache and plain local files. A model
  // that is currently running stays visible on both tabs so it can be
  // stopped from either one.
  readonly property var shownModels: {
    var out = []
    var ms = root.models || []
    for (var i = 0; i < ms.length; i++) {
      var r = ((ms[i].runners || {})[root.selectedRunner]) || {}
      if (r.available || root.isActive(ms[i])) out.push(ms[i])
    }
    return out
  }

  implicitWidth: row.implicitWidth + 18
  implicitHeight: bar ? bar.barSize : 26

  // ---- data processes ---------------------------------------------------
  Process {
    id: catalogProc
    command: ["gufo-store", "catalog"]
    stdout: StdioCollector {
      id: catalogOut
      waitForEnd: true
      onStreamFinished: root.applyCatalog(catalogOut.text)
    }
  }

  function applyCatalog(s) {
    try {
      var c = JSON.parse(s)
      root.catalog = c
      var anyActive = false
      var ms = c.models || []
      var ap = 0
      for (var i = 0; i < ms.length; i++) {
        var r = ms[i].runners || {}
        var act = (r.gufo && r.gufo.active) ? r.gufo
                : ((r.vulkan && r.vulkan.active) ? r.vulkan : null)
        if (act) {
          anyActive = true
          if (!ap) {
            // The port may sit at the top level (vulkan runner) or nested
            // under settings (gufo runner); accept either.
            var p = act.port || (act.settings ? act.settings.port : 0)
            if (p) ap = Number(p) || 0
          }
        }
      }
      root.active = anyActive
      root.activePort = ap
      if (c.last) {
        for (var j = 0; j < ms.length; j++)
          if (ms[j].id === c.last.id) { root.lastLabel = ms[j].label; break }
        if (!root.runnerChosen && c.last.runner) root.selectedRunner = c.last.runner
      }
    } catch (e) {
      root.catalog = null
    }
  }

  Process {
    id: statusProc
    command: ["bash", "-c", "cat $HOME/.local/state/omarchy/agent-local/status.json 2>/dev/null"]
    stdout: StdioCollector {
      id: statusOut
      waitForEnd: true
      onStreamFinished: root.applyStatus(statusOut.text)
    }
  }

  function applyStatus(s) {
    try {
      var models = JSON.parse(s).models
      for (var id in models) {
        root.lastTps = Number(models[id].decode_tok_s) || 0
        break
      }
    } catch (e) {
      root.lastTps = 0
    }
  }

  // ---- live decode speed -------------------------------------------------
  // The server exposes Prometheus counters at /metrics that update *during*
  // generation (verified live): tokens_predicted_total climbs per token and
  // requests_processing says whether anything is in flight. The delta between
  // two samples ~2s apart is the current decode speed. requests_processing
  // gates the readout so idle windows can't dilute it: while generating we
  // show the live rate, right after a request ends we hold it briefly, and
  // when idle we fall back to the last completed request's average.
  Process {
    id: metricsProc
    command: ["bash", "-c", "true"]
    stdout: StdioCollector {
      id: metricsOut
      waitForEnd: true
      onStreamFinished: root.applyMetrics(metricsOut.text)
    }
  }

  function numMetric(text, name) {
    var m = String(text).match(new RegExp("^" + name + " ([0-9.eE+-]+)", "m"))
    return m ? Number(m[1]) : -1
  }

  function fetchMetrics() {
    if (root.activePort <= 0) {
      root.tps = root.lastTps
      return
    }
    if (metricsProc.running) return
    metricsProc.command = ["curl", "-s", "--max-time", "2",
                          "http://127.0.0.1:" + root.activePort + "/metrics"]
    metricsProc.running = true
  }

  function applyMetrics(text) {
    var tok = root.numMetric(text, "llamacpp:tokens_predicted_total")
    var gauge = root.numMetric(text, "llamacpp:predicted_tokens_seconds")
    var proc = root.numMetric(text, "llamacpp:requests_processing")
    var now = Date.now()
    var live = 0
    if (tok >= 0) {
      if (root.prevTokens >= 0 && tok >= root.prevTokens) {
        var dt = (now - root.prevTime) / 1000
        if (dt > 0) live = (tok - root.prevTokens) / dt
      }
      // tok < prevTokens means the server restarted and the counter reset:
      // resync without computing a (negative) rate.
      root.prevTokens = tok
      root.prevTime = now
    }
    if (proc > 0 && live > 0) {
      // Generating: show the true in-flight rate, refreshed every poll.
      root.tps = live
      root.lastLiveMs = now
    } else if (proc > 0) {
      // Generating but this is the burst's first sample: keep previous value.
    } else if (now - root.lastLiveMs < 4000 && root.tps > 0) {
      // Request just finished: hold the last live rate briefly instead of
      // snapping to the completion average.
    } else if (gauge > 0) {
      root.tps = gauge
    } else {
      root.tps = root.lastTps
    }
  }

  // Refresh the live speed every 2 seconds (the catalog/status poll stays at
  // 3s; only the speed readout needs the tighter cadence).
  Timer {
    id: metricsPoll
    interval: 2000
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: root.fetchMetrics()
  }

  // Generic action process: runs a gufo-store subcommand and reports the result.
  Process {
    id: actProc
    command: ["gufo-store", "help"]
    stdout: StdioCollector {
      id: actOut
      waitForEnd: true
      onStreamFinished: root.applyAct(actOut.text)
    }
    stderr: StdioCollector {
      id: actErr
      waitForEnd: true
      onStreamFinished: root.applyActErr(actErr.text)
    }
  }

  function act(args) {
    actProc.command = ["gufo-store"].concat(args)
    actProc.running = true
  }

  function applyAct(s) {
    var t = String(s || "").trim()
    if (t) root.statusMsg = t
    root.refresh()
  }

  function applyActErr(s) {
    var t = String(s || "").trim()
    if (t) root.statusMsg = t
    root.refresh()
  }

  Process {
    id: searchProc
    command: ["gufo-store", "help"]
    stdout: StdioCollector {
      id: searchOut
      waitForEnd: true
      onStreamFinished: root.applySearch(searchOut.text)
    }
  }

  function applySearch(s) {
    root.searching = false
    try {
      root.searchResults = JSON.parse(s)
    } catch (e) {
      root.searchResults = []
    }
  }

  function refresh() {
    if (!catalogProc.running) catalogProc.running = true
    if (!statusProc.running) statusProc.running = true
  }

  Timer {
    id: poll
    interval: 3000
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: root.refresh()
  }

  // ---- helpers ----------------------------------------------------------
  function isActive(m) {
    var r = m.runners || {}
    return (r.gufo && r.gufo.active) || (r.vulkan && r.vulkan.active)
  }

  function activeRunnerName(m) {
    var r = m.runners || {}
    if (r.gufo && r.gufo.active) return "gufo"
    if (r.vulkan && r.vulkan.active) return "vulkan"
    return ""
  }

  // ---- actions ----------------------------------------------------------
  function toggleLast() {
    root.act(["toggle-last"])
  }

  function runModel(m) {
    root.act(["run", m.id, "--runner", root.selectedRunner])
  }

  function stopModel(m) {
    root.act(["stop", m.id])
  }

  function reloadModel(m) {
    root.act(["reload", m.id, "--runner", root.selectedRunner])
  }

  function launchStudio() {
    // Fire-and-forget: cmd_studio detaches the AppImage via setsid.
    if (bar) bar.run("gufo-store studio")
    else root.act(["studio"])
  }

  function openSettings(m) {
    root.expandedModel = m.id
    var s = ((m.runners || {})[root.selectedRunner] || {}).settings || {}
    root.dCtx = s.ctx !== undefined ? String(s.ctx) : ""
    root.dPort = s.port !== undefined ? String(s.port) : ""
    root.dTemp = s.temp !== undefined ? String(s.temp) : ""
    root.dTopK = s.top_k !== undefined ? String(s.top_k) : ""
    root.dTopP = s.top_p !== undefined ? String(s.top_p) : ""
    root.dNgl = s.ngl !== undefined ? String(s.ngl) : ""
    root.dBatch = s.batch !== undefined ? String(s.batch) : ""
    root.dThreads = s.threads !== undefined ? String(s.threads) : ""
    root.dSpec = s.speculative !== undefined && s.speculative !== null ? String(s.speculative) : ""
    root.dDflash = s.dflash_model !== undefined && s.dflash_model !== null ? String(s.dflash_model) : ""
    root.dMmproj = s.mmproj !== undefined && s.mmproj !== null ? String(s.mmproj) : ""
    root.dVision = s.vision === true ? "on" : "off"
    root.dMaxTokens = s.max_tokens !== undefined ? String(s.max_tokens) : ""
    root.dThink = s.think !== undefined && s.think !== null ? String(s.think) : ""
    root.dEffort = s.reasoning_effort !== undefined && s.reasoning_effort !== null ? String(s.reasoning_effort) : ""
    root.dSeed = s.seed !== undefined ? String(s.seed) : ""
    root.dMinP = s.min_p !== undefined ? String(s.min_p) : ""
    root.dRepeatPenalty = s.repeat_penalty !== undefined ? String(s.repeat_penalty) : ""
    root.dSessions = s.sessions !== undefined ? String(s.sessions) : ""
    root.dYarn = s.yarn === true ? "on" : "off"
    root.dCacheRam = s.cache_ram !== undefined && s.cache_ram !== null ? String(s.cache_ram) : ""
    root.dExtra = s.extra !== undefined && s.extra !== null ? String(s.extra) : ""
    // The editor is appended below the model list; scroll it into view once
    // the layout has grown, otherwise it can open below the visible card.
    Qt.callLater(root.scrollToSettings)
  }

  function scrollToSettings() {
    if (!scroller || !settingsEditor) return
    var maxY = Math.max(0, scroller.contentHeight - scroller.height)
    scroller.contentY = Math.max(0, Math.min(settingsEditor.y - 8, maxY))
  }

  function saveSettings() {
    var id = root.expandedModel
    if (!id) return
    var args = ["set", id, "--runner", root.selectedRunner]
    if (root.dCtx) args = args.concat(["--ctx", root.dCtx])
    if (root.dPort) args = args.concat(["--port", root.dPort])
    if (root.dTemp) args = args.concat(["--temp", root.dTemp])
    if (root.dTopK) args = args.concat(["--top-k", root.dTopK])
    if (root.dTopP) args = args.concat(["--top-p", root.dTopP])
    if (root.dExtra) args = args.concat(["--extra", root.dExtra])
    if (root.selectedRunner === "vulkan") {
      if (root.dNgl) args = args.concat(["--ngl", root.dNgl])
      if (root.dBatch) args = args.concat(["--batch", root.dBatch])
      if (root.dThreads) args = args.concat(["--threads", root.dThreads])
    } else {
      // gufo: speculative drafter + vision (mmproj)
      if (root.dSpec) args = args.concat(["--speculative", root.dSpec])
      if (root.dDflash) args = args.concat(["--dflash-model", root.dDflash])
      if (root.dMmproj) args = args.concat(["--mmproj", root.dMmproj])
      args = args.concat(["--vision", root.dVision === "on" ? "on" : "off"])
      // gufo: RUN SETTINGS knobs (reasoning, sampling, cache)
      if (root.dMaxTokens) args = args.concat(["--max-tokens", root.dMaxTokens])
      if (root.dThink) args = args.concat(["--think", root.dThink])
      if (root.dEffort) args = args.concat(["--reasoning-effort", root.dEffort])
      if (root.dSeed) args = args.concat(["--seed", root.dSeed])
      if (root.dMinP) args = args.concat(["--min-p", root.dMinP])
      if (root.dRepeatPenalty) args = args.concat(["--repeat-penalty", root.dRepeatPenalty])
      if (root.dSessions) args = args.concat(["--sessions", root.dSessions])
      if (root.dCacheRam) args = args.concat(["--cache-ram", root.dCacheRam])
      args = args.concat(["--yarn", root.dYarn === "on" ? "on" : "off"])
    }
    root.act(args)
  }

  function toggleVision() {
    root.dVision = (root.dVision === "on") ? "off" : "on"
  }

  function toggleYarn() {
    root.dYarn = (root.dYarn === "on") ? "off" : "on"
  }

  function resetSettings() {
    var id = root.expandedModel
    if (!id) return
    root.act(["set", id, "--runner", root.selectedRunner, "--reset"])
  }

  function doSearch() {
    var q = root.searchQuery.trim()
    if (!q) return
    root.searching = true
    root.searchResults = []
    searchProc.command = ["gufo-store", "search", q, "--json"]
    searchProc.running = true
  }

  function installModel(repo) {
    if (bar) bar.run("omarchy-launch-floating-terminal-with-presentation gufo-models install " + repo)
    root.panelOpen = false
  }

  // Complete a broken model from an already-installed shared part or the Hub.
  // On the gufo tab also rewrite the DFlash2 head tensors, so "repair" leaves
  // the model actually runnable. Downloads/conversion are long, hence the
  // floating terminal (same pattern as install).
  function repairModel(m) {
    var cmd = "gufo-store repair " + m.id
    if (root.selectedRunner === "gufo") cmd += " --convert"
    if (bar) bar.run("omarchy-launch-floating-terminal-with-presentation " + cmd)
    root.panelOpen = false
  }

  // ---- bar face ---------------------------------------------------------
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
      color: root.active ? root.runAccent : (bar ? bar.foreground : "white")
      opacity: root.active ? 1 : 0.45
      font.family: bar ? bar.fontFamily : "monospace"
      font.pixelSize: 13
    }

    Text {
      text: root.active
        ? (root.tps > 0 ? root.tps.toFixed(0) + " t/s" : "on")
        : "off"
      visible: !bar || !bar.vertical
      color: root.active ? root.runAccent : (bar ? bar.urgent : "#f38ba8")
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
      if (mouse.button === Qt.RightButton) {
        root.toggleLast()
      } else {
        root.panelOpen = !root.panelOpen
        if (root.panelOpen) root.refresh()
      }
    }
    onEntered: if (bar) bar.showTooltip(root,
      "Local AI — right-click: toggle last model (" + (root.lastLabel || "none") + ")" +
      " · left-click: model store")
    onExited: if (bar) bar.hideTooltip(root)
  }

  // ---- store popout -----------------------------------------------------
  PopupCard {
    id: storePanel
    anchorItem: root
    bar: root.bar
    owner: "local-ai-store"
    open: root.panelOpen
    // Not "click": PopupCard's built-in grab would clear on the very click
    // that opens the panel (the bar widget is outside the popup window).
    // Instead, grabArmed + HyprlandFocusGrab at the bottom of this file arm
    // the grab just after that click settles, so outside clicks dismiss.
    triggerMode: "manual"
    contentWidth: 480
    contentHeight: storePanel.fittedContentHeight(panelCol.implicitHeight)

    ColumnLayout {
      id: panelCol
      anchors.fill: parent
      spacing: 8

      // Header: title + Studio launch + close. Stays pinned while the body
      // scrolls, so the panel can always be dismissed.
      RowLayout {
        Layout.fillWidth: true
        spacing: 8

        Text {
          text: "Local model store"
          color: Commons.Color.popups.text
          font.pixelSize: 14
          font.bold: true
          Layout.alignment: Qt.AlignVCenter
        }
        Item { Layout.fillWidth: true }

        Button {
          text: "Unsloth Studio ↗"
          tooltipText: "Open the Unsloth Studio desktop app"
          onClicked: root.launchStudio()
        }
        Button {
          text: "✕"
          tooltipText: "close"
          onClicked: root.panelOpen = false
        }
      }

      // Everything below the header scrolls. The settings editor plus the
      // install section is taller than a 1080p (or scaled) screen, and the
      // popup is capped to the work area -- without this the lower fields and
      // Save/Close buttons were simply clipped and unreachable.
      Flickable {
        id: scroller
        Layout.fillWidth: true
        Layout.fillHeight: true
        implicitHeight: bodyCol.implicitHeight
        contentWidth: width
        contentHeight: bodyCol.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds

        ColumnLayout {
          id: bodyCol
          width: scroller.width
          spacing: 10

      // Runner toggle.
      RowLayout {
        Layout.fillWidth: true
        spacing: 8

        Text {
          text: "Runner:"
          color: Commons.Color.muted
          font.pixelSize: 11
          Layout.alignment: Qt.AlignVCenter
        }
        Button {
          text: "gufo"
          selected: root.selectedRunner === "gufo"
          tooltipText: "gufo — ROCm, DFlash2 speculative decoding, vision via mmproj"
          onClicked: { root.selectedRunner = "gufo"; root.runnerChosen = true }
        }
        Button {
          text: "llama.cpp"
          selected: root.selectedRunner === "vulkan"
          tooltipText: "Unsloth-managed llama.cpp (Vulkan) — no DFlash2"
          onClicked: { root.selectedRunner = "vulkan"; root.runnerChosen = true }
        }
        Item { Layout.fillWidth: true }
      }

      Text {
        text: root.selectedRunner === "gufo"
          ? "gufo: ROCm GPU, DFlash2 speculative drafting, image input via mmproj."
          : "llama.cpp: Unsloth-managed Vulkan build (no DFlash2 drafter / mmproj)."
        color: Commons.Color.muted
        font.pixelSize: 11
        Layout.fillWidth: true
        wrapMode: Text.Wrap
      }

      // Model list.
      Text {
        text: "Models"
        color: Commons.Color.muted
        font.pixelSize: 11
        font.bold: true
      }

      Column {
        id: modelCol
        Layout.fillWidth: true
        spacing: 8

          Repeater {
            model: root.shownModels
            delegate: RowLayout {
              width: modelCol.width
              spacing: 8

              required property var modelData

              // Left accent bar — green while the model is running.
              Rectangle {
                Layout.preferredWidth: 3
                Layout.fillHeight: true
                radius: 2
                color: root.runAccent
                opacity: root.isActive(modelData) ? 0.85 : 0
              }

              ColumnLayout {
                Layout.fillWidth: true
                spacing: 2

                // Top line: label + status pill + actions, right-aligned.
                RowLayout {
                  Layout.fillWidth: true
                  spacing: 8

                  Text {
                    text: modelData.label
                    color: root.isActive(modelData) ? root.runAccent : Commons.Color.popups.text
                    font.pixelSize: 12
                    font.bold: root.isActive(modelData)
                    elide: Text.ElideRight
                    Layout.fillWidth: true
                    Layout.alignment: Qt.AlignVCenter
                  }

                  // status pill (green when running, shows which runner)
                  Rectangle {
                    width: statusRow.implicitWidth + 12
                    height: 18
                    radius: 9
                    color: root.isActive(modelData) ? root.runAccent : "transparent"
                    opacity: root.isActive(modelData) ? 0.16 : 1
                    border.color: root.isActive(modelData) ? root.runAccent : Commons.Color.muted
                    border.width: 1
                    Layout.alignment: Qt.AlignVCenter

                    Row {
                      id: statusRow
                      anchors.centerIn: parent
                      spacing: 3
                      Text {
                        text: root.isActive(modelData)
                          ? "● " + root.activeRunnerName(modelData)
                          : "○ stopped"
                        color: root.isActive(modelData) ? root.runAccent : Commons.Color.muted
                        font.pixelSize: 10
                      }
                    }
                  }

                  Button {
                    text: "repair"
                    visible: modelData.broken
                    tooltipText: (modelData.broken_reason || "incomplete files") +
                      " — complete them" + (modelData.repo ? " from " + modelData.repo : "")
                    onClicked: root.repairModel(modelData)
                  }
                  Button {
                    text: root.isActive(modelData) ? "stop" : "run"
                    enabled: !modelData.broken
                    tooltipText: modelData.broken
                      ? (modelData.broken_reason || "files incomplete") + " — repair first"
                      : ""
                    onClicked: root.isActive(modelData) ? root.stopModel(modelData) : root.runModel(modelData)
                  }
                  Button {
                    text: "reload"
                    visible: root.isActive(modelData)
                    onClicked: root.reloadModel(modelData)
                  }
                  Button {
                    text: "⚙"
                    tooltipText: "settings"
                    selected: root.expandedModel === modelData.id
                    onClicked: {
                      if (root.expandedModel === modelData.id) root.expandedModel = ""
                      else root.openSettings(modelData)
                    }
                  }
                }

                // Subtitle: quant + size + store, then the red reason when
                // the weights are incomplete (repair button sits above).
                Text {
                  text: modelData.quant + " · " + modelData.size_gib + " GiB · " +
                        (modelData.source === "unsloth" ? "unsloth"
                         : modelData.source === "local" ? "local" : "gufo") +
                        (modelData.broken
                          ? " · " + (modelData.broken_reason || "incomplete") + " — repair to run"
                          : "")
                  color: modelData.broken ? root.brokenColor : Commons.Color.muted
                  font.pixelSize: 10
                  Layout.alignment: Qt.AlignLeft
                  wrapMode: Text.Wrap
                  Layout.fillWidth: true
                }
              }
            }
          }

          // Empty store (e.g. Vulkan before anything was downloaded).
          Text {
            width: modelCol.width
            visible: root.shownModels.length === 0
            text: root.selectedRunner === "vulkan"
              ? "No llama.cpp models yet. Download one in Unsloth Studio — it appears here automatically."
              : "No gufo models yet. Install one below or with `gufo model install`."
            color: Commons.Color.muted
            font.pixelSize: 11
            wrapMode: Text.Wrap
          }
      }

      // The llama.cpp store is Unsloth Studio's: models are downloaded there
      // and show up here from its Hugging Face cache.
      RowLayout {
        Layout.fillWidth: true
        visible: root.selectedRunner === "vulkan"
        spacing: 8
        Text {
          text: "llama.cpp models are managed by Unsloth Studio."
          color: Commons.Color.muted
          font.pixelSize: 11
          wrapMode: Text.Wrap
          Layout.fillWidth: true
        }
        Button {
          text: "open studio"
          tooltipText: "download / manage GGUF models for the Vulkan runner"
          onClicked: root.launchStudio()
        }
      }

      // Settings editor (shown when a model's gear is clicked). Per model+runner.
      ColumnLayout {
        id: settingsEditor
        Layout.fillWidth: true
        visible: root.expandedModel !== ""
        spacing: 6

        Rectangle { height: 1; Layout.fillWidth: true; color: Commons.Color.popups.border }

        Text {
          text: "Settings — " + root.expandedModel + "  (" +
                (root.selectedRunner === "gufo" ? "gufo" : "llama.cpp") + ")"
          color: Commons.Color.popups.text
          font.pixelSize: 12
          font.bold: true
        }

        // context
        RowLayout {
          Layout.fillWidth: true; spacing: 8
          Text { text: "context"; color: Commons.Color.muted; font.pixelSize: 11
                 Layout.preferredWidth: 88; Layout.alignment: Qt.AlignVCenter }
          TextField { text: root.dCtx; placeholderText: "0 = model default"
            onTextEdited: root.dCtx = text
            onAccepted: root.saveSettings(); Layout.fillWidth: true }
        }

        // port
        RowLayout {
          Layout.fillWidth: true; spacing: 8
          Text { text: "port"; color: Commons.Color.muted; font.pixelSize: 11
                 Layout.preferredWidth: 88; Layout.alignment: Qt.AlignVCenter }
          TextField { text: root.dPort; placeholderText: "serve port"
            onTextEdited: root.dPort = text
            onAccepted: root.saveSettings(); Layout.fillWidth: true }
        }

        // temperature
        RowLayout {
          Layout.fillWidth: true; spacing: 8
          Text { text: "temperature"; color: Commons.Color.muted; font.pixelSize: 11
                 Layout.preferredWidth: 88; Layout.alignment: Qt.AlignVCenter }
          TextField { text: root.dTemp; placeholderText: "sampling temp"
            onTextEdited: root.dTemp = text
            onAccepted: root.saveSettings(); Layout.fillWidth: true }
        }

        // top-k / top-p
        RowLayout {
          Layout.fillWidth: true; spacing: 8
          Text { text: "top-k / p"; color: Commons.Color.muted; font.pixelSize: 11
                 Layout.preferredWidth: 88; Layout.alignment: Qt.AlignVCenter }
          RowLayout {
            Layout.fillWidth: true; spacing: 6
            TextField { text: root.dTopK; placeholderText: "k"
              onTextEdited: root.dTopK = text
              onAccepted: root.saveSettings(); Layout.fillWidth: true }
            TextField { text: root.dTopP; placeholderText: "p"
              onTextEdited: root.dTopP = text
              onAccepted: root.saveSettings(); Layout.fillWidth: true }
          }
        }

        // ---- gufo-only: speculative drafter + vision ----
        RowLayout {
          Layout.fillWidth: true; spacing: 8
          visible: root.selectedRunner === "gufo"
          Text { text: "speculative"; color: Commons.Color.muted; font.pixelSize: 11
                 Layout.preferredWidth: 88; Layout.alignment: Qt.AlignVCenter }
          TextField { text: root.dSpec; placeholderText: "dflash2 | mtp | off"
            onTextEdited: root.dSpec = text
            onAccepted: root.saveSettings(); Layout.fillWidth: true }
        }

        RowLayout {
          Layout.fillWidth: true; spacing: 8
          visible: root.selectedRunner === "gufo"
          Text { text: "drafter"; color: Commons.Color.muted; font.pixelSize: 11
                 Layout.preferredWidth: 88; Layout.alignment: Qt.AlignVCenter }
          TextField { text: root.dDflash; placeholderText: "DFlash2 drafter GGUF path"
            onTextEdited: root.dDflash = text
            onAccepted: root.saveSettings(); Layout.fillWidth: true }
        }

        RowLayout {
          Layout.fillWidth: true; spacing: 8
          visible: root.selectedRunner === "gufo"
          Text { text: "mmproj"; color: Commons.Color.muted; font.pixelSize: 11
                 Layout.preferredWidth: 88; Layout.alignment: Qt.AlignVCenter }
          TextField { text: root.dMmproj; placeholderText: "vision mmproj GGUF path"
            onTextEdited: root.dMmproj = text
            onAccepted: root.saveSettings(); Layout.fillWidth: true }
        }

        RowLayout {
          Layout.fillWidth: true; spacing: 8
          visible: root.selectedRunner === "gufo"
          Text { text: "vision"; color: Commons.Color.muted; font.pixelSize: 11
                 Layout.preferredWidth: 88; Layout.alignment: Qt.AlignVCenter }
          Button {
            text: root.dVision === "on" ? "on" : "off"
            selected: root.dVision === "on"
            tooltipText: "use the mmproj vision model (image input)"
            onClicked: root.toggleVision()
          }
          Item { Layout.fillWidth: true }
        }

        // ---- gufo-only: RUN SETTINGS knobs (reasoning, sampling, cache) ----
        RowLayout {
          Layout.fillWidth: true; spacing: 8
          visible: root.selectedRunner === "gufo"
          Text { text: "max tokens"; color: Commons.Color.muted; font.pixelSize: 11
                 Layout.preferredWidth: 88; Layout.alignment: Qt.AlignVCenter }
          TextField { text: root.dMaxTokens; placeholderText: "-1 = until EOS"
            onTextEdited: root.dMaxTokens = text
            onAccepted: root.saveSettings(); Layout.fillWidth: true }
        }

        RowLayout {
          Layout.fillWidth: true; spacing: 8
          visible: root.selectedRunner === "gufo"
          Text { text: "reasoning"; color: Commons.Color.muted; font.pixelSize: 11
                 Layout.preferredWidth: 88; Layout.alignment: Qt.AlignVCenter }
          RowLayout {
            Layout.fillWidth: true; spacing: 6
            TextField { text: root.dThink; placeholderText: "think: on|off|auto"
              onTextEdited: root.dThink = text
              onAccepted: root.saveSettings(); Layout.fillWidth: true }
            TextField { text: root.dEffort; placeholderText: "effort: auto..max"
              onTextEdited: root.dEffort = text
              onAccepted: root.saveSettings(); Layout.fillWidth: true }
          }
        }

        RowLayout {
          Layout.fillWidth: true; spacing: 8
          visible: root.selectedRunner === "gufo"
          Text { text: "seed / min-p"; color: Commons.Color.muted; font.pixelSize: 11
                 Layout.preferredWidth: 88; Layout.alignment: Qt.AlignVCenter }
          RowLayout {
            Layout.fillWidth: true; spacing: 6
            TextField { text: root.dSeed; placeholderText: "seed (-1 random)"
              onTextEdited: root.dSeed = text
              onAccepted: root.saveSettings(); Layout.fillWidth: true }
            TextField { text: root.dMinP; placeholderText: "min-p"
              onTextEdited: root.dMinP = text
              onAccepted: root.saveSettings(); Layout.fillWidth: true }
          }
        }

        RowLayout {
          Layout.fillWidth: true; spacing: 8
          visible: root.selectedRunner === "gufo"
          Text { text: "repeat pen."; color: Commons.Color.muted; font.pixelSize: 11
                 Layout.preferredWidth: 88; Layout.alignment: Qt.AlignVCenter }
          TextField { text: root.dRepeatPenalty; placeholderText: "1.0 = disabled"
            onTextEdited: root.dRepeatPenalty = text
            onAccepted: root.saveSettings(); Layout.fillWidth: true }
        }

        RowLayout {
          Layout.fillWidth: true; spacing: 8
          visible: root.selectedRunner === "gufo"
          Text { text: "sessions"; color: Commons.Color.muted; font.pixelSize: 11
                 Layout.preferredWidth: 88; Layout.alignment: Qt.AlignVCenter }
          TextField { text: root.dSessions; placeholderText: "preallocated GPU sessions"
            onTextEdited: root.dSessions = text
            onAccepted: root.saveSettings(); Layout.fillWidth: true }
        }

        RowLayout {
          Layout.fillWidth: true; spacing: 8
          visible: root.selectedRunner === "gufo"
          Text { text: "yarn"; color: Commons.Color.muted; font.pixelSize: 11
                 Layout.preferredWidth: 88; Layout.alignment: Qt.AlignVCenter }
          Button {
            text: root.dYarn === "on" ? "on" : "off"
            selected: root.dYarn === "on"
            tooltipText: "YaRN long-context scaling (--enable-yarn)"
            onClicked: root.toggleYarn()
          }
          Item { Layout.fillWidth: true }
        }

        RowLayout {
          Layout.fillWidth: true; spacing: 8
          visible: root.selectedRunner === "gufo"
          Text { text: "cache RAM"; color: Commons.Color.muted; font.pixelSize: 11
                 Layout.preferredWidth: 88; Layout.alignment: Qt.AlignVCenter }
          TextField { text: root.dCacheRam; placeholderText: "bytes, or off"
            onTextEdited: root.dCacheRam = text
            onAccepted: root.saveSettings(); Layout.fillWidth: true }
        }

        // ---- vulkan-only: ngl / batch / threads ----
        RowLayout {
          Layout.fillWidth: true; spacing: 8
          visible: root.selectedRunner === "vulkan"
          Text { text: "GPU layers"; color: Commons.Color.muted; font.pixelSize: 11
                 Layout.preferredWidth: 88; Layout.alignment: Qt.AlignVCenter }
          TextField { text: root.dNgl; placeholderText: "ngl (99 = all)"
            onTextEdited: root.dNgl = text
            onAccepted: root.saveSettings(); Layout.fillWidth: true }
        }

        RowLayout {
          Layout.fillWidth: true; spacing: 8
          visible: root.selectedRunner === "vulkan"
          Text { text: "batch"; color: Commons.Color.muted; font.pixelSize: 11
                 Layout.preferredWidth: 88; Layout.alignment: Qt.AlignVCenter }
          TextField { text: root.dBatch; placeholderText: "2048"
            onTextEdited: root.dBatch = text
            onAccepted: root.saveSettings(); Layout.fillWidth: true }
        }

        RowLayout {
          Layout.fillWidth: true; spacing: 8
          visible: root.selectedRunner === "vulkan"
          Text { text: "threads"; color: Commons.Color.muted; font.pixelSize: 11
                 Layout.preferredWidth: 88; Layout.alignment: Qt.AlignVCenter }
          TextField { text: root.dThreads; placeholderText: "0 = auto"
            onTextEdited: root.dThreads = text
            onAccepted: root.saveSettings(); Layout.fillWidth: true }
        }

        // ---- both runners: extra arguments escape hatch + reset ----
        RowLayout {
          Layout.fillWidth: true; spacing: 8
          Text { text: "extra args"; color: Commons.Color.muted; font.pixelSize: 11
                 Layout.preferredWidth: 88; Layout.alignment: Qt.AlignVCenter }
          TextField { text: root.dExtra; placeholderText: "extra server flags, verbatim"
            onTextEdited: root.dExtra = text
            onAccepted: root.saveSettings(); Layout.fillWidth: true }
        }

        RowLayout {
          Layout.fillWidth: true; spacing: 8
          Item { Layout.fillWidth: true }
          Button {
            text: "reset all"
            tooltipText: "clear this model's saved settings (back to runner defaults)"
            onClicked: root.resetSettings()
          }
        }
      }

      // HF search + install for the gufo store. The Vulkan store is filled by
      // Unsloth Studio instead (button above), so this section is gufo-only.
      Rectangle {
        height: 1; Layout.fillWidth: true
        color: Commons.Color.popups.border
        visible: root.selectedRunner === "gufo"
      }

      Text {
        text: "Search Hugging Face (GGUF, gufo store)"
        color: Commons.Color.muted
        font.pixelSize: 11
        font.bold: true
        visible: root.selectedRunner === "gufo"
      }

      RowLayout {
        Layout.fillWidth: true
        spacing: 8
        visible: root.selectedRunner === "gufo"
        TextField {
          id: searchField
          Layout.fillWidth: true
          text: root.searchQuery
          placeholderText: "e.g. Qwen4 GGUF"
          onTextChanged: root.searchQuery = text
          onAccepted: root.doSearch()
        }
        Button {
          text: root.searching ? "…" : "search"
          onClicked: root.doSearch()
        }
      }

      Flickable {
        Layout.fillWidth: true
        Layout.preferredHeight: root.searchResults.length > 0 ? Math.min(140, searchCol.implicitHeight) : 0
        contentHeight: searchCol.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        visible: root.selectedRunner === "gufo" && root.searchResults.length > 0

        Column {
          id: searchCol
          width: parent.width
          spacing: 4

          Repeater {
            model: root.searchResults
            delegate: RowLayout {
              width: searchCol.width
              spacing: 8
              required property var modelData

              Text {
                text: modelData.id
                color: Commons.Color.popups.text
                font.pixelSize: 11
                elide: Text.ElideRight
                Layout.fillWidth: true
              }
              Text {
                text: Math.round(modelData.downloads / 1000) + "k dl"
                color: Commons.Color.muted
                font.pixelSize: 10
              }
              Button {
                text: "install"
                onClicked: root.installModel(modelData.id)
              }
            }
          }
        }
      }

      // Status / result message.
      Text {
        text: root.statusMsg
        color: Commons.Color.muted
        font.pixelSize: 10
        Layout.fillWidth: true
        wrapMode: Text.Wrap
        visible: root.statusMsg !== ""
      }
        }
      }
    }
  }

  // Outside-click dismissal. The grab is armed a moment after the panel opens
  // so the opening click (which lands on the bar, outside the popup window)
  // cannot clear it immediately. Once armed, a click anywhere outside the
  // panel or the bar closes the panel.
  Timer {
    id: grabArm
    interval: 220
    onTriggered: root.grabArmed = true
  }

  onPanelOpenChanged: {
    root.grabArmed = false
    if (root.panelOpen) grabArm.restart()
    else grabArm.stop()
  }

  HyprlandFocusGrab {
    active: root.panelOpen && root.grabArmed
    windows: storePanel.anchorWindow ? [storePanel, storePanel.anchorWindow] : [storePanel]
    onCleared: if (root.panelOpen) root.panelOpen = false
  }
}
