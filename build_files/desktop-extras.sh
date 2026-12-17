#!/bin/bash
### Desktop extras: bar widgets, Bazzite keybinding fixes. Everything user-facing
### lands in /etc/skel (new accounts) or /usr/bin (all accounts); /usr is
### read-only bootc, so nothing touches a running account's ~/.config at build
### time -- existing users copy once (noted below).
###
### NVIDIA branch: the local-AI model tooling (gufo-models / gufo-store /
### llm-hold / gufo-dflash2-fix / gufo-agents-status, the local-ai bar widget,
### its shell.json registration, the agents-status timer units and the
### agents-panel run-settings editor) is removed. Those pieces drive the
### AMD-only gufo/ROCm engine, which this image does not carry. The
### GPU-agnostic extras (resources widget, screenshot helper, keybindings, bar
### margin, capture menu, QML tooling) are kept.
###
### Runs AFTER omarchy-install.sh, which creates /etc/skel/.config/{hypr,omarchy}.
set -ouex pipefail

EX=/tmp/desktop-extras

### 1. Helper scripts, image-wide
## sys-resources: one-line CPU/GPU/RAM/GTT stats for the resources widget
## (btop semantics: aggregate all-core average from /proc/stat).
## omarchy-screenshot: Omarchy's screenshot flow without omasnap (needs Qt 6.12,
## Fedora 45 ships 6.8): omarchy-capture-region smart picker -> grim -> save +
## clipboard + notification; honors OMASNAP_SCREENSHOT_DIR / OMARCHY_SCREENSHOT_DIR.
## (gufo-models / gufo-models-menu / gufo-store / gufo-dflash2-fix / llm-hold /
## gufo-agents-status are removed on this NVIDIA branch: they drive the
## AMD-only gufo engine this image does not carry.)
install -m0755 "$EX"/sys-resources \
               "$EX"/omarchy-screenshot \
               /usr/bin/

### 2. Bar widget modules (custom QML, type: "qml" in shell.json)
## resources.qml: btop-style CPU/GPU/RAM/GTT readout with sparkline history,
## per-core tooltip, click opens btop. (local-ai.qml is removed on this NVIDIA
## branch: it is the local-AI model store driven by the AMD-only gufo CLI.)
mkdir -p /etc/skel/.config/omarchy/bar/modules
install -m0644 "$EX"/resources.qml \
    /etc/skel/.config/omarchy/bar/modules/

### 3. Register the widgets in the skel shell.json layout
## resources goes after the tray on the right. Inserted by id (idempotent) so
## upstream layout changes survive. (The local-ai widget is removed on this
## NVIDIA branch: it is the local-AI model store driven by the AMD-only gufo
## CLI.)
SJ=/etc/skel/.config/omarchy/shell.json
if [[ -f $SJ ]] && jq -e '.bar.layout' "$SJ" >/dev/null 2>&1; then
    tmp=$(mktemp)
    ## The |= filter receives the layout array as `.` (no .bar references
    ## inside -- jq re-evaluates filter arguments against the current input).
    ## resources lands after the tray on the right, guarded against duplicates.
    jq '
      if ((.bar.layout.centerEnd + .bar.layout.right) | map(.id) | index("resources")) then .
      else
        .bar.layout.right |= ((map(.id) | index("omarchy.tray")) as $i
          | if $i then .[:$i + 1] + [{"id": "resources", "type": "qml"}] + .[$i + 1:]
            else . + [{"id": "resources", "type": "qml"}] end)
      end
    ' "$SJ" > "$tmp"
    jq empty "$tmp"
    mv "$tmp" "$SJ"
    chmod 0644 "$SJ"
else
    echo "note: $SJ missing or without bar.layout -- widgets not registered" >&2
fi

### 5. Bazzite keybinding fixes (skel bindings.lua)
## omasnap needs Qt 6.12 (Fedora 45 ships 6.8), so screenshots go through the
## omarchy-screenshot helper (region picker + grim + clipboard) installed above;
## Folio (Omarchy's file manager) is built from source by folio-install.sh and
## rebound here; omawrite's upstream binding sits inside the disabled
## preinstalled-apps gate, so it is rebound here too. Appended to the end of the
## skel copy -- the file is otherwise all comments, so upstream updates stay clean.
cat >> /etc/skel/.config/hypr/bindings.lua <<'EOF'

