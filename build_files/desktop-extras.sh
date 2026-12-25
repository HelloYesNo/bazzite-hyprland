#!/bin/bash
### Desktop extras: bar widgets, local-AI model tooling, Bazzite keybinding
### fixes. Everything user-facing lands in /etc/skel (new accounts) or /usr/bin
### (all accounts); /usr is read-only bootc, so nothing touches a running
### account's ~/.config at build time -- existing users copy once (noted below).
###
### Runs AFTER omarchy-install.sh, which creates /etc/skel/.config/{hypr,omarchy}.
set -ouex pipefail

EX=/tmp/desktop-extras

## GUFO_INSTALL=0 ships without the local-LLM stack (the deck branch default):
## no gufo/llm-hold binaries, no nix store, no local-AI bar widget or its
## shell.json registration, no agents-status timer units, no run-settings
## editor/harness. Everything else still lands.
GUFO_INSTALL=${GUFO_INSTALL:-1}

### 1. Helper scripts, image-wide
## sys-resources: one-line CPU/GPU/RAM/GTT stats for the resources widget
## (btop semantics: aggregate all-core average from /proc/stat).
## gufo-models + gufo-models-menu: browse/install GGUF models from Hugging Face
## (gufo's own `model install` rejects arbitrary repos) and serve/register them.
## gufo-store: the model store behind the local-ai bar widget — run/stop/reload
## a downloaded model on either runner (gufo ROCm or llama.cpp Vulkan via the
## Unsloth-managed build in ~/.unsloth), per-model/per-runner settings, and
## HF search/install. Tracks the last-used model for the widget's right-click.
## gufo-dflash2-fix: rewrite a GGUF's token embedding + output head to Q8_0 so
## gufo's DFlash2 loader accepts it (upstream quants often keep BF16/Q6_K).
## llm-hold: unload the active model unit, run a memory-heavy command, then
## reload the model and wait until it is healthy again — lets an agent free RAM
## for a build and have the local model back when the command finishes.
## gufo-session-park: park/restore *ad-hoc* `gufo serve` sessions (no systemd
## unit) around heavy tasks, with a status view; refuses to park a session the
## calling agent harness is connected through (that would sever its own
## inference). Unit-managed models are llm-hold's job — this covers raw
## `gufo serve llm` processes like the ones started from a shell or panel.
## gufo-agents-status: keeps the Omarchy agents-panel status file in step with
## the gufo units so the panel lists the local model without omarchy-local-ai.
## omarchy-screenshot: Omarchy's screenshot flow without omasnap (needs Qt 6.12,
## Fedora 45 ships 6.8): omarchy-capture-region smart picker -> grim -> save +
## clipboard + notification; honors OMASNAP_SCREENSHOT_DIR / OMARCHY_SCREENSHOT_DIR.
install -m0755 "$EX"/sys-resources \
               "$EX"/omarchy-screenshot \
               /usr/bin/
if [[ $GUFO_INSTALL == 1 ]]; then
    install -m0755 "$EX"/gufo-models \
                   "$EX"/gufo-models-menu \
                   "$EX"/gufo-store \
                   "$EX"/gufo-dflash2-fix \
                   "$EX"/llm-hold \
                   "$EX"/gufo-session-park \
                   "$EX"/gufo-agents-status \
                   /usr/bin/
fi

### 2. Bar widget modules (custom QML, type: "qml" in shell.json)
## local-ai.qml: the local-AI model store. Left-click opens a PopupCard panel
## (runner toggle gufo / llama.cpp-Vulkan, per-model run/stop/reload, a
## per-model/per-runner settings editor, and Hugging Face GGUF search/install);
## right-click quick-toggles the last-used model with its saved settings. Drives
## everything through the gufo-store CLI; tracks both gufo quant units
## (IQ3_XXS / IQ2_S) plus llama.cpp units; only one model runs at a time.
## resources.qml: btop-style CPU/GPU/RAM/GTT readout with sparkline history,
## per-core tooltip, click opens btop.
mkdir -p /etc/skel/.config/omarchy/bar/modules
install -m0644 "$EX"/resources.qml /etc/skel/.config/omarchy/bar/modules/
if [[ $GUFO_INSTALL == 1 ]]; then
    install -m0644 "$EX"/local-ai.qml /etc/skel/.config/omarchy/bar/modules/
fi

### 3. Register the widgets in the skel shell.json layout
## local-ai goes after omarchy.agents in centerEnd; resources after the tray on
## the right. Inserted by id (idempotent) so upstream layout changes survive.
SJ=/etc/skel/.config/omarchy/shell.json
if [[ -f $SJ ]] && jq -e '.bar.layout' "$SJ" >/dev/null 2>&1; then
    tmp=$(mktemp)
    ## Each |= filter receives the layout array as `.` (no .bar references
    ## inside -- jq re-evaluates filter arguments against the current input).
    ## local-ai lands next to omarchy.agents in whichever section that lives
    ## in (packaged layout keeps agents in right; user layouts may move it to
    ## centerEnd); resources lands after the tray on the right. Both guarded
    ## against duplicates.
    jq --arg gufo "$GUFO_INSTALL" '
      (if $gufo == "1" then
         ((.bar.layout.centerEnd + .bar.layout.right) | map(.id)) as $ids
         | if ($ids | index("local-ai")) then .
           else
             if (.bar.layout.centerEnd | map(.id) | index("omarchy.agents")) then
               .bar.layout.centerEnd |= ((map(.id) | index("omarchy.agents")) as $i
                 | .[:$i + 1] + [{"id": "local-ai", "type": "qml"}] + .[$i + 1:])
             elif (.bar.layout.right | map(.id) | index("omarchy.agents")) then
               .bar.layout.right |= ((map(.id) | index("omarchy.agents")) as $i
                 | .[:$i + 1] + [{"id": "local-ai", "type": "qml"}] + .[$i + 1:])
             else
               .bar.layout.centerEnd += [{"id": "local-ai", "type": "qml"}]
             end
           end
       else . end)
      | if ((.bar.layout.centerEnd + .bar.layout.right) | map(.id) | index("resources")) then .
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

### 4. Agents-panel status timer (shipped, NOT enabled)
## Keeps ~/.local/state/omarchy/agent-local/status.json fresh so the shell's
## agents panel lists the gufo model. Enable per account:
##   systemctl --user enable --now gufo-agents-status.timer
if [[ $GUFO_INSTALL == 1 ]]; then
    mkdir -p /etc/skel/.config/systemd/user
    install -m0644 "$EX"/gufo-agents-status.service "$EX"/gufo-agents-status.timer \
        /etc/skel/.config/systemd/user/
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
##   qmllint ~/.config/omarchy/bar/modules/local-ai.qml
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

### 9. Agents-panel run-settings editor (skipped when GUFO_INSTALL=0)
## Adds a gear button to each local-model line in the agents panel that opens
## LocalModelSettings.qml, a friendlier per-model editor over `gufo-store set`:
## one-click presets, plain-language sections, and controls for context,
## thinking, memory and speed, with a change summary before saving. Saving
## regenerates the model's systemd unit and restarts a running model; Reset
## restores the runner defaults. Patched into the read-only shell like the bar
## margin in section 6, via a guarded, idempotent patcher that reports an
## upstream Panel.qml change rather than mis-patching it.
AGENTS_DIR=/usr/share/omarchy/shell/plugins/agents
PANEL_QML=$AGENTS_DIR/Panel.qml
if [[ $GUFO_INSTALL != 1 ]]; then
    : # run-settings editor not shipped (GUFO_INSTALL=0)
elif [[ -f $PANEL_QML && -f "$EX"/LocalModelSettings.qml && -f "$EX"/agents-panel-settings-patch.py ]]; then
    python3 "$EX"/agents-panel-settings-patch.py "$PANEL_QML" "$EX"/LocalModelSettings.qml \
        || echo "note: agents Panel.qml patch skipped (anchor changed upstream)" >&2
else
    echo "note: agents Panel.qml or the run-settings editor/patcher missing; gear not added" >&2
fi
## The editor ships with a standalone harness (run-settings-harness.qml) that
## opens it over a real model row in its own overlay window -- no panel, no
## gear click needed. quickshell takes a project dir, not a config file, so the
## harness ships as its own tiny project under /usr/share/gufo-test: shell.qml
## plus symlinks to the shell's Commons/Ui and the patched editor beside it
## (same-directory resolution, like the patched panel). ujust
## run-settings-test launches it; qmllint checks it like any widget (qs.*
## import warnings are noise outside the running shell).
GUFOTEST=/usr/share/gufo-test
if [[ $GUFO_INSTALL != 1 ]]; then
    : # run-settings harness not shipped (GUFO_INSTALL=0)
elif [[ -d $AGENTS_DIR && -f "$EX"/run-settings-harness.qml ]]; then
    mkdir -p "$GUFOTEST"
    install -m0644 "$EX"/run-settings-harness.qml "$GUFOTEST"/shell.qml
    ln -sfn /usr/share/omarchy/shell/Commons "$GUFOTEST"/Commons
    ln -sfn /usr/share/omarchy/shell/Ui "$GUFOTEST"/Ui
    ln -sfn "$AGENTS_DIR"/LocalModelSettings.qml "$GUFOTEST"/LocalModelSettings.qml
else
    echo "note: agents plugins dir missing; run-settings harness not shipped" >&2
fi

### 10. Existing accounts
## /etc/skel only covers accounts created later. An existing account gets the
## same stack by copying once:
##   mkdir -p ~/.config/omarchy/bar/modules
##   cp /etc/skel/.config/omarchy/bar/modules/*.qml ~/.config/omarchy/bar/modules/
##   cp /etc/skel/.config/systemd/user/gufo-agents-status.{service,timer} \
##      ~/.config/systemd/user/
##   systemctl --user daemon-reload
##   systemctl --user enable --now gufo-agents-status.timer
## and copy the skel hypr bindings (~/.config/hypr/bindings.lua is a full copy;
## replacing it drops the old hyprshot screenshot rebinds for the new
## omarchy-screenshot ones -- if you edited yours, swap the appended
## "Bazzite-local fixes" block for the skel copy's instead):
##   cp /etc/skel/.config/hypr/bindings.lua ~/.config/hypr/bindings.lua
## and add {"id":"local-ai","type":"qml"} + {"id":"resources","type":"qml"} to
## ~/.config/omarchy/shell.json (centerEnd after omarchy.agents, right after
## omarchy.tray), then restart the shell (kill the quickshell process; the
## omarchy-launch-shell wrapper respawns it). The helper scripts in /usr/bin
## are already on PATH for every account.

if [[ $GUFO_INSTALL == 1 ]]; then
    echo "Installed desktop extras: bar widgets (local-ai store, resources), gufo-store"
    echo "model store + llm-hold, gufo-models tooling, agents-status timer units,"
    echo "omarchy-screenshot helper + capture-menu wiring, and Bazzite keybinding"
    echo "fixes in skel"
else
    echo "Installed desktop extras: resources bar widget, omarchy-screenshot helper +"
    echo "capture-menu wiring, and Bazzite keybinding fixes in skel"
    echo "(gufo/nix local-LLM stack skipped: GUFO_INSTALL=0)"
fi