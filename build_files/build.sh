#!/bin/bash

set -ouex pipefail

### Install packages

# Packages can be installed from any enabled yum repo on the image.
# RPMfusion repos are available by default in ublue main images
# List of rpmfusion packages can be found here:
# https://mirrors.rpmfusion.org/mirrorlist?path=free/fedora/updates/39/x86_64/repoview/index.html&protocol=https&redirect=1

# this installs a package from fedora repos
dnf5 install -y tmux 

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

# Install ujust commands for Hyprland customization
if [[ -f /ctx/just_scripts/90-bazzite-hyprland.just ]]; then
    echo "Installing Hyprland ujust commands..."
    mkdir -p /usr/share/ublue-os/just
    cp /ctx/just_scripts/90-bazzite-hyprland.just /usr/share/ublue-os/just/
    echo "import \"/usr/share/ublue-os/just/90-bazzite-hyprland.just\"" >> /usr/share/ublue-os/justfile
    echo "Hyprland ujust commands installed"
else
    echo "Warning: Hyprland just script not found at /ctx/just_scripts/90-bazzite-hyprland.just"
fi

# Verify session registration for Hyprland
echo "Verifying Hyprland session registration..."
if [[ -f /usr/share/wayland-sessions/hyprland.desktop ]]; then
    echo "✓ Hyprland session file found: /usr/share/wayland-sessions/hyprland.desktop"
else
    echo "✗ Warning: Hyprland session file not found at /usr/share/wayland-sessions/hyprland.desktop"
    echo "Creating minimal Hyprland desktop entry..."
    mkdir -p /usr/share/wayland-sessions
    cat > /usr/share/wayland-sessions/hyprland.desktop << 'EOF'
[Desktop Entry]
Name=Hyprland
Comment=An intelligent dynamic tiling Wayland compositor
Exec=Hyprland
Type=Application
EOF
    echo "Created Hyprland desktop entry"
fi

#### Example for enabling a System Unit File

systemctl enable podman.socket
