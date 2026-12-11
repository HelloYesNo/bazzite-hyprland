#!/usr/bin/bash
# Make Hyprland the one and only Desktop Mode session.
#
# Why this is needed: the base image is bazzite-deck-gnome, so GNOME ships in
# /usr/share/wayland-sessions and two Bazzite pieces default to it:
#   1. bazzite-autologin.service writes [Autologin] Session=gnome.desktop into
#      /etc/sddm.conf.d/zz-holo-autologin.conf on every boot when that file is
#      missing - and SDDM then auto-logs into GNOME, not Hyprland.
#   2. steamosctl's SessionManagement1.DefaultDesktopSession is gnome.desktop,
#      so switching from Game Mode to Desktop Mode lands in GNOME.
#
# remove-gnome.sh deletes the GNOME packages outright (so gnome.desktop cannot
# be selected at all and gnome-keyring stops stealing the secrets bus from
# oo7-daemon); this script redirects every session path to Hyprland and then
# re-asserts the SDDM autologin session at every boot, because rpm-ostree
# preserves /etc across deployments: a stale zz-holo-autologin.conf from an
# older image survives rebase/upgrade and would shadow what this image ships.

set -ouex pipefail

DESKTOP_SESSION=hyprland.desktop

### 0. Custom session-select hook, replacing Bazzite's own
##    /usr/libexec/os-session-select hardcodes desktop_session="gnome.desktop"
##    for non-kinoite bases, so "switch to desktop mode" from Game Mode (or any
##    steamos-session-select call) would launch GNOME. This catch-all hook sends
##    everything that isn't a game-mode request to Hyprland instead.
cat > /usr/libexec/os-session-select <<EOF
#!/bin/bash
# Omarchy/Hyprland image: Desktop Mode is ${DESKTOP_SESSION}, never GNOME.
set -e
session="\${1:-gamescope}"
case "\${session}" in
  gamescope|*game*)
    steamosctl set-default-login-mode game
    steamosctl switch-to-game-mode
    ;;
  *)
    if [[ "\${session}" == *".desktop" ]]; then
      target="\${session}"
    else
      target="${DESKTOP_SESSION}"
    fi
    steamosctl set-default-login-mode desktop
    steamosctl switch-to-desktop-mode "\${target}"
    ;;
esac
EOF
chmod +x /usr/libexec/os-session-select

### 1. Pre-create the SDDM autologin session file so bazzite-autologin never
##    overwrites it with gnome.desktop (it only writes when the file is absent,
##    and this image's name still contains "deck", so nothing else touches it).
mkdir -p /etc/sddm.conf.d
cat > /etc/sddm.conf.d/zz-holo-autologin.conf <<EOF
[Autologin]
Session=${DESKTOP_SESSION}
EOF

### 2. Point steamosctl's default desktop session at Hyprland too, so switching
##    from Game Mode to Desktop Mode lands there as well. Runs every boot;
##    best-effort because the steamos-manager bus may not be up yet in early boot.
touch /etc/systemd/system/omarchy-desktop-session.service
cat > /etc/systemd/system/omarchy-desktop-session.service <<EOF
[Unit]
Description=Set Hyprland as the default Desktop Mode session
After=bazzite-autologin.service

[Service]
Type=oneshot
ExecStart=/bin/sh -c 'steamosctl set-default-desktop-session ${DESKTOP_SESSION} || true'
RemainAfterExit=yes
TimeoutStartSec=30

[Install]
WantedBy=multi-user.target
EOF
systemctl enable omarchy-desktop-session.service 2>/dev/null || true

### 3. Boot into Desktop Mode by default (first boot only).
## The deck base image can default to Game Mode; force Desktop Mode once, using
## a marker file so the choice sticks: switching back to Game Mode later is not
## overridden on the next boot.
touch /etc/systemd/system/omarchy-desktop-login-mode.service
cat > /etc/systemd/system/omarchy-desktop-login-mode.service <<EOF
[Unit]
Description=Default to Desktop Mode on first boot
After=bazzite-autologin.service

[Service]
Type=oneshot
ExecStart=/bin/sh -c 'if [ ! -e /var/lib/omarchy-desktop-default ]; then steamosctl set-default-login-mode desktop || true; touch /var/lib/omarchy-desktop-default; fi'
RemainAfterExit=yes
TimeoutStartSec=30

[Install]
WantedBy=multi-user.target
EOF
systemctl enable omarchy-desktop-login-mode.service 2>/dev/null || true

### 4. Re-assert the SDDM autologin session at every boot
##    rpm-ostree carries /etc over across deployments and rebases, so a stale
##    zz-holo-autologin.conf (e.g. Session=gnome.desktop written by an older
##    image) survives every image update and shadows the file this image
##    ships. This oneshot runs after bazzite-autologin and before SDDM and
##    forces the session to match the current login mode: ${DESKTOP_SESSION}
##    in Desktop Mode, the gamescope session in Game Mode.
cat > /usr/libexec/omarchy-sddm-session <<EOF
#!/bin/bash
mode=\$(steamosctl get-default-login-mode 2>/dev/null || echo desktop)
case "\$mode" in
  game) session="gamescope-session-ogui-steam.desktop" ;;
  *)    session="${DESKTOP_SESSION}" ;;
esac
conf="/etc/sddm.conf.d/zz-holo-autologin.conf"
mkdir -p /etc/sddm.conf.d
current=\$(sed -n 's/^Session=//p' "\$conf" 2>/dev/null)
if [ "\$current" != "\$session" ]; then
  printf '[Autologin]\nSession=%s\n' "\$session" > "\$conf"
fi
EOF
chmod +x /usr/libexec/omarchy-sddm-session

cat > /etc/systemd/system/omarchy-sddm-session.service <<EOF
[Unit]
Description=Force the SDDM autologin session for the current login mode
After=bazzite-autologin.service
Before=sddm.service

[Service]
Type=oneshot
ExecStart=/usr/libexec/omarchy-sddm-session
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF
systemctl enable omarchy-sddm-session.service 2>/dev/null || true

echo "Desktop Mode default session: ${DESKTOP_SESSION}"