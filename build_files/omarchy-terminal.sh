# The terminal path Omarchy's config uses.
###
# SUPER + RETURN in Omarchy's bindings is o.launch_terminal(), i.e.
#   omarchy-launch-terminal [--pid=<terminal-pid>]
# which resolves the default terminal from an XDG `xdg-terminals.list` and execs:
#   setsid uwsm-app -p OOMPolicy=continue -- <terminal>
# falling back to `xdg-terminal-exec` for command/TUI launches.
#
# Both helpers are real packages here; only the uwsm-app wrapper needs adding:
#   uwsm               from kambiz/hyprland-stack and pm4rcin/Hyprland
#                      (provides `uwsm app`, which puts the terminal in a
#                      systemd user scope with OOMPolicy=continue, so the OOM
#                      killer stopping a runaway child does not take the
#                      terminal down with it. Its package does not ship the
#                      `uwsm-app` wrapper, so one is added below.)
#   xdg-terminal-exec  from Fedora 45 itself (0.14.4)
# Omarchy does not ship either one; on Arch they come from the uwsm and
# xdg-terminal-exec packages, so relying on them is faithful upstream behaviour.
#
# Omarchy's own default terminal is foot (default/xdg-terminal-exec/
# hyprland-xdg-terminals.list lists foot.desktop first).
set -ouex pipefail

dnf5 install -y --setopt=install_weak_deps=False foot uwsm xdg-terminal-exec

### uwsm-app wrapper
## Fedora/COPR uwsm 0.27.2 ships /usr/bin/uwsm and the libexec helpers, but not
## the `uwsm-app` convenience binary Omarchy's omarchy-launch-terminal execs.
## On Arch that binary is itself a thin wrapper for `uwsm app`, so this is the
## same two-line delegation rather than a reimplementation:
##   uwsm-app -p OOMPolicy=continue -- foot
##     -> uwsm app -p OOMPolicy=continue -- foot
## (`uwsm app` accepts -p Property=value and a -- separated command line.)
cat > /usr/bin/uwsm-app <<'EOF'
#!/bin/sh
# uwsm-app: launch an application through uwsm's scoped application launcher.
# Fedora's uwsm package omits this wrapper, so provide it here.
exec uwsm app "$@"
EOF
chmod 0755 /usr/bin/uwsm-app

### Default terminal preference
## Data-dir form, so every user picks it up without touching their home.
## Omarchy's resolver looks for ${XDG_CURRENT_DESKTOP,,}-xdg-terminals.list under
## each $XDG_DATA_DIRS entry + /xdg-terminal-exec; upstream ships the same file
## and a matching config, so Hyprland sessions resolve foot first.
mkdir -p /usr/share/xdg-terminal-exec
cat > /usr/share/xdg-terminal-exec/hyprland-xdg-terminals.list <<'EOF'
# Terminal emulator preference order for xdg-terminal-exec
# The first found and valid terminal will be used
foot.desktop
EOF

### Verify the helper chain the keybinding depends on
for bin in foot uwsm-app xdg-terminal-exec hyprctl; do
    command -v "$bin" >/dev/null 2>&1 \
        && echo "  ok: $bin -> $(command -v "$bin")" \
        || echo "  MISSING: $bin"
done

### Terminal button in the bar
## The bar is waybar here, so give it the same "how you call it" affordance:
## click to open a terminal, exactly as SUPER+RETURN does.
python3 - <<'PY'
import json, re

path = "/etc/skel/.config/waybar/config.jsonc"
with open(path) as fh:
    cfg = json.load(fh)

cfg.setdefault("modules-left", []).insert(1, "custom/terminal")
cfg["custom/terminal"] = {
    "format": "\uf120",
    "tooltip": "Terminal (SUPER + RETURN)",
    "on-click": "omarchy-launch-terminal",
}

with open(path, "w") as fh:
    json.dump(cfg, fh, indent=2)
    fh.write("\n")
print("waybar: added custom/terminal module")
PY

echo "Terminal chain ready: foot as default, uwsm-app + xdg-terminal-exec present"
