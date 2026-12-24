// Run-settings editor for one local model, opened from the agents panel's
// gear button. A friendlier surface over `gufo-store set`: one-click presets,
// plain-language sections, and controls that match what the engine actually
// accepts. Saving regenerates the model's systemd unit; gufo-store restarts a
// running model so the change takes effect immediately. Reset restores the
// runner defaults.
import QtQuick
import QtQuick.Controls
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

Item {
  id: root

  // Handed over by the panel: the model being edited (a local-model state with
  // `recipe`/`name`, or a line ref with `target`) and the theme tokens.
  property var model: null
  property bool opened: false
  property QtObject bar: null
  property color foreground: Commons.Color.foreground
  property color accent: Commons.Color.accent
  property color dim: Qt.darker(foreground, 1.55)
  property color surface: Commons.Color.popups.background
  property string fontFamily: Style.font.family

  signal closed()
  // Panel resizes change what the body flick can afford; the card height binds
  // to the flick, so the hook lives here (root/scrim), not on the card.
  onHeightChanged: if (cardColumn) cardColumn.updateBodyHeight()

  readonly property string modelId: model ? String(model.recipe || model.target || "") : ""
  readonly property string modelName: model ? String(model.name || model.recipe || model.target || "") : ""

  // ---- draft: what the form shows, committed on Save ----
  property int dCtx: 0
  property int dMaxTokens: -1
  property string dThink: "auto"
  property string dEffort: "medium"
  property int dBudget: -1
  property bool dYarn: false
  property string dCacheRam: "off"      // "off" or a byte count as a string
  property int dSessions: 0
  property int dSeed: -1
  property string dMinP: "0.05"
  property string dRepeatPenalty: "1.10"
  property string dExtra: ""

  property bool advancedOpen: false
  property bool loaded: false
  property bool busy: false
  property string statusText: ""
  property string statusKind: ""        // "" | "ok" | "err"

  // ---- typed-number commit ----
  // The Basic SpinBox ships a plain TextInput as contentItem: Return and blur
  // never commit it, and the style's spin arrows are inert indicators, so a
  // typed value used to be dropped on Save. Wire each field's input to a
  // commit here (the file we own) instead of patching upstream NumberField.
  function commitField(nf, prop) {
    var input = nf.field.contentItem
    var v = parseInt(input.text, 10)
    if (isNaN(v)) { input.text = nf.field.displayText; return }
    var c = Math.max(nf.from, Math.min(nf.to, v))
    root[prop] = c
    input.text = String(c)
  }
  function wireField(nf, prop) {
    var input = nf.field.contentItem
    input.accepted.connect(function() { root.commitField(nf, prop) })
    input.activeFocusChanged.connect(function() { if (!input.activeFocus) root.commitField(nf, prop) })
  }
  // Presets/reload move the value behind a field whose text binding typing
  // already broke; re-sync the visible text when the field is not focused.
  function refreshField(nf) {
    var input = nf.field.contentItem
    if (!input.activeFocus) input.text = nf.field.displayText
  }

  // ---- one-click presets ----
  readonly property var presets: [
    { name: "Balanced",     ctx: 0,     maxTokens: 2048, think: "auto", effort: "medium", budget: -1,   yarn: false, cacheRam: "off",        sessions: 0, seed: -1, minP: "0.05", repeatPenalty: "1.10", extra: "" },
    { name: "Long context", ctx: 131072, maxTokens: 4096, think: "auto", effort: "high",   budget: -1,   yarn: false, cacheRam: "off",        sessions: 0, seed: -1, minP: "0.05", repeatPenalty: "1.10", extra: "" },
    { name: "Speed first",  ctx: 4096,  maxTokens: 1024, think: "off",  effort: "low",    budget: 0,    yarn: false, cacheRam: "2147483648", sessions: 4, seed: -1, minP: "0.05", repeatPenalty: "1.05", extra: "" },
    { name: "Thinking",     ctx: 16384, maxTokens: 8192, think: "on",   effort: "high",   budget: 8192, yarn: false, cacheRam: "off",        sessions: 0, seed: -1, minP: "0.05", repeatPenalty: "1.10", extra: "" }
  ]

  function applyPreset(p) {
    dCtx = p.ctx; dMaxTokens = p.maxTokens; dThink = p.think; dEffort = p.effort
    dBudget = p.budget; dYarn = p.yarn; dCacheRam = p.cacheRam; dSessions = p.sessions
    dSeed = p.seed; dMinP = p.minP; dRepeatPenalty = p.repeatPenalty; dExtra = p.extra
    refreshFields()
    statusText = "Preset “" + p.name + "” — press Save to apply"
    statusKind = ""
  }

  function refreshFields() {
    root.refreshField(ctxField)
    root.refreshField(maxTokensField)
    root.refreshField(budgetField)
    root.refreshField(sessionsField)
    root.refreshField(seedField)
  }

  // ---- RAM-cache label <-> byte value ----
  readonly property var cacheRamOptions: ["off", "1 GiB", "2 GiB", "4 GiB", "8 GiB"]
  function cacheRamLabel(v) {
    if (v === "off" || v === "" || v === "0") return "off"
    var n = Number(v)
    var gi = Math.round(n / 1073741824)
    if (gi > 0 && Math.abs(n - gi * 1073741824) < 1073741824 * 0.25) return gi + " GiB"
    return "off"
  }
  function cacheRamFromLabel(label) {
    switch (label) {
      case "1 GiB": return "1073741824"
      case "2 GiB": return "2147483648"
      case "4 GiB": return "4294967296"
      case "8 GiB": return "8589934592"
      default: return "off"
    }
  }

  // ---- what Save will change, in plain language ----
  readonly property string summary: {
    var parts = []
    parts.push(dCtx > 0 ? "ctx " + dCtx : "ctx auto")
    parts.push(dMaxTokens >= 0 ? "max tokens " + dMaxTokens : "max tokens unlimited")
    if (dThink === "off") parts.push("thinking off")
    else parts.push("thinking " + dThink + " · " + dEffort
      + (dBudget > 0 ? " · budget " + dBudget : (dBudget === 0 ? " · budget off" : "")))
    if (dYarn) parts.push("YaRN on")
    if (dCacheRam !== "off") parts.push("RAM cache " + cacheRamLabel(dCacheRam))
    if (dSessions > 0) parts.push("sessions " + dSessions)
    if (dSeed >= 0) parts.push("seed " + dSeed)
    var ex = dExtra.trim()
    if (ex !== "") parts.push("extra " + ex)
    return parts.join("   ·   ")
  }

  // ---- load the model's current settings ----
  Process {
    id: loadProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var txt = String(text).trim()
        root.loaded = true
        if (!txt) return
        try {
          const g = (JSON.parse(txt).gufo) || {}
          root.dCtx = Number(g.ctx) || 0
          root.dMaxTokens = g.max_tokens === undefined || g.max_tokens === null ? -1 : Number(g.max_tokens)
          root.dThink = g.think || "auto"
          root.dEffort = g.reasoning_effort || "medium"
          root.dBudget = g.reasoning_budget === undefined || g.reasoning_budget === null ? -1 : Number(g.reasoning_budget)
          root.dYarn = g.yarn === true
          root.dCacheRam = g.cache_ram === undefined || g.cache_ram === null || g.cache_ram === "" ? "off" : String(g.cache_ram)
          root.dSessions = Number(g.sessions) || 0
          root.dSeed = g.seed === undefined || g.seed === null ? -1 : Number(g.seed)
          root.dMinP = g.min_p === undefined || g.min_p === null ? "0.05" : String(g.min_p)
          root.dRepeatPenalty = g.repeat_penalty === undefined || g.repeat_penalty === null ? "1.10" : String(g.repeat_penalty)
          root.dExtra = g.extra === undefined || g.extra === null ? "" : String(g.extra)
          refreshFields()
        } catch (e) {
          root.statusText = "Could not read the current settings"
          root.statusKind = "err"
        }
      }
    }
    onExited: root.busy = false
  }

  // ---- save / reset ----
  Process {
    id: saveProc
    stderr: StdioCollector { id: saveErr }
    onExited: function(code) {
      root.busy = false
      if (code === 0) {
        root.statusText = "Saved — a running model restarts with the new settings"
        root.statusKind = "ok"
        loadProc.command = ["gufo-store", "settings", root.modelId, "--json"]
        loadProc.running = true
        closeTimer.start()
      } else {
        root.statusText = String(saveErr.text).trim() || "Save failed"
        root.statusKind = "err"
      }
    }
  }
  Process {
    id: resetProc
    stderr: StdioCollector { id: resetErr }
    onExited: function(code) {
      root.busy = false
      if (code === 0) {
        root.statusText = "Reset to the model's defaults"
        root.statusKind = "ok"
        loadProc.command = ["gufo-store", "settings", root.modelId, "--json"]
        loadProc.running = true
      } else {
        root.statusText = String(resetErr.text).trim() || "Reset failed"
        root.statusKind = "err"
      }
    }
  }
  Timer { id: closeTimer; interval: 1100; repeat: false; onTriggered: root.closed() }

  function doSave() {
    if (root.busy || root.modelId === "") return
    root.busy = true
    root.statusText = "Saving…"
    root.statusKind = ""
    var args = ["gufo-store", "set", root.modelId, "--runner", "gufo",
      "--ctx", String(root.dCtx),
      "--max-tokens", String(root.dMaxTokens),
      "--think", root.dThink,
      "--reasoning-budget", String(root.dBudget),
      "--yarn", root.dYarn ? "on" : "off",
      "--cache-ram", root.dCacheRam,
      "--sessions", String(root.dSessions),
      "--seed", String(root.dSeed)]
    // gufo rejects --reasoning-effort while --think is off, so never send it.
    if (root.dThink !== "off") args.push("--reasoning-effort", root.dEffort)
    if (root.dMinP.trim() !== "") args.push("--min-p", root.dMinP.trim())
    if (root.dRepeatPenalty.trim() !== "") args.push("--repeat-penalty", root.dRepeatPenalty.trim())
    if (root.dExtra.trim() !== "") args.push("--extra", root.dExtra.trim())
    saveProc.command = args
    saveProc.running = true
  }

  function doReset() {
    if (root.busy || root.modelId === "") return
    root.busy = true
    root.statusText = "Resetting…"
    root.statusKind = ""
    resetProc.command = ["gufo-store", "set", root.modelId, "--runner", "gufo", "--reset"]
    resetProc.running = true
  }

  // Load on open and whenever the model changes.
  onOpenedChanged: if (opened) reload()
  onModelChanged: if (opened) reload()

  // While the editor is open the panel blocks its own keys, so Escape and
  // Return reach the editor instead of driving the panel cursor.
  Keys.onEscapePressed: function(event) { root.closed(); event.accepted = true }
  Keys.onReturnPressed: function(event) { if (root.loaded && !root.busy) root.doSave(); event.accepted = true }
  function reload() {
    if (modelId === "") return
    loaded = false
    statusText = ""
    statusKind = ""
    loadProc.command = ["gufo-store", "settings", modelId, "--json"]
    loadProc.running = true
  }

  // ---- the modal: scrim + card (ConfirmDialog pattern) ----
  visible: opened
  opacity: opened ? 1 : 0

  Rectangle {
    id: scrim
    anchors.fill: parent
    // Near-opaque wash of the panel background so the panel behind is fully
    // hidden, not merely dimmed (matches ConfirmDialog's scrim treatment).
    color: Util.alpha(Commons.Color.background, 0.7)

    MouseArea { anchors.fill: parent; onClicked: root.closed() }

    BorderSurface {
      id: card
      anchors.centerIn: parent
      width: Math.min(parent.width - Style.space(32), Style.space(680))
      // BorderSurface is a plain Rectangle (implicitHeight 0), and the body is a
      // Flickable (also implicitHeight 0), so the column's implicitHeight does
      // not reserve room for either: sizing the card by it collapsed the card or
      // clipped the flick at the card edge, leaving the tail sections and
      // Save/Reset unreachable. Size the card from the fixed rows plus the
      // flick's actual height; updateBodyHeight keeps the flick within the cap.
      height: Math.min(parent.height - Style.space(32),
        card.contentTopInset + card.contentBottomInset + cardColumn.fixedRows + bodyFlick.height)
      color: root.surface
      borderSpec: Border.localOrSurfaceSpec("popups", "border", Commons.Color.popups.border, Commons.Color.popups.border, Style.normalBorderWidth)
      radius: Style.cornerRadius
      padding: Style.spacing.popupPadding
      clip: true

      // Clicks on the card are swallowed so they don't reach the scrim.
      MouseArea { anchors.fill: parent; onClicked: function(mouse) { mouse.accepted = true } }

      Column {
        id: cardColumn
        // Inset inside the border + padding so the content clears the card edge
        // (ConfirmDialog insets its content the same way).
        x: card.contentLeftInset
        y: card.contentTopInset
        width: card.width - card.contentLeftInset - card.contentRightInset
        spacing: Style.space(12)

        Row {
          id: headerRow
          width: parent.width
          spacing: Style.space(8)
          Column {
            width: parent.width - Style.space(44)
            spacing: Style.space(2)
            Text { text: "Run settings"; color: root.foreground; font.family: root.fontFamily; font.pixelSize: Style.font.title; font.bold: true; textFormat: Text.PlainText }
            Text { text: root.modelName; color: root.dim; font.family: root.fontFamily; font.pixelSize: Style.font.caption; width: parent.width; elide: Text.ElideRight; textFormat: Text.PlainText }
          }
          Button { text: "󰅖"; tooltipText: "Close"; foreground: root.dim; onClicked: root.closed() }
        }

        PanelSeparator { id: sepTop; width: parent.width; foreground: root.dim }

        Column {
          id: presetsCol
          width: parent.width
          spacing: Style.space(6)
          PanelSectionHeader { text: "Presets"; width: parent.width }
          Flow {
            width: parent.width
            spacing: Style.space(8)
            Button { text: "Balanced";     bordered: true; foreground: root.foreground; onClicked: root.applyPreset(root.presets[0]) }
            Button { text: "Long context"; bordered: true; foreground: root.foreground; onClicked: root.applyPreset(root.presets[1]) }
            Button { text: "Speed first";  bordered: true; foreground: root.foreground; onClicked: root.applyPreset(root.presets[2]) }
            Button { text: "Thinking";     bordered: true; foreground: root.foreground; onClicked: root.applyPreset(root.presets[3]) }
          }
        }

        // Height everything except the body: when the panel is too short for the
        // full card, the body Flickable shrinks so the card never overflows its
        // cap and the separator/summary/Save row stay pinned on screen. Without
        // this the clipped tail (Advanced, "This will change", Save/Reset) was
        // unreachable — the body scrollbar only scrolls inside the Flickable.
        readonly property real fixedRows: headerRow.implicitHeight + sepTop.implicitHeight
          + presetsCol.implicitHeight + sepBottom.implicitHeight + changeCol.implicitHeight
          + buttonsRow.implicitHeight + cardColumn.spacing * 6

        function updateBodyHeight() {
          // card.parent is the scrim (the panel body), not the card itself.
          var cap = card.parent.height - Style.space(32)
          var avail = cap - card.contentTopInset - card.contentBottomInset - fixedRows
          // No arbitrary height clamp: when the panel can afford the whole body
          // it gets all of it (nothing left to scroll); only a short panel shrinks
          // the flick, and then the always-on scrollbar reaches the tail sections.
          bodyFlick.height = Math.max(40, Math.min(contentColumn.implicitHeight, avail))
        }

        Flickable {
          id: bodyFlick
          width: parent.width
          height: 40
          contentHeight: contentColumn.implicitHeight
          clip: true
          boundsBehavior: Flickable.StopAtBounds
          // AlwaysOn: on a short panel the Advanced section and Save/Reset are only
          // reachable by dragging this bar; AsNeeded left it invisible until hover.
          ScrollBar.vertical: ScrollBar { policy: ScrollBar.AlwaysOn }

          Column {
            id: contentColumn
            width: parent.width
            spacing: Style.space(14)
            // Section heights change when Advanced opens/closes or fields
            // resize; keep the body clamped to whatever the card can afford.
            onImplicitHeightChanged: cardColumn.updateBodyHeight()

            Column {
              width: parent.width
              spacing: Style.space(8)
              PanelSectionHeader { text: "Context & length"; width: parent.width }
              Column {
                width: parent.width
                spacing: Style.space(10)
                NumberField {
                  id: ctxField
                  label: "Context (tokens)"; from: 0; to: 2097152; stepSize: 1024
                  fieldWidth: parent.width
                  value: root.dCtx; foreground: root.foreground; accent: root.accent; fontFamily: root.fontFamily
                  onModified: function(v) { root.dCtx = v }
                  Component.onCompleted: root.wireField(ctxField, "dCtx")
                }
                NumberField {
                  id: maxTokensField
                  label: "Max new tokens"; from: -1; to: 1048576; stepSize: 256
                  fieldWidth: parent.width
                  value: root.dMaxTokens; foreground: root.foreground; accent: root.accent; fontFamily: root.fontFamily
                  onModified: function(v) { root.dMaxTokens = v }
                  Component.onCompleted: root.wireField(maxTokensField, "dMaxTokens")
                }
              }
              Text { width: parent.width; text: "0 context uses the model's native length · -1 max tokens generates until the context fills"; color: root.dim; font.family: root.fontFamily; font.pixelSize: Style.font.caption; wrapMode: Text.WordWrap; textFormat: Text.PlainText }
            }

            Column {
              width: parent.width
              spacing: Style.space(8)
              PanelSectionHeader { text: "Thinking"; width: parent.width }
              Column {
                width: parent.width
                spacing: Style.space(10)
                Dropdown {
                  width: parent.width
                  label: "Reasoning"; options: ["auto", "on", "off"]
                  value: root.dThink; foreground: root.foreground; fontFamily: root.fontFamily
                  onChanged: function(v) { root.dThink = v }
                }
                Dropdown {
                  width: parent.width
                  label: "Effort"; options: ["auto", "minimal", "low", "medium", "high", "xhigh", "max"]
                  value: root.dEffort; foreground: root.foreground; fontFamily: root.fontFamily
                  onChanged: function(v) { root.dEffort = v }
                }
                NumberField {
                  id: budgetField
                  label: "Budget"; from: -1; to: 1048576; stepSize: 512
                  fieldWidth: parent.width
                  value: root.dBudget; foreground: root.foreground; accent: root.accent; fontFamily: root.fontFamily
                  onModified: function(v) { root.dBudget = v }
                  Component.onCompleted: root.wireField(budgetField, "dBudget")
                }
              }
              Text { width: parent.width; text: "Budget: -1 unlimited · 0 off · tokens spent reasoning before an answer is forced"; color: root.dim; font.family: root.fontFamily; font.pixelSize: Style.font.caption; wrapMode: Text.WordWrap; textFormat: Text.PlainText }
              Text { visible: root.dThink === "off"; width: parent.width; text: "Reasoning effort is ignored while reasoning is off"; color: root.dim; font.family: root.fontFamily; font.pixelSize: Style.font.caption; wrapMode: Text.WordWrap; textFormat: Text.PlainText }
            }

            Column {
              width: parent.width
              spacing: Style.space(8)
              PanelSectionHeader { text: "Memory & speed"; width: parent.width }
              Toggle {
                width: parent.width
                label: "YaRN long context"
                description: "Stretch the context window beyond the model's native length"
                foreground: root.foreground; accent: root.accent; fontFamily: root.fontFamily
                checked: root.dYarn
                onClicked: root.dYarn = !root.dYarn
              }
              Text { visible: root.dYarn; width: parent.width; text: "gufo rejects YaRN while the context stays within the model's native length (Qwen4: 1048576) -- leave it off unless you stretch past native"; color: Commons.Color.urgent; font.family: root.fontFamily; font.pixelSize: Style.font.caption; wrapMode: Text.WordWrap; textFormat: Text.PlainText }
              Column {
                width: parent.width
                spacing: Style.space(10)
                Dropdown {
                  width: parent.width
                  label: "RAM cache"; options: root.cacheRamOptions
                  value: root.cacheRamLabel(root.dCacheRam)
                  foreground: root.foreground; fontFamily: root.fontFamily
                  onChanged: function(v) { root.dCacheRam = root.cacheRamFromLabel(v) }
                }
                NumberField {
                  id: sessionsField
                  label: "GPU sessions"; from: 0; to: 64; stepSize: 1
                  fieldWidth: parent.width
                  value: root.dSessions; foreground: root.foreground; accent: root.accent; fontFamily: root.fontFamily
                  onModified: function(v) { root.dSessions = v }
                  Component.onCompleted: root.wireField(sessionsField, "dSessions")
                }
              }
              Text { width: parent.width; text: "0 sessions is automatic · RAM cache keeps the model hot in memory"; color: root.dim; font.family: root.fontFamily; font.pixelSize: Style.font.caption; wrapMode: Text.WordWrap; textFormat: Text.PlainText }
            }

            Column {
              width: parent.width
              spacing: Style.space(8)
              PanelSectionHeader { text: "Advanced"; width: parent.width }
              Button {
                text: root.advancedOpen ? "Hide advanced" : "Show advanced"
                bordered: true; foreground: root.dim
                onClicked: root.advancedOpen = !root.advancedOpen
              }
              Column {
                visible: root.advancedOpen
                width: parent.width
                spacing: Style.space(10)

                NumberField {
                  id: seedField
                  label: "Seed"; from: -1; to: 2147483647; stepSize: 1
                  fieldWidth: parent.width
                  value: root.dSeed; foreground: root.foreground; accent: root.accent; fontFamily: root.fontFamily
                  onModified: function(v) { root.dSeed = v }
                  Component.onCompleted: root.wireField(seedField, "dSeed")
                }
                Column {
                  width: parent.width
                  spacing: Style.space(4)
                  Text { text: "Min-p"; color: root.dim; font.family: root.fontFamily; font.pixelSize: Style.font.caption; textFormat: Text.PlainText }
                  TextField { width: parent.width; text: root.dMinP; foreground: root.foreground; accent: root.accent; onTextEdited: root.dMinP = text }
                  Text { text: "0 to 1 · default 0.05"; color: root.dim; font.family: root.fontFamily; font.pixelSize: Style.font.caption; textFormat: Text.PlainText }
                }
                Column {
                  width: parent.width
                  spacing: Style.space(4)
                  Text { text: "Repeat penalty"; color: root.dim; font.family: root.fontFamily; font.pixelSize: Style.font.caption; textFormat: Text.PlainText }
                  TextField { width: parent.width; text: root.dRepeatPenalty; foreground: root.foreground; accent: root.accent; onTextEdited: root.dRepeatPenalty = text }
                  Text { text: "1 or higher · default 1.10"; color: root.dim; font.family: root.fontFamily; font.pixelSize: Style.font.caption; textFormat: Text.PlainText }
                }
                Column {
                  width: parent.width
                  spacing: Style.space(4)
                  Text { text: "Extra server flags"; color: root.dim; font.family: root.fontFamily; font.pixelSize: Style.font.caption; textFormat: Text.PlainText }
                  TextField { width: parent.width; text: root.dExtra; placeholderText: "--no-mmap --grc 0"; foreground: root.foreground; accent: root.accent; onTextEdited: root.dExtra = text }
                }
                Text { width: parent.width; text: "Seed -1 is random · extra flags are passed to the server verbatim"; color: root.dim; font.family: root.fontFamily; font.pixelSize: Style.font.caption; wrapMode: Text.WordWrap; textFormat: Text.PlainText }
              }
            }
          }
        }

        PanelSeparator { id: sepBottom; width: parent.width; foreground: root.dim }

        Column {
          id: changeCol
          width: parent.width
          spacing: Style.space(6)
          PanelSectionHeader { text: "This will change"; width: parent.width }
          Text {
            width: parent.width
            text: root.loaded ? root.summary : "Loading current settings…"
            textFormat: Text.PlainText
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            wrapMode: Text.WordWrap
          }
          Text {
            visible: root.statusText !== ""
            width: parent.width
            text: root.statusText
            textFormat: Text.PlainText
            color: root.statusKind === "err" ? Commons.Color.urgent : (root.statusKind === "ok" ? Commons.Color.accent : root.dim)
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            wrapMode: Text.WordWrap
          }
        }

        Row {
          id: buttonsRow
          width: parent.width
          spacing: Style.space(8)
          // Spacer pushes the buttons right. It must flex to the leftover
          // width: a fixed parent.width spacer makes the Row wider than the
          // card, painting Save/Reset outside it.
          Item {
            width: Math.max(0, buttonsRow.width - resetBtn.implicitWidth
              - saveBtn.implicitWidth - buttonsRow.spacing * 2)
            height: 1
          }
          Button { id: resetBtn; text: "Reset"; bordered: true; foreground: root.dim; enabled: !root.busy; onClicked: root.doReset() }
          Button { id: saveBtn; text: "Save"; selected: true; foreground: root.foreground; enabled: !root.busy && root.loaded; onClicked: root.doSave() }
        }
      }
    }
  }
}