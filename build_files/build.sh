#!/bin/bash

set -ouex pipefail

### Install packages

# Packages can be installed from any enabled yum repo on the image.
# RPMfusion repos are available by default in ublue main images
# List of rpmfusion packages can be found here:
# https://mirrors.rpmfusion.org/mirrorlist?path=free/fedora/updates/39/x86_64/repoview/index.html&protocol=https&redirect=1

### Never ship lemonade-server
## The bazzite-deck-gnome base does not bundle it (deployments got it by
## layering it with `rpm-ostree install lemonade-server`), but the guard makes
## the image self-defending: gufo is this image's local-LLM server, so if any
## base revision ever starts shipping lemonade-server, it is removed here.
if rpm -q lemonade-server >/dev/null 2>&1; then
    dnf5 remove -y lemonade-server
fi

### Nothing else to install here: the Hyprland desktop pieces come from the
### COPRs in hyprland-install.sh, the toolchains from dev-tools.sh and gufo from
### gufo-install.sh. This image is deliberately minimal -- only the Omarchy
### Hyprland keybindings, the Rust/C++/ROCm toolchains, gufo and Zen are added
### on top of the Bazzite base.

### Zen Browser
## Zen (Firefox-based) is the browser Omarchy's config expects by default --
## SUPER+SHIFT+B / SUPER+SHIFT+RETURN launch it through omarchy-launch-browser.
## It lives in Bazzite's terra repo, which the base image ships but leaves
## disabled, so --enablerepo turns it on for this one transaction only and
## nothing persists.
if ! rpm -q zen-browser >/dev/null 2>&1; then
    dnf5 install -y --setopt=install_weak_deps=False --enablerepo=terra zen-browser
fi

## Make Zen the default browser for new accounts so the browser keybinds and
## omarchy-launch-browser work out of the box. The Fedora package ships its
## desktop entry as app.zen_browser.zen.desktop, and that is what we point
## mimeapps.list at -- so SUPER+SHIFT+B and xdg-open resolve to the real entry.
## We deliberately do NOT also drop a zen.desktop alias next to it: the app
## launcher enumerates every .desktop file, so a second entry describing the
## same app lists Zen twice in the app grid. (Upstream's `omarchy default
## browser zen` expects a zen.desktop id; the default is already Zen, so that
## command is not needed here, and re-creating the alias would re-duplicate it.)
mkdir -p /etc/skel/.config
cat > /etc/skel/.config/mimeapps.list <<'EOF'
[Default Applications]
text/html=app.zen_browser.zen.desktop
x-scheme-handler/http=app.zen_browser.zen.desktop
x-scheme-handler/https=app.zen_browser.zen.desktop
x-scheme-handler/about=app.zen_browser.zen.desktop
x-scheme-handler/unknown=app.zen_browser.zen.desktop
EOF

### Install Hyprland desktop pieces
# Hyprland, xdg-desktop-portal-hyprland and the rest of the compositor stack are
# built from source in the hypr-builder stage (see build_files/hypr-build.sh),
# because Fedora 45 does not package hyprland and the COPRs stop below 0.57.
# Omarchy's own tree is installed by build_files/omarchy-install.sh.
# Nothing to install from COPR here; keep the image's COPR list untouched.

# Material Icons are used by Omarchy's Quickshell shell, which this image does
# not vendor (config-only install). Its icons come from `nerd-fonts` instead, so
# the previous `git clone` of the whole material-design-icons repo (about 1.5 GB
# of SVG sources, on a tmpfs /tmp) is gone. If the shell is added later, install
# the static Material Symbols font rather than cloning the source repo.

# Verify session registration for Hyprland
echo "Verifying Hyprland session registration..."
if [[ -f /usr/share/wayland-sessions/hyprland.desktop ]]; then
    echo "✓ Hyprland session file found: /usr/share/wayland-sessions/hyprland.desktop"
else
    echo "✗ Warning: Hyprland session file not found at /usr/share/wayland-sessions/hyprland.desktop"
    echo "Creating minimal Hyprland desktop entry..."
    ## This runs before Hyprland is installed and before desktop-mode.sh, which
    ## rewrites this entry authoritatively (Exec pointing at the session launcher
    ## that seeds the Omarchy user config). The Exec below matches that launcher so
    ## a stray fallback still seeds the config instead of launching bare Hyprland.
    mkdir -p /usr/share/wayland-sessions
    cat > /usr/share/wayland-sessions/hyprland.desktop << 'EOF'
[Desktop Entry]
Name=Hyprland
Comment=An intelligent dynamic tiling Wayland compositor
Exec=/usr/libexec/omarchy-hyprland-session
Type=Application
EOF
    echo "Created Hyprland desktop entry"
fi

#### Example for enabling a System Unit File

systemctl enable podman.socket
