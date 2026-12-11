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

## Both helpers are normally already present: uwsm comes from the hypr COPRs,
## xdg-terminal-exec and foot from Fedora (hyprland-install.sh installs foot).
## Install only what is missing -- dnf5 treats an explicitly requested package
## that is already installed as a transaction failure, so asking for it again
## would break the build rather than no-op.
missing=()
for pkg in foot xdg-terminal-exec; do
    rpm -q "$pkg" >/dev/null 2>&1 || missing+=("$pkg")
done
if ((${#missing[@]})); then
    dnf5 install -y --setopt=install_weak_deps=False "${missing[@]}"
fi

### uwsm-app wrapper
## Fedora/COPR uwsm 0.27.2 ships /usr/bin/uwsm and the libexec helpers, but not
## the `uwsm-app` convenience binary Omarchy's omarchy-launch-terminal execs.
## On Arch that binary is itself a thin wrapper for `uwsm app`, so this is the
## same two-line delegation rather than a reimplementation:
##   uwsm-app -p OOMPolicy=continue -- foot
##     -> uwsm app -p OOMPolicy=continue -- foot
## (`uwsm app` accepts -p Property=value and a -- separated command line.)
##
## uwsm itself is installed in hyprland-install.sh, while the hypr COPRs are
## enabled; it is not available from Fedora repos.
if ! command -v uwsm >/dev/null 2>&1; then
    echo '!! uwsm is missing -- omarchy-launch-terminal (SUPER+RETURN) needs it.' >&2
    echo '   It should have been installed by hyprland-install.sh from the hypr COPRs.' >&2
    exit 1
fi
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
## No skel waybar config is shipped (the desktop is custom), so there is no
## config file to edit at build time. Instead drop a ready-made waybar config
## fragment the user can merge into their own waybar config. Clicking it opens
## a terminal, exactly as SUPER+RETURN does.
mkdir -p /usr/share/bazzite-hyprland
cat > /usr/share/bazzite-hyprland/waybar-terminal-module.jsonc <<'EOF'
// Ready-made waybar snippet: a terminal button matching SUPER + RETURN.
// Merge the "custom/terminal" block into your own waybar config.
{
  "custom/terminal": {
    "format": "\uf120",
    "tooltip": "Terminal (SUPER + RETURN)",
    "on-click": "omarchy-launch-terminal"
  }
}
EOF

echo "Terminal chain ready: foot as default, uwsm-app + xdg-terminal-exec present"
