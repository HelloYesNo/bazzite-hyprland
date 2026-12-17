#!/usr/bin/env python3
"""Patch the Omarchy agents panel with a per-model run-settings editor.

Adds a gear button to each local-model line that opens LocalModelSettings.qml,
a friendlier editor over `gufo-store set`: one-click presets, plain-language
sections, and controls for context, thinking, memory and speed. Saving
regenerates the model's systemd unit and restarts a running model; Reset
restores the runner defaults.

Idempotent: re-running skips changes already applied, so omarchy-install.sh
re-installing the shell and re-running this is safe. Fails loudly if an anchor
line is missing or appears more than once (an upstream change to Panel.qml),
so a rebuild reports it rather than silently mis-patching -- the same contract
as the bar right-margin patch in desktop-extras.sh section 6.

Usage: agents-panel-settings-patch.py <Panel.qml> <LocalModelSettings.qml src>
"""
import os
import shutil
import sys

# Each change: (name, idempotency marker, anchor, replacement). The anchor must
# appear exactly once in the file; the marker, if already present, means the
# change was applied before and is skipped.
CHANGES = [
    (
        "localActions offers settings",
        'actions.push("settings")',
        '    if (model.unit !== "deactivating") actions.push("toggle")\n    return actions',
        '    if (model.unit !== "deactivating") actions.push("toggle")\n'
        '    if (["active", "inactive", "failed"].indexOf(model.unit) >= 0) actions.push("settings")\n'
        '    return actions',
    ),
    (
        "localActionKinds maps settings",
        'settings: "localSettings"',
        '  readonly property var localActionKinds: ({ update: "localUpdate", share: "localShare", toggle: "localToggle" })',
        '  readonly property var localActionKinds: ({ update: "localUpdate", share: "localShare", toggle: "localToggle", settings: "localSettings" })',
    ),
    (
        "settingsTarget + open/close",
        "function openModelSettings",
        "  // What pressing update means: how much it downloads, once the engine has\n"
        "  // sized it, and that the model restarts.\n"
        "  function updateTip(model) {",
        "  // The model whose run settings are being edited, or null. While it is\n"
        "  // open the panel blocks its own keys so the editor's fields take them;\n"
        "  // Escape closes it again.\n"
        "  property var settingsTarget: null\n"
        "\n"
        "  function openModelSettings(local) {\n"
        "    if (!local || local.host !== \"\") return\n"
        "    root.settingsTarget = localModelState(local) || local\n"
        "  }\n"
        "\n"
        "  function closeModelSettings() {\n"
        "    root.settingsTarget = null\n"
        "  }\n"
        "\n"
        "  // What pressing update means: how much it downloads, once the engine has\n"
        "  // sized it, and that the model restarts.\n"
        "  function updateTip(model) {",
    ),
    (
        "editor modal in the panel content",
        "LocalModelSettings {",
        "      ConfirmDialog {\n        id: deleteConfirm",
        "      // The run-settings editor for one model, opened from its gear. A modal\n"
        "      // over the panel: it blocks the panel's keys so its fields take them,\n"
        "      // and closes itself after a save or on Escape.\n"
        "      LocalModelSettings {\n"
        "        id: modelSettings\n"
        "        anchors.fill: parent\n"
        "        z: 30\n"
        "        model: root.settingsTarget\n"
        "        opened: root.settingsTarget !== null\n"
        "        foreground: root.foreground\n"
        "        fontFamily: root.fontFamily\n"
        "        onClosed: root.closeModelSettings()\n"
        "      }\n"
        "\n"
        "      ConfirmDialog {\n        id: deleteConfirm",
    ),
    (
        "gear action button on the model line",
        "id: localSettings",
        '          onClicked: if (!section.updating) root.runLocalAction(section.local, "update")\n        }',
        '          onClicked: if (!section.updating) root.runLocalAction(section.local, "update")\n'
        "        }\n"
        "\n"
        "        // The model's run settings: context, thinking, memory and speed, in a\n"
        "        // friendlier form than the engine's flags. Editing them regenerates\n"
        "        // the model's unit, and a running model restarts to apply them.\n"
        "        PanelActionButton {\n"
        "          outlined: true\n"
        "          id: localSettings\n"
        "          anchors.verticalCenter: parent.verticalCenter\n"
        "          visible: section.localActions.indexOf(\"settings\") >= 0\n"
        '          iconText: "󰒓"\n'
        '          tooltipText: "Run settings"\n'
        "          foreground: root.foreground\n"
        "          fontFamily: root.fontFamily\n"
        '          hasCursor: root.hasKey("localSettings", section.providerIndex)\n'
        "          onHovered: function(isHovered) { if (isHovered) root.hoverAt(\"localSettings\", section.providerIndex) }\n"
        "          onClicked: root.openModelSettings(section.local)\n"
        "        }",
    ),
    (
        "blocked while the editor is open",
        "inputFocused) || root.settingsTarget !== null",
        "      blocked: root.renaming || root.deleteTarget !== null || (!!addViewLoader.item && addViewLoader.item.inputFocused)",
        "      blocked: root.renaming || root.deleteTarget !== null || (!!addViewLoader.item && addViewLoader.item.inputFocused) || root.settingsTarget !== null",
    ),
]


def main():
    if len(sys.argv) != 3:
        print("usage: agents-panel-settings-patch.py <Panel.qml> <editor-src>", file=sys.stderr)
        return 2
    panel, editor_src = sys.argv[1], sys.argv[2]
    if not os.path.isfile(panel):
        print(f"ERROR: {panel} not found", file=sys.stderr)
        return 1
    if not os.path.isfile(editor_src):
        print(f"ERROR: editor source {editor_src} not found", file=sys.stderr)
        return 1

    # Install the editor beside the panel so Panel.qml can use it as a type.
    editor_dst = os.path.join(os.path.dirname(os.path.abspath(panel)), "LocalModelSettings.qml")
    shutil.copyfile(editor_src, editor_dst)
    os.chmod(editor_dst, 0o644)
    print(f"installed {editor_dst}")

    with open(panel, "r", encoding="utf-8") as f:
        src = f.read()

    applied = skipped = 0
    for name, marker, anchor, replacement in CHANGES:
        if marker in src:
            skipped += 1
            print(f"skip (already applied): {name}")
            continue
        count = src.count(anchor)
        if count != 1:
            print(f"ERROR: anchor for '{name}' found {count} times (expected exactly 1); "
                  f"Panel.qml changed upstream -- not patching", file=sys.stderr)
            return 1
        src = src.replace(anchor, replacement)
        applied += 1
        print(f"applied: {name}")

    with open(panel, "w", encoding="utf-8") as f:
        f.write(src)
    print(f"patched {panel}: {applied} applied, {skipped} skipped")
    return 0


if __name__ == "__main__":
    sys.exit(main())