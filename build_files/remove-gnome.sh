#!/usr/bin/bash
# Remove the GNOME desktop stack from the image.
#
# The base is bazzite-deck-gnome, which ships GNOME as its desktop. This image
# uses Hyprland (Omarchy config) as the desktop, and GNOME is unwanted:
#   - gnome.desktop shows up as an autologin/session target (SDDM, steamosctl),
#   - gnome-keyring-daemon grabs org.freedesktop.secrets on the D-Bus, which
#     makes oo7-daemon (the image's secret service) fail with NameTaken.
#
# Verified in a throwaway container before shipping: the gamescope (Game Mode)
# sessions, steamosctl, SDDM, oo7 and the Hyprland stack all survive the
# removal. gdm goes along as a dependency; SDDM is the display manager here.

set -ouex pipefail

## ptyxis is GNOME's default terminal; the Hyprland desktop uses foot, and no
## installed package requires ptyxis, so it goes with the GNOME stack.
PKGS="gnome-shell gnome-session gnome-session-wayland-session gnome-session-x11-session \
      mutter gnome-settings-daemon gnome-control-center gnome-backgrounds \
      gnome-user-docs gnome-shell-extension-gsconnect gnome-shell-extension-user-theme \
      gnome-keyring ptyxis"

INSTALLED=""
for p in $PKGS; do
    if rpm -q "$p" >/dev/null 2>&1; then
        INSTALLED="$INSTALLED $p"
    fi
done

if [[ -n "$INSTALLED" ]]; then
    # shellcheck disable=SC2086
    dnf5 remove -y $INSTALLED
fi

# Belt and braces: make sure no gnome session file can be picked up.
rm -f /usr/share/wayland-sessions/gnome.desktop /usr/share/xsessions/gnome.desktop

# The secret service belongs to oo7 now. Mask nothing -- oo7-daemon.service is
# dbus-activated on org.freedesktop.secrets and, with gnome-keyring gone, it is
# the only provider and starts cleanly.
