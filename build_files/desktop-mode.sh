#!/usr/bin/bash
# Make Hyprland the login session on this image.
#
# This image builds on bazzite-gnome-nvidia, the nvidia-lts flavor Bazzite ships
# for pre-Turing NVIDIA GPUs (Pascal needs the proprietary 580.x driver; the
# open module requires GSP firmware those GPUs do not have). That base is NOT a
# deck image: there is no SDDM, no bazzite-autologin, no steamosctl and no
# gamescope session. The display manager is GDM, straight from the silverblue
# base.
#
# The deck-era wiring this script used to install (an SDDM autologin conf plus
# steamosctl session units) is dead code on this base, so this version does the
# GDM equivalent:
#   1. Guarantee the Hyprland session entry exists (omarchy-install.sh writes
#      the same file; doing it here too keeps the session available regardless
#      of step order).
#   2. Autologin the first human user into Hyprland through GDM. The image has
#      no accounts at build time, so the user is resolved at every boot with
#      `id -nu 1000` -- the same runtime trick Bazzite's deck bazzite-autologin
#      uses -- and the session is pinned via accountsservice so GDM cannot fall
#      back to anything else.
#   3. Clear deck-era session units an older image may have left in /etc:
#      rpm-ostree carries /etc across rebase/upgrade, so a stale
#      omarchy-sddm-session.service from the deck-nvidia deployment would
#      otherwise linger and reference machinery that no longer exists.
#
# Game Mode does not exist on this base (no gamescope-session-plus), so there
# is nothing to redirect back to; the "Back to Gaming Mode" menu row stays
# hidden behind its steamosctl guard (back-to-gaming-mode.sh).

set -ouex pipefail

DESKTOP_SESSION=hyprland.desktop

### 0. Session entry (idempotent; omarchy-install.sh writes the same file)
mkdir -p /usr/share/wayland-sessions
cat > /usr/share/wayland-sessions/hyprland.desktop <<'EOF'
[Desktop Entry]
Name=Hyprland (Omarchy)
Comment=Omarchy-style Hyprland session
Exec=Hyprland
Type=Application
DesktopNames=Hyprland
EOF

### 1. Boot-time GDM autologin into Hyprland
## The image ships no accounts, so the autologin target is resolved at runtime.
## Runs before the display manager on every boot; idempotent and cheap. Skips
## silently when SDDM is the display manager (a deck base), where Bazzite's own
## bazzite-autologin already handles it.
cat > /usr/libexec/omarchy-gdm-session <<'EOF'
#!/usr/bin/bash
# Autologin the first human user into the Hyprland session, via GDM.
set -u
session=hyprland

user=$(id -nu 1000 2>/dev/null) || exit 0
[[ -n $user ]] || exit 0

# Nothing to do if SDDM (not GDM) is the display manager.
dm=$(readlink -f /etc/systemd/system/display-manager.service 2>/dev/null)
if [[ $dm == *sddm* ]]; then
    exit 0
fi

# Autologin the user.
mkdir -p /etc/gdm
cat > /etc/gdm/custom.conf <<CONF
[daemon]
AutomaticLoginEnable=true
AutomaticLogin=$user
CONF

# Pin the session so GDM cannot pick anything else. accountsservice owns the
# per-user record; set XSession and keep any other keys intact.
rec="/var/lib/AccountsService/users/$user"
mkdir -p /var/lib/AccountsService/users
if [[ -f $rec ]]; then
    if grep -q '^XSession=' "$rec"; then
        sed -i "s/^XSession=.*/XSession=$session/" "$rec"
    else
        printf 'XSession=%s\n' "$session" >> "$rec"
    fi
else
    printf '[User]\nXSession=%s\n' "$session" > "$rec"
fi
systemctl try-restart accountsservice.service >/dev/null 2>&1 || true
EOF
chmod 0755 /usr/libexec/omarchy-gdm-session

cat > /etc/systemd/system/omarchy-gdm-session.service <<'EOF'
[Unit]
Description=Autologin the first user into Hyprland (GDM)
Before=display-manager.service

[Service]
Type=oneshot
ExecStart=/usr/libexec/omarchy-gdm-session
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF
systemctl enable omarchy-gdm-session.service 2>/dev/null || true

### 2. Clear deck-era session units an older image left in /etc
## rpm-ostree carries /etc across rebase/upgrade. The deck-nvidia deployment
## this image replaces shipped omarchy-desktop-session / omarchy-desktop-login-
## mode / omarchy-sddm-session units there; they reference steamosctl and SDDM,
## which do not exist on this base. Remove them so nothing stale lingers.
for unit in omarchy-desktop-session omarchy-desktop-login-mode omarchy-sddm-session; do
    systemctl disable "${unit}.service" >/dev/null 2>&1 || true
    rm -f "/etc/systemd/system/${unit}.service" \
          "/etc/systemd/system/multi-user.target.wants/${unit}.service"
done
rm -f /etc/sddm.conf.d/zz-holo-autologin.conf /etc/sddm.conf.d/zz-bazzite-autologin.conf

### 3. GDM is the display manager
## The silverblue base enables gdm as display-manager.service. Assert it is
## present and enabled so the laptop reaches the login/autologin prompt.
if [[ ! -e /usr/lib/systemd/system/gdm.service ]]; then
    echo "ERROR: gdm.service not found -- unexpected base image" >&2
    exit 1
fi
systemctl enable gdm.service 2>/dev/null || true

echo "Login session: ${DESKTOP_SESSION} via GDM autologin"