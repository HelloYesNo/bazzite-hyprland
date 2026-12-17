#!/usr/bin/bash
# Remove the GNOME desktop stack from the image.
#
# The deck base carries the GNOME desktop stack (this branch builds on
# bazzite-deck-nvidia). This image uses Hyprland (Omarchy config) as the
# desktop, and GNOME is unwanted:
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

## GNOME apps that duplicate what this image ships, or are plain GNOME bloat.
## Verified: none has a requirer outside this set; Folio does not link
## nautilus/papers, and omacalc / folio / btop / the Omarchy editors already
## cover calculator, file manager, system monitor and text editing. The Papers
## viewer stack and gnome-color-manager / yelp have no menu entry here.
## nautilus-extensions + nautilus-python are KEPT: steamdeck-gnome-presets
## requires nautilus-python, which needs the nautilus-extensions library. Only
## the nautilus app itself goes. tecla (Deck on-screen keyboard) and zenity
## (used by scripts) are kept too.
## xdg-desktop-portal-gnome is an inert GNOME portal backend: nothing requires
## it and it never activates under Hyprland (the file/open dialogs are served by
## the gtk and hyprland portals, plus Folio's own chooser backend), so it goes as
## plain GNOME bloat. The gtk/hyprland portal packages are separate and stay.
APP_PKGS="nautilus papers-previewer papers-nautilus papers-thumbnailer \
          gnome-disk-utility epiphany-runtime gnome-color-manager yelp \
          xdg-desktop-portal-gnome"

APP_INSTALLED=""
for p in $APP_PKGS; do
    if rpm -q "$p" >/dev/null 2>&1; then
        APP_INSTALLED="$APP_INSTALLED $p"
    fi
done

if [[ -n "$APP_INSTALLED" ]]; then
    # shellcheck disable=SC2086
    dnf5 remove -y $APP_INSTALLED
fi

# Belt and braces: make sure no gnome session file can be picked up.
rm -f /usr/share/wayland-sessions/gnome.desktop /usr/share/xsessions/gnome.desktop

# The secret service belongs to oo7 now. Mask nothing -- oo7-daemon.service is
# dbus-activated on org.freedesktop.secrets and, with gnome-keyring gone, it is
# the only provider and starts cleanly.
