import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Local AI bar widget + model-store popout.
//
//   left-click   opens the store panel: pick a runner (gufo / llama.cpp Vulkan),
//                run/stop/reload a downloaded model, edit its run settings,
//                search Hugging Face and install new GGUF repos.
//   right-click  quick toggle of the LAST-used model: start it if stopped,
//                unload it if running, using its saved settings + runner.
//
// All model actions go through the `gufo-store` CLI (catalog / run / stop /
// reload / set / toggle-last / search), resolved on PATH (~/.local/bin here,
// /usr/bin in the baked image). The catalog is polled so the status pills and
// the on/off readout stay live. The Vulkan runner uses the Unsloth-managed
// llama.cpp build (~/.unsloth/llama.cpp), which Unsloth refreshes itself.
Item {
  id: root

  property var bar
  property string moduleName
  property var settings

  property string robot: "󰙜"

  // ---- live state -------------------------------------------------------
  property var catalog: null            // parsed `gufo-store catalog` JSON
  property bool active: false           // any model server unit running
  property real tps: 0                  // decode speed from status.json
  property string lastLabel: ""         // label of the last-used model

  // ---- panel state ------------------------------------------------------
  property bool panelOpen: false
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

  readonly property var models: (catalog && catalog.models) ? catalog.models : []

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
      for (var i = 0; i < ms.length; i++) {
        var r = ms[i].runners || {}
        if ((r.gufo && r.gufo.active) || (r.vulkan && r.vulkan.active)) { anyActive = true; break }
      }
      root.active = anyActive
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
        root.tps = Number(models[id].decode_tok_s) || 0
        break
      }
    } catch (e) {
      root.tps = 0
    }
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

  function isActive(m) {
    var r = m.runners || {}
    return (r.gufo && r.gufo.active) || (r.vulkan && r.vulkan.active)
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
    root.dSpec = s.speculative !== undefined ? String(s.speculative) : ""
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
    if (root.selectedRunner === "vulkan") {
      if (root.dNgl) args = args.concat(["--ngl", root.dNgl])
      if (root.dBatch) args = args.concat(["--batch", root.dBatch])
      if (root.dThreads) args = args.concat(["--threads", root.dThreads])
    } else if (root.dSpec) {
      args = args.concat(["--speculative", root.dSpec])
    }
    root.act(args)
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
    // Not "click": PopupCard's click focus-grab clears on the very click that
    // opens the panel (the bar widget is outside the popup window), so the
    // panel would flash open and shut. We dismiss via the widget toggle and a
    // close button instead — the same no-grab philosophy as KeyboardPanel.
    triggerMode: "manual"
    contentWidth: 460
    contentHeight: storePanel.fittedContentHeight(bodyCol.implicitHeight)

    ColumnLayout {
      id: bodyCol
      spacing: 10

      // Header: title + runner toggle.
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
          text: "gufo"
          selected: root.selectedRunner === "gufo"
          onClicked: { root.selectedRunner = "gufo"; root.runnerChosen = true }
        }
        Button {
          text: "llama.cpp"
          selected: root.selectedRunner === "vulkan"
          tooltipText: "Unsloth-managed Vulkan llama.cpp"
          onClicked: { root.selectedRunner = "vulkan"; root.runnerChosen = true }
        }
        Button {
          text: "✕"
          tooltipText: "close"
          onClicked: root.panelOpen = false
        }
      }

      Text {
        text: root.selectedRunner === "gufo"
          ? "Runner: gufo (ROCm, DFlash2 speculative decoding)"
          : "Runner: llama.cpp (Vulkan, Unsloth build — no DFlash2)"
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

      Flickable {
        Layout.fillWidth: true
        Layout.preferredHeight: Math.min(220, modelCol.implicitHeight)
        contentHeight: modelCol.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds

        Column {
          id: modelCol
          width: parent.width
          spacing: 6

          Repeater {
            model: root.models
            delegate: ColumnLayout {
              width: modelCol.width
              spacing: 2

              required property var modelData

              // Top line: label + status pill + actions, right-aligned.
              RowLayout {
                Layout.fillWidth: true
                spacing: 8

                Text {
                  text: modelData.label
                  color: Commons.Color.popups.text
                  font.pixelSize: 12
                  elide: Text.ElideRight
                  Layout.fillWidth: true
                  Layout.alignment: Qt.AlignVCenter
                }

                // status pill
                Rectangle {
                  width: statusRow.implicitWidth + 12
                  height: 18
                  radius: 9
                  color: root.isActive(modelData) ? Commons.Color.accent : "transparent"
                  opacity: root.isActive(modelData) ? 0.18 : 1
                  border.color: root.isActive(modelData) ? Commons.Color.accent : Commons.Color.muted
                  border.width: 1
                  Layout.alignment: Qt.AlignVCenter

                  Row {
                    id: statusRow
                    anchors.centerIn: parent
                    spacing: 4
                    Text {
                      text: root.isActive(modelData) ? "● running" : "○ stopped"
                      color: root.isActive(modelData) ? Commons.Color.accent : Commons.Color.muted
                      font.pixelSize: 10
                    }
                  }
                }

                Button {
                  text: root.isActive(modelData) ? "stop" : "run"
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
                  onClicked: root.openSettings(modelData)
                }
              }

              // Subtitle: quant + size, muted.
              Text {
                text: modelData.quant + " · " + modelData.size_gib + " GiB"
                color: Commons.Color.muted
                font.pixelSize: 10
                Layout.alignment: Qt.AlignLeft
              }
            }
          }
        }
      }

      // Settings editor (shown when a model's gear is clicked).
      ColumnLayout {
        Layout.fillWidth: true
        visible: root.expandedModel !== ""
        spacing: 6

        Rectangle { height: 1; Layout.fillWidth: true; color: Commons.Color.popups.border }

        Text {
          text: "Settings — " + root.expandedModel + " (" + root.selectedRunner + ")"
          color: Commons.Color.popups.text
          font.pixelSize: 12
          font.bold: true
        }

        GridLayout {
          columns: 2
          columnSpacing: 8
          rowSpacing: 6
          Layout.fillWidth: true

          Text { text: "context"; color: Commons.Color.muted; font.pixelSize: 11 }
          TextField { text: root.dCtx; placeholderText: "0 = model default"; onAccepted: root.saveSettings()
            Layout.fillWidth: true }

          Text { text: "port"; color: Commons.Color.muted; font.pixelSize: 11 }
          TextField { text: root.dPort; placeholderText: "port"; onAccepted: root.saveSettings()
            Layout.fillWidth: true }

          Text { text: "temperature"; color: Commons.Color.muted; font.pixelSize: 11 }
          TextField { text: root.dTemp; placeholderText: "sampling temp"; onAccepted: root.saveSettings()
            Layout.fillWidth: true }

          Text { text: "top-k / top-p"; color: Commons.Color.muted; font.pixelSize: 11 }
          RowLayout {
            Layout.fillWidth: true
            spacing: 6
            TextField { text: root.dTopK; placeholderText: "k"; Layout.fillWidth: true }
            TextField { text: root.dTopP; placeholderText: "p"; Layout.fillWidth: true }
          }

          // Runner-specific fields.
          visible: true

          Text { text: root.selectedRunner === "vulkan" ? "GPU layers (ngl)" : "speculative";
                 color: Commons.Color.muted; font.pixelSize: 11
                 visible: root.selectedRunner === "vulkan" || root.selectedRunner === "gufo" }
          TextField { text: root.selectedRunner === "vulkan" ? root.dNgl : root.dSpec
            placeholderText: root.selectedRunner === "vulkan" ? "99 = all" : "dflash2|mtp|off"
            visible: root.selectedRunner === "vulkan" || root.selectedRunner === "gufo"
            onAccepted: root.saveSettings()
            Layout.fillWidth: true }

          Text { text: "batch"; color: Commons.Color.muted; font.pixelSize: 11
                 visible: root.selectedRunner === "vulkan" }
          TextField { text: root.dBatch; placeholderText: "2048"; visible: root.selectedRunner === "vulkan"
            onAccepted: root.saveSettings(); Layout.fillWidth: true }

          Text { text: "threads"; color: Commons.Color.muted; font.pixelSize: 11
                 visible: root.selectedRunner === "vulkan" }
          TextField { text: root.dThreads; placeholderText: "0 = auto"; visible: root.selectedRunner === "vulkan"
            onAccepted: root.saveSettings(); Layout.fillWidth: true }
        }

        RowLayout {
          Layout.alignment: Qt.AlignRight
          spacing: 8
          Button {
            text: "save"
            onClicked: root.saveSettings()
          }
          Button {
            text: "close"
            onClicked: root.expandedModel = ""
          }
        }
      }

      // HF search.
      Rectangle { height: 1; Layout.fillWidth: true; color: Commons.Color.popups.border }

      Text {
        text: "Search Hugging Face (GGUF)"
        color: Commons.Color.muted
        font.pixelSize: 11
        font.bold: true
      }

      RowLayout {
        Layout.fillWidth: true
        spacing: 8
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
        visible: root.searchResults.length > 0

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