-- === Bazzite-local fixes ===
-- omasnap needs Qt 6.12 (Fedora 45 ships 6.8), so capture with the
-- omarchy-screenshot helper: omarchy-capture-region smart picker -> grim ->
-- ~/Pictures/Screenshots + clipboard (OMASNAP_SCREENSHOT_DIR overrides).
-- Escape in the picker cancels silently.
o.rebind("PRINT", "Screenshot (region picker)", "omarchy-screenshot")
o.rebind("SUPER + CTRL + ALT + C", "Screenshot (region picker)", "omarchy-screenshot")
-- omawrite is built from source (omarchy-apps.sh), but its upstream binding is
-- inside the disabled preinstalled-apps gate (omarchy_preinstalled_bindings =
-- false), so bind it explicitly. { launch = ... } runs it under uwsm-app.
o.rebind("SUPER + SHIFT + W", "Omawrite", { launch = "omawrite" })
-- Folio is built from source (folio-install.sh). { launch = ... } runs it under
-- uwsm-app. folio takes an optional PATH, but no cwd helper is wired, so both
-- open Folio's default (Home) -- same as the Nautilus fallback they replace.
o.rebind("SUPER + SHIFT + F", "File manager", { launch = "folio" })
o.rebind("SUPER + ALT + SHIFT + F", "File manager (current folder)", { launch = "folio" })
-- omacalc is built from source (omarchy-apps.sh), but its upstream binding sits
-- inside the disabled preinstalled-apps gate, so bind it explicitly. { launch =
-- ... } runs it under uwsm-app.
o.rebind("SUPER + SHIFT + Q", "Calculator", { launch = "omacalc" })
o.rebind("XF86Calculator", "Calculator", { launch = "omacalc" })
-- cliamp (music TUI) and herdr (agent TUI) are opt-in: install them with the
-- ujust recipes (ujust cliamp-install / ujust herdr-install), which drop the
-- binaries in ~/.local/bin. The upstream bindings are gated off here, so bind
-- them explicitly; { tui = ..., focus = true } routes through the existing
-- omarchy-launch-or-focus-tui helper (app id org.omarchy.<name>). Until the
-- app is installed the key opens a terminal that exits at once; after
-- `ujust <name>-install` the same key launches it. herdr's upstream binding is
-- { omarchy = "terminal-herdr" }, which resolves to a pruned helper, so it is
-- rebound to the tui path instead.
o.rebind("SUPER + SHIFT + ALT + M", "Music TUI", { tui = "cliamp", focus = true })
o.rebind("SUPER + CTRL + RETURN", "Herdr", { tui = "herdr", focus = true })
EOF

### 6. Bar edge-to-edge (right margin)
## Omarchy keeps an ~18px gap between the rightmost bar widget and the screen
## edge: RightModules anchors to parent.right with anchors.rightMargin:
## Style.space(8) in the read-only Bar.qml. Tighten it so the right edge reads
## edge-to-edge. Build-time only (the installed Bar.qml is read-only at runtime)
## and guarded: the target line is unique, so an upstream change is reported
## rather than silently mis-patched. omarchy-install.sh re-installs the shell on
## every build before this runs, so the patch is reapplied each time.
BAR_QML=/usr/share/omarchy/shell/plugins/bar/Bar.qml
if [[ -f $BAR_QML ]] && grep -qF 'anchors.rightMargin: Style.space(8)' "$BAR_QML"; then
    sed -i 's/anchors\.rightMargin: Style\.space(8)/anchors.rightMargin: Style.space(2)/' "$BAR_QML"
    echo "bar right margin -> Style.space(2) (edge-to-edge)"
else
    echo "note: Bar.qml right-margin line not found; bar keeps the upstream margin" >&2
fi

### 7. Capture-menu screenshot button
## The vendored omarchy-capture-screenshot execs omasnap, which needs Qt 6.12
## (Fedora 45 ships 6.8), so the menu's Screenshot entry would do nothing.
## Replace it with a delegating wrapper around the omarchy-screenshot helper,
## keeping the omarchy: metadata header so omarchy's help stays accurate.
## Guarded: omarchy-install.sh re-vendors the tree before this runs, so the
## upstream script is always what gets patched; anything else is reported.
CS=/usr/share/omarchy/bin/omarchy-capture-screenshot
if [[ -f $CS ]] && grep -q 'exec omasnap' "$CS"; then
    cat > "$CS" <<'WRAP'
#!/bin/bash
# omarchy:summary=Take a screenshot
# omarchy:group=capture
# omarchy:args=[smart|region|windows|fullscreen] [copy|save]
# omarchy:examples=omarchy screenshot | omarchy capture screenshot region
# omarchy:aliases=omarchy screenshot
#
# Bazzite-local: upstream execs omasnap, which needs Qt 6.12 (Fedora 45 ships
# 6.8). The omarchy-screenshot helper reproduces the flow with the same region
# picker screen recording uses; copy/save both always happen.
exec omarchy-screenshot "$@"
WRAP
    chmod 0755 "$CS"
    echo "omarchy-capture-screenshot -> omarchy-screenshot (omasnap unavailable)"
else
    echo "note: $CS missing or already patched; capture menu keeps upstream script" >&2
fi

### 8. QML tooling for the bar widgets (qmllint / qml)
## The bar widgets in section 2 are QML. qt6-qtdeclarative -- already pulled in
## by quickshell-install.sh as a build dep -- ships the QML linter and runtime,
## but Fedora exposes them only as qmllint-qt6 and under /usr/lib64/qt6/bin, so
## plain `qmllint` / `qml` are not on PATH. Symlink the standard names (guarded:
## skip a name that is already taken or whose target is missing) so the widgets
## can be checked without launching the shell:
##   qmllint ~/.config/omarchy/bar/modules/resources.qml
## Exit 0 with no parse errors = structurally valid. The qs.Commons / qs.Ui /
## Quickshell.* "failed to import" warnings are expected outside the running
## shell -- the qs.* prefix and Quickshell.* resolve inside quickshell, not to a
## standalone qmllint -- so treat import warnings as noise and act only on
## syntax/structure errors. `qml` is the runtime and needs a display, so it is
## for interactive checks, not headless validation.
for t in qmllint qml; do
    src="/usr/lib64/qt6/bin/$t"
    if [[ -e $src && ! -e /usr/bin/$t ]]; then
        ln -s "$src" "/usr/bin/$t"
    fi
done

### 10. Existing accounts
## /etc/skel only covers accounts created later. An existing account gets the
## same stack by copying once:
##   mkdir -p ~/.config/omarchy/bar/modules
##   cp /etc/skel/.config/omarchy/bar/modules/*.qml ~/.config/omarchy/bar/modules/
## and copy the skel hypr bindings (~/.config/hypr/bindings.lua is a full copy;
## replacing it drops the old hyprshot screenshot rebinds for the new
## omarchy-screenshot ones -- if you edited yours, swap the appended
## "Bazzite-local fixes" block for the skel copy's instead):
##   cp /etc/skel/.config/hypr/bindings.lua ~/.config/hypr/bindings.lua
## and add {"id":"resources","type":"qml"} to ~/.config/omarchy/shell.json
## (right after omarchy.tray), then restart the shell (kill the quickshell
## process; the omarchy-launch-shell wrapper respawns it). The helper scripts in
## /usr/bin are already on PATH for every account.
## (The gufo-models / gufo-store / llm-hold helpers and the gufo-agents-status
## timer are not part of this NVIDIA image, so there is nothing to enable for
## them; the agents panel keeps working through omarchy-models / the
## omarchy-local-ai engine, which this image still carries.)

echo "Installed desktop extras: resources bar widget, omarchy-screenshot helper"
echo "+ capture-menu wiring, bar edge-to-edge margin, QML tooling, and Bazzite"
echo "keybinding fixes in skel"