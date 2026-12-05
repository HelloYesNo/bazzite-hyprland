# Switch from the Hyprland desktop session back to Steam Game Mode.
###
# Wires the same thing Bazzite's own "Return to Gaming Mode" shortcut does:
#   steamos-session-select gamescope
#     -> steamosctl set-default-login-mode game
#     -> steamosctl switch-to-game-mode
# Note: that also makes Game Mode the persistent default login mode, so a
# reboot lands in Game Mode. For a one-shot switch that leaves the desktop as
# the default, set OMARCHY_GAMING_MODE_ONESHOT=1 or run:
#   steamosctl switch-to-game-mode
set -ouex pipefail

### 1. Helper the menu entry calls
cat > /usr/bin/back-to-gaming-mode <<'EOF'
#!/usr/bin/env bash
# Jump from the desktop session back into Steam Game Mode.
set -euo pipefail

if ! command -v steamosctl >/dev/null 2>&1; then
    echo "back-to-gaming-mode: steamosctl not found (not a gamescope image?)" >&2
    exit 1
fi

# Gracefully close the desktop session's Steam so the Game Mode instance owns
# the GPU and controller backends cleanly.
if command -v steam >/dev/null 2>&1; then
    steam -shutdown >/dev/null 2>&1 || true
    sleep 1
fi

if [[ ${OMARCHY_GAMING_MODE_ONESHOT:-0} == 1 ]]; then
    exec steamosctl switch-to-game-mode
fi

exec steamos-session-select gamescope
EOF
chmod 0755 /usr/bin/back-to-gaming-mode

### 2. Omarchy menu entry
## The menu is JSONC at $OMARCHY_PATH/default/omarchy/omarchy-menu.jsonc,
## overlaid per-user from ~/.config/omarchy/extensions/omarchy-menu.jsonc.
## Overlay (not patch) so image updates to the shipped menu keep working.
## Only whole-line // comments are allowed and a parse error silently drops
## every user entry, so this file stays plain.
mkdir -p /etc/skel/.config/omarchy/extensions
cat > /etc/skel/.config/omarchy/extensions/omarchy-menu.jsonc <<'EOF'
{
  "system.gaming-mode": {
    "icon": "󰓓",
    "label": "Back to Gaming Mode",
    "description": "Switch to Steam Game Mode",
    "when": "command -v steamosctl >/dev/null 2>&1",
    "action": "back-to-gaming-mode"
  }
}
EOF
chmod 0644 /etc/skel/.config/omarchy/extensions/omarchy-menu.jsonc

### 3. Fallback menu
## The Omarchy menu itself is a Quickshell (Qt/QML) plugin, and this image does
## not ship the Omarchy shell yet, so the JSONC entry above has nothing to draw
## it. fuzzel covers the same rows -- including Back to Gaming Mode -- until the
## shell lands, and is also what SUPER+ESCAPE opens by default.
cat > /usr/bin/omarchy-quick-menu <<'EOF'
#!/usr/bin/env bash
# fuzzel stand-in for `omarchy menu`: same rows, no QML shell required.
set -euo pipefail

pick() { printf '%s\n' "$@" | fuzzel --dmenu --prompt '  ' --lines 10; }

choice=$(pick \
    "Back to Gaming Mode" \
    "Lock" \
    "Logout" \
    "Reboot" \
    "Shutdown") || exit 0

case "$choice" in
    "Back to Gaming Mode") exec back-to-gaming-mode ;;
    "Lock")               exec swaylock -f -c 000000 ;;
    "Logout")             if [[ -n ${SWAYSOCK:-} ]]; then swaymsg exit; else hyprctl dispatch exit; fi ;;
    "Reboot")             exec systemctl reboot ;;
    "Shutdown")           exec systemctl poweroff ;;
esac
EOF
chmod 0755 /usr/bin/omarchy-quick-menu

### 4. Existing accounts
## /etc/skel only covers accounts created later. Existing users get the same
## overlay when they run `ujust omarchy-rice` (it copies config into ~/.config),
## or by copying the file above. Nothing else is needed at build time: /var/home
## is empty in the image, so writing there would not reach a real account.

echo "Installed back-to-gaming-mode, omarchy-quick-menu, and the menu overlay"
