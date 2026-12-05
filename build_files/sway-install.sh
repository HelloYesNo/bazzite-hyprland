#!/bin/bash
# Sway "AI mode" session: the same Omarchy desktop in i3-style minimalism.
###
# Why: every byte of desktop stack that is not needed is a byte local LLMs on
# Unsloth can have instead. Hyprland+Quickshell (plus whatever GNOME still
# leaves running under Bazzite's deck image) costs gigabytes of system RAM;
# Sway is wlroots/i3-based and starts at tens of MB resident. This session adds
# waybar + mako (already installed for the Hyprland session) and nothing else
# that is not already in the image -- the marginal install is sway itself.
set -ouex pipefail

### Install Sway itself (Fedora packages it). Everything else this session needs
### -- waybar, mako, fuzzel, foot/kitty/alacritty, swaybg/idle/lock, grim, slurp,
### wl-clipboard, playerctl/pipewire-utils, brightnessctl, nerd fonts -- is
### already installed by hyprland-install.sh.
dnf5 install -y --setopt=install_weak_deps=False sway

### ---- shared pieces ---------------------------------------------------------
SHARE=/usr/share/omarchy-sway
mkdir -p "$SHARE"

# Compositor config (mounted in from build_files/sway-config, see Containerfile)
if [[ -f /ctx/sway-config ]]; then
    install -Dm0644 /ctx/sway-config "$SHARE/config"
else
    echo "!! /ctx/sway-config missing -- add the COPY mount to the Containerfile" >&2
    exit 1
fi

### Session entry so GDM lists it (same mechanism as the Hyprland session)
mkdir -p /usr/share/wayland-sessions
cat > /usr/share/wayland-sessions/sway.desktop <<'EOF'
[Desktop Entry]
Name=Sway (Omarchy AI mode)
Comment=Low-RAM Omarchy-style Sway session for local AI workloads
Exec=/usr/bin/omarchy-sway-session
Type=Application
DesktopNames=Sway
EOF

### Session wrapper: the GDM Exec line. Sets the desktop env, ensures the
### generated state dir exists (so sway's theme include resolves on first run)
### and hands off to sway with all panels.
cat > /usr/bin/omarchy-sway-session <<'EOF'
#!/usr/bin/env bash
# Entry point for the "Sway (Omarchy AI mode)" GDM session.
set -u
export XDG_CURRENT_DESKTOP=Sway
STATE="$HOME/.local/state/omarchy-sway"
mkdir -p "$STATE"/{waybar,mako}

# First run: render the default theme (or re-render the user's staged choice)
# so the merged config below always has a color block to prepend.
[[ -f "$STATE/theme" ]] || echo tokyo-night > "$STATE/theme"
/usr/bin/omarchy-sway-theme apply >/dev/null 2>&1 || true

# sway's `include` does not reliably expand ~ or $HOME, so instead of an include
# line the merged config is built explicitly: generated theme colors + the
# shared Omarchy-style config. SUPER+SHIFT+C (omarchy-sway-refresh) rebuilds it.
/usr/bin/omarchy-sway-build-config
exec sway -c "$STATE/sway-full.conf" --all-panels > "$STATE/sway.log" 2>&1
EOF
chmod 0755 /usr/bin/omarchy-sway-session

### Config merger + live refresh. omarchy-sway-refresh is what SUPER+SHIFT+C
### runs: rebuild the merged config from whatever theme is currently staged,
### then tell the running compositor to reload it.
cat > /usr/bin/omarchy-sway-build-config <<'EOF'
#!/usr/bin/env bash
# Concatenate the generated theme colors and the shared config into the file
# sway actually starts with. Called by omarchy-sway-session at startup and by
# omarchy-sway-refresh on SUPER+SHIFT+C.
set -euo pipefail
STATE="$HOME/.local/state/omarchy-sway"
mkdir -p "$STATE"
cat "$STATE/sway-theme.conf" /usr/share/omarchy-sway/config > "$STATE/sway-full.conf"
EOF
chmod 0755 /usr/bin/omarchy-sway-build-config

cat > /usr/bin/omarchy-sway-refresh <<'EOF'
#!/usr/bin/env bash
# SUPER+SHIFT+C: re-render the theme (in case it changed), rebuild the merged
# config, reload sway.
set -euo pipefail
/usr/bin/omarchy-sway-theme apply >/dev/null 2>&1 || true
/usr/bin/omarchy-sway-build-config
swaymsg reload
EOF
chmod 0755 /usr/bin/omarchy-sway-refresh
### Autostart service: applies the staged theme, then starts bar + notifications
### + idle lock. Started once per session from a pidof guard in the sway config,
### so reloading sway never duplicates services.
cat > /usr/libexec/omarchy-sway-autostart <<'EOF'
#!/usr/bin/env bash
# Started once per session from sway's exec_always guard in the sway config.
set -u
STATE="$HOME/.local/state/omarchy-sway"

[[ -f "$STATE/theme" ]] || echo tokyo-night > "$STATE/theme"
/usr/bin/omarchy-sway-theme apply >/dev/null 2>&1 || true

# Bar (generated config + style; explicit -c/-s keeps the Hyprland session's
# skel waybar config untouched)
if ! pidof waybar >/dev/null 2>&1; then
    setsid waybar -c "$STATE/waybar/config.jsonc" -s "$STATE/waybar/style.css" \
        >>"$STATE/waybar.log" 2>&1 &
fi

# Notifications (generated mako config)
if ! pidof mako >/dev/null 2>&1; then
    setsid mako --config "$STATE/mako/config" >>"$STATE/mako.log" 2>&1 &
fi

# Lock when idle, Omarchy-style. swayidle comes with the wlroots stack.
if command -v swayidle >/dev/null 2>&1 && ! pidof swayidle >/dev/null 2>&1; then
    setsid swayidle -w \
        timeout 600 'swaylock -f' \
        before-sleep 'swaylock -f' >>"$STATE/swayidle.log" 2>&1 &
fi

wait
EOF
chmod 0755 /usr/libexec/omarchy-sway-autostart
### ---- the theme command: Omarchy colors.toml -> sway/waybar/mako ------------
cat > /usr/bin/omarchy-sway-theme <<'PYEOF'
#!/usr/bin/env python3
"""Render an Omarchy theme into every file the Sway AI-mode session reads.

Usage:
  omarchy-sway-theme list            available themes (all vendored colors.toml)
  omarchy-sway-theme show            current theme name
  omarchy-sway-theme set NAME        stage NAME as the session theme + apply it
  omarchy-sway-theme apply           re-render files from the staged theme

Files written under ~/.local/state/omarchy-sway/:
  sway-theme.conf      client.* colors included by the sway config
  waybar/config.jsonc  bar layout (sway module, terminal button like Omarchy's)
  waybar/style.css     bar palette
  mako/config          notification palette
"""
import os, re, sys

HOME = os.environ.get("HOME", "/home/user")
STATE = os.path.join(HOME, ".local/state/omarchy-sway")
THEMES_DIR = "/usr/share/omarchy/themes"


def parse_colors_toml(path):
    colors = {}
    with open(path) as fh:
        for line in fh:
            m = re.match(r'^\s*([a-z_]+)\s*=\s*"([^"]+)"', line)
            if m:
                colors[m.group(1)] = m.group(2)
    return colors


def theme_list():
    if not os.path.isdir(THEMES_DIR):
        return []
    return sorted(d for d in os.listdir(THEMES_DIR)
                  if os.path.isfile(os.path.join(THEMES_DIR, d, "colors.toml")))


def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as fh:
        fh.write(text)
WAYBAR_CONFIG = """{
  "layer": "top",
  "position": "top",
  "height": 34,
  "spacing": 6,
  "margin-top": 6,
  "margin-left": 10,
  "margin-right": 10,
  "modules-left": ["sway/workspaces", "custom/terminal"],
  "modules-center": ["clock"],
  "modules-right": ["pulseaudio", "network", "battery", "tray"],
  "sway/workspaces": {
    "format": "{icon}",
    "on-click": "activate"
  },
  "custom/terminal": {
    "format": "\uf120",
    "tooltip": "Terminal (SUPER + RETURN)",
    "on-click": "foot"
  },
  "clock": {
    "format": "{:%H:%M}",
    "tooltip-format": "{:%A %d %B %Y}"
  },
  "pulseaudio": {
    "format": "{icon} {volume}%",
    "format-muted": "\uf6a9 muted",
    "on-click": "pavucontrol"
  },
  "network": {
    "format-wifi": "\uf1eb {essid}",
    "format-ethernet": "\uf0ac {ifname}",
    "format-disconnected": "\uf127 offline",
    "tooltip-format-wifi": "{essid} ({signalStrength}%)",
    "on-click": "omarchy-quick-menu"
  },
  "battery": {
    "states": { "warning": 25, "critical": 10 },
    "format": "{icon} {capacity}%",
    "format-charging": "\uf1e6 {capacity}%"
  },
  "tray": { "spacing": 8 }
}
"""

