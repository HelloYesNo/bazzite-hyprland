#!/usr/bin/bash
# Remove the GNOME desktop stack from the image.
#
# This branch builds on bazzite-gnome-nvidia, a silverblue/GNOME base, so the
# GNOME desktop stack ships in the image. This image uses Hyprland (Omarchy
# config) as the desktop, and GNOME is unwanted:
#   - gnome.desktop would show up as a login/session target,
#   - gnome-keyring-daemon grabs org.freedesktop.secrets on the D-Bus, which
#     makes oo7-daemon (the image's secret service) fail with NameTaken.
#
# GDM is the display manager on this (non-deck) base and must survive the
# removal -- it is what logs the user into Hyprland (see desktop-mode.sh). It
# is in neither removal list; the guard at the bottom reinstalls it in case the
# dependency solver ever takes it out.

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

## GDM is this image's display manager; make sure the GNOME-stack removal never
## took it out (it is what starts the Hyprland session). No-op when intact.
if ! rpm -q gdm >/dev/null 2>&1; then
    dnf5 install -y gdm
fi

# The secret service belongs to oo7 now. Mask nothing -- oo7-daemon.service is
# dbus-activated on org.freedesktop.secrets and, with gnome-keyring gone, it is
# the only provider and starts cleanly.
