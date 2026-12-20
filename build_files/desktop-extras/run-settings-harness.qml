import QtQuick
import Quickshell
import Quickshell.Wayland
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Standalone harness for the agents-panel run-settings editor: opens
// LocalModelSettings over a real model row without touching the running
// shell's panel, so the dialog can be inspected (and saved) headlessly.
// Ships as its own quickshell project under /usr/share/gufo-test (installed
// as shell.qml beside symlinks to Commons/Ui and the patched editor, which
// resolves same-directory like the patched panel); launch with
// ujust run-settings-test, or directly:
//   quickshell -p /usr/share/gufo-test
// The probe line shows the gufo-store JSON the editor's Process resolves to;
// the editor itself loads the live settings and saves through the same CLI
// the panel's gear uses, so a save here exercises the real path. Quit with
// the button below the dialog (or: pkill -f run-settings-harness).
ShellRoot {
    Variants {
        model: Quickshell.screens

    PanelWindow {
        required property var modelData
        screen: modelData
        anchors { top: true; bottom: true; left: true; right: true }
        color: "#7f000000"
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.namespace: "run-settings-harness"
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

        Item {
            anchors.fill: parent

            Rectangle { anchors.fill: parent; color: "#60101418" }

            Process {
                id: probe
                command: ["gufo-store", "settings", "qwen4-35b-a3b-iq3-xxs", "--json"]
                running: true
                stdout: StdioCollector {
                    waitForEnd: true
                    onStreamFinished: probeLabel.text = "gufo-store probe: " + text.slice(0, 120)
                }
            }

            Text {
                id: probeLabel
                anchors { top: parent.top; left: parent.left; margins: 8 }
                color: Commons.Color.accent
                font.pixelSize: 12
                text: "gufo-store probe: running..."
            }

            // Panel-card scale: the agents panel body is ~441x635, the tightest
            // surface the editor has to fit (its card clamps to parent-32 and
            // the body flick scrolls there).
            Item {
                anchors.centerIn: parent
                width: 441
                height: 635

                LocalModelSettings {
                    id: harnessEditor
                    anchors.fill: parent
                    model: ({ id: "qwen4-35b-a3b-iq3-xxs", recipe: "qwen4-35b-a3b-iq3-xxs",
                             name: "Qwen4-35B-A3B-GSQ-RC0 IQ3_XXS", runner: "gufo" })
                    opened: true
                    // opened/model are set at creation, so their changed signals
                    // never fire; kick the load explicitly once initialized.
                    Component.onCompleted: Qt.callLater(reload)
                }
            }

            Button {
                anchors { bottom: parent.bottom; right: parent.right; margins: 8 }
                text: "Quit harness"
                onClicked: Qt.quit()
            }
        }
    }
    }
}