WAYBAR_STYLE = """/* Generated by omarchy-sway-theme from theme '{name}'. */
* {{
  font-family: "JetBrainsMono Nerd Font", "Symbols Nerd Font", monospace;
  font-size: 13px;
  border: none;
  border-radius: 0;
  min-height: 0;
}}

window#waybar {{ background: transparent; color: {fg}; }}

.modules-left, .modules-center, .modules-right {{
  background: {bg};
  border: 1px solid {sel};
  border-radius: 10px;
  padding: 0 10px;
}}

#workspaces button {{
  padding: 0 6px;
  color: {muted};
  background: transparent;
  border-radius: 8px;
}}

#workspaces button.active {{ color: {accent}; background: {sel}; }}
#workspaces button.urgent {{ color: #f7768e; }}

#clock, #pulseaudio, #network, #battery, #tray, #custom-terminal {{ padding: 0 8px; color: {fg}; }}
#battery.warning {{ color: #e0af68; }}
#battery.critical {{ color: #f7768e; }}
"""

MAKO_CONFIG = """# Generated by omarchy-sway-theme from theme '{name}'.
font=JetBrainsMono Nerd Font 11
width=350
margin-top=6
margin-right=10
background-color={bg}
text-color={fg}
border-color={accent}
border-size=2
padding=8
default-timeout=5000
"""

SWAY_THEME = """# Generated by omarchy-sway-theme from theme '{name}'. Do not edit.
client.background {bg}
# class                 border  backgr  text      indicator child_border
client.focused          {accent} {bg}      {fg}     {muted}    {accent}
client.focused_inactive {muted}  {dark_bg} {fg}     {muted}    {muted}
client.unfocused        {muted}  {dark_bg} {muted}  {muted}    {dark_bg}
client.urgent           #f7768e  {dark_bg} #ffffff  {sel}      #f7768e
client.placeholder      {dark_bg} {dark_bg} {fg}     {dark_bg}  {dark_bg}
"""


def apply(name):
    colors = parse_colors_toml(os.path.join(THEMES_DIR, name, "colors.toml"))
    vals = dict(
        name=name,
        bg=colors.get("background", "#1a1b26"),
        dark_bg=colors.get("dark_background", "#13141c"),
        fg=colors.get("foreground", "#a9b1d6"),
        accent=colors.get("accent") or colors.get("blue", "#7aa2f7"),
        muted=colors.get("muted", "#414868"),
        sel=colors.get("selection", colors.get("dark_background", "#13141c")),
    )
    write(os.path.join(STATE, "sway-theme.conf"), SWAY_THEME.format(**vals))
    write(os.path.join(STATE, "waybar/config.jsonc"), WAYBAR_CONFIG)
    write(os.path.join(STATE, "waybar/style.css"), WAYBAR_STYLE.format(**vals))
    write(os.path.join(STATE, "mako/config"), MAKO_CONFIG.format(**vals))
    print(f"omarchy-sway-theme: applied '{name}' -> {STATE}")


def main():
    args = sys.argv[1:]
    cmd = args[0] if args else "show"

    if cmd == "list":
        current = None
        p = os.path.join(STATE, "theme")
        if os.path.exists(p):
            current = open(p).read().strip()
        for t in theme_list():
            print(("* " if t == current else "  ") + t)
    elif cmd == "show":
        p = os.path.join(STATE, "theme")
        print(open(p).read().strip() if os.path.exists(p) else "(none yet)")
    elif cmd == "set":
        name = args[1] if len(args) > 1 else None
        if not name or name not in theme_list():
            sys.exit(f"unknown theme: {name!r} (see `omarchy-sway-theme list`)")
        write(os.path.join(STATE, "theme"), name + "\n")
        apply(name)
        print("note: press SUPER+SHIFT+C in a running session to apply it live.")
    elif cmd == "apply":
        p = os.path.join(STATE, "theme")
        name = open(p).read().strip() if os.path.exists(p) else "tokyo-night"
        if name not in theme_list():
            name = "tokyo-night"
        apply(name)
    else:
        sys.exit(f"usage: {sys.argv[0]} [list|show|set NAME|apply]")


if __name__ == "__main__":
    main()
PYEOF
chmod 0755 /usr/bin/omarchy-sway-theme

echo "Sway AI-mode session installed."
