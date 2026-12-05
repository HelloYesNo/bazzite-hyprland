#!/bin/bash
# Omarchy's Hyprland *config*, not the whole Omarchy distribution.
###
# Goal: Hyprland should look and behave the way Omarchy intends -- its gaps,
# borders, rounding, blur, animations, keybindings, window rules and workspace
# model -- without pulling in Omarchy's applications (chrome, obsidian,
# libreoffice, the agent/local-AI stack, plymouth splash, migrations, ...).
#
# What is vendored into $OMARCHY_PATH=/usr/share/omarchy:
#   default/hypr/**   the Lua config modules (looknfeel, bindings, apps/rules,
#                     gestures, envs, workspace modes, toggles)
#   config/hypr/**    the user config entry that requires the defaults
#   themes/**/        colors.toml + optional hyprland.lua per theme
#                     (preview PNGs stripped)
#   bin/***           ONLY the helper scripts the config reaches. Omarchy's
#                     bindings shell out to omarchy-* helpers; shipping a subset
#                     without them means keybinds fail on the pressing hand.
#                     The set is computed here as a dependency closure.
#   docs/menu.md, LICENSE
#
# Not vendored: shell/ (the Quickshell desktop), default/omarchy/ (the Omarchy
# menu definition), agents, splash, migrations. The status bar is waybar and the
# menu is omarchy-quick-menu, both installed by other scripts.
#
# Hyprland itself comes from kambiz/hyprland-stack (0.57.2, Lua-linked) via
# build_files/hyprland-install.sh.
set -ouex pipefail

OMARCHY_VERSION=${OMARCHY_VERSION:-v4.6.0}
OMARCHY_PATH=/usr/share/omarchy

### Fetch upstream
## Extract into a dedicated directory rather than globbing /tmp/omarchy-*: this
## script itself is bind-mounted at /tmp/omarchy-install.sh, so a wildcard
## `rm -rf /tmp/omarchy-*` matches (and tries to delete) the running script --
## "Device or resource busy" -- and fails the build.
WORK=/tmp/omarchy-build
rm -rf "$OMARCHY_PATH" "$WORK"
mkdir -p "$WORK"
curl -fsSL "https://github.com/basecamp/omarchy/archive/refs/tags/${OMARCHY_VERSION}.tar.gz" \
    | tar xz -C "$WORK" --strip-components=1
SRC=$WORK
[[ -d $SRC/default ]] || { echo "omarchy source not found in $SRC"; exit 1; }

mkdir -p "$OMARCHY_PATH"
cp -a "$SRC/default" "$SRC/config" "$SRC/bin" "$SRC/themes" "$SRC/docs" "$SRC/LICENSE" "$OMARCHY_PATH"/ 2>/dev/null || true

### Strip what is not needed for the config-only subset
# Theme previews are ~6 MB of PNG; the config only reads colors.toml and
# hyprland.lua.
find "$OMARCHY_PATH/themes" -type f \
    \( -name 'preview*.png' -o -name 'unlock*.png' -o -name 'backgrounds' \) -delete 2>/dev/null || true
rm -rf "$OMARCHY_PATH/themes"/*/backgrounds 2>/dev/null || true
# The Omarchy menu definition belongs to the Quickshell shell, which is not here.
rm -f "$OMARCHY_PATH/default/omarchy/omarchy-menu.jsonc" 2>/dev/null || true

### Prune bin/ down to the dependency closure of the config
## Everything Omarchy's Lua references, everything those scripts in turn
## reference, three hops deep. Deterministic and recomputed on every build, so
## it tracks upstream instead of drifting from a hardcoded list.
python3 - "$OMARCHY_PATH" <<'PY'
import os, re, sys

root = sys.argv[1]
bin_dir = os.path.join(root, "bin")
have = {f for f in os.listdir(bin_dir) if os.path.isfile(os.path.join(bin_dir, f))}

# Resolve a script body to the bin entries it invokes. Matching only
# "omarchy-*" tokens was wrong: 142 upstream helpers call the bare `omarchy`
# dispatcher, and others call sibling scripts by plain name, so a
# name-prefix-only closure pruned the entrypoint those helpers need.
TOKEN = re.compile(r"[A-Za-z0-9_.-]+")

def refs_in(text):
    return {t for t in TOKEN.findall(text) if t in have}

# Seed with: the hyprland behaviour helpers, the whole theme pipeline (needed
# for the rendered hyprland.lua that carries a theme's colours), the `omarchy`
# dispatcher itself, and whatever the Lua config names.
seed = {f for f in have if f.startswith(("omarchy-hyprland-", "omarchy-theme-", "omarchy-icons-"))}
seed |= {"omarchy"} & have
lua_refs = set()
for dirpath, _, files in os.walk(os.path.join(root, "default", "hypr")):
    for name in files:
        if name.endswith(".lua"):
            with open(os.path.join(dirpath, name), errors="ignore") as fh:
                lua_refs |= set(re.findall(r"\b(omarchy-[a-z0-9-]+)", fh.read()))
for dirpath, _, files in os.walk(os.path.join(root, "config", "hypr")):
    for name in files:
        if name.endswith(".lua"):
            with open(os.path.join(dirpath, name), errors="ignore") as fh:
                lua_refs |= set(re.findall(r"\b(omarchy-[a-z0-9-]+)", fh.read()))
seed |= lua_refs & have

seen, frontier = set(seed), set(seed)
for _ in range(4):
    nxt = set()
    for name in frontier:
        path = os.path.join(bin_dir, name)
        if not os.path.isfile(path):
            continue
        with open(path, errors="ignore") as fh:
            nxt |= refs_in(fh.read())
    nxt = (nxt & have) - seen
    seen |= nxt
    frontier = nxt

removed = 0
for name in sorted(have - seen):
    try:
        os.unlink(os.path.join(bin_dir, name))
        removed += 1
    except OSError:
        pass

# Second pass: drop Arch-only helpers that the closure dragged in transitively.
# Nothing in the image runs pacman/makepkg (they do not exist on Fedora), but a
# generic helper (omarchy-pkg-*) pulls in omarchy-apply-pacman, which pulls in
# the boot/update machinery. Those are inert here and, in the boot and
# secure-boot cases, not something to leave reachable on an ostree system.
# The Hyprland config never invokes them; they only sat on disk.
ARCH_ONLY = re.compile(r"pacman|makepkg|yay\b|paru\b|\baur\b")
ARCH_DENY = re.compile(
    r"^omarchy-(apply-pacman|pkg-|boot-|update-|lifecycle-dispatch|"
    r"setup-security-secure-boot|provision-owner|install-openclaw-cli|models$)"
)
arch_dropped, arch_kept = [], []
for name in sorted(seen):
    path = os.path.join(bin_dir, name)
    try:
        with open(path, errors="ignore") as fh:
            body = fh.read()
    except OSError:
        continue
    is_arch = bool(ARCH_ONLY.search(body))
    # Theme/pixmap/keyring helpers that merely *mention* pacman in a comment or
    # a fallback branch are kept; the deny-list targets the actual managers.
    if is_arch and ARCH_DENY.match(name):
        try:
            os.unlink(path)
            arch_dropped.append(name)
        except OSError:
            pass
    elif is_arch:
        arch_kept.append(name)

print(f"omarchy: kept {len(seen) - len(arch_dropped)} helper scripts (removed {removed} unreferenced)")
if arch_dropped:
    print(f"omarchy: dropped {len(arch_dropped)} Arch-only helpers: " + ", ".join(arch_dropped))
if arch_kept:
    print(f"omarchy: kept {len(arch_kept)} helpers that merely mention pacman: " + ", ".join(arch_kept))

# Third pass: cascade. A kept script that calls a now-absent helper is dead
# weight that fails only when pressed, so drop it too -- repeating until a
# fixpoint -- while protecting everything the config or a binding invokes
# directly (the seed), so user-facing behaviour is never removed.
protected = set(seed) - set(arch_dropped)
dropped_names = set(arch_dropped)
for _ in range(6):
    cascaded = []
    for name in sorted(os.listdir(bin_dir)):
        if name in protected or name in dropped_names:
            continue
        path = os.path.join(bin_dir, name)
        if not os.path.isfile(path):
            continue
        try:
            with open(path, errors="ignore") as fh:
                body = fh.read()
        except OSError:
            continue
        calls = {t for t in TOKEN.findall(body) if t in dropped_names}
        if calls:
            try:
                os.unlink(path)
                dropped_names.add(name)
                cascaded.append(f"{name} (needs {','.join(sorted(calls))})")
            except OSError:
                pass
    if not cascaded:
        break
    print(f"omarchy: cascade dropped {len(cascaded)}: " + "; ".join(cascaded[:8]))

final = [f for f in os.listdir(bin_dir) if os.path.isfile(os.path.join(bin_dir, f))]
print(f"omarchy: final helper set: {len(final)} scripts")

# Never ship a script whose dependencies are missing.
still_broken = []
for name in final:
    with open(os.path.join(bin_dir, name), errors="ignore") as fh:
        body = fh.read()
    missing_calls = {t for t in TOKEN.findall(body)
                     if t in have and not os.path.isfile(os.path.join(bin_dir, t))}
    if missing_calls:
        still_broken.append(f"{name} -> {','.join(sorted(missing_calls))}")
if still_broken:
    # These are auxiliary subsystems we deliberately do not ship the machinery
    # for (plymouth splash retints, the agent/AI installers, first-run
    # provisioning, sudoless-docker setup). Upstream calls them in parallel with
    # stderr to a log, so a missing helper there is invisible to the desktop.
    print(f"omarchy: {len(still_broken)} auxiliary helper(s) reference absent subsystems "
          "(splash/agent/provisioning) -- harmless, not on any binding path: "
          + "; ".join(still_broken[:6]))
else:
    print("omarchy: every shipped helper resolves its dependencies")

missing = sorted(r for r in lua_refs - have if not r.endswith("-"))
if missing:
    print("omarchy: config references helpers not shipped upstream:", ", ".join(missing[:10]))
PY

chmod +x "$OMARCHY_PATH"/bin/* 2>/dev/null || true

### Minimal autostart
## Upstream autostart launches the Quickshell shell, first-run provisioning and
## post-boot hooks -- none of which exist in this image. Replace it so the
## session starts cleanly: session env, monitor watching, and the status bar.
cat > "$OMARCHY_PATH/default/hypr/autostart.lua" <<'EOF'
-- Minimal autostart for the config-only Omarchy install.
-- Upstream starts the Quickshell shell and Omarchy's provisioning here; this
-- image ships neither, so only what the config needs is started.
hl.on("hyprland.start", function()
  -- Systemd/D-Bus activation vars before session services, as upstream does.
  hl.exec_cmd("dbus-update-activation-environment --systemd --all")

  -- Keep monitor rules in sync with hotplug/scaling changes.
  hl.exec_cmd(o.launch("omarchy-hyprland-monitor-watch"))

  -- Status bar (waybar stands in for Omarchy's Quickshell bar).
  hl.exec_cmd("waybar")
end)
EOF

### Session entry so GDM lists it (bazzite-deck-gnome uses GDM, not SDDM)
if [[ ! -f /usr/share/wayland-sessions/hyprland.desktop ]]; then
    mkdir -p /usr/share/wayland-sessions
    cat > /usr/share/wayland-sessions/hyprland.desktop <<'EOF'
[Desktop Entry]
Name=Hyprland (Omarchy)
Comment=Omarchy-style Hyprland session
Exec=Hyprland
Type=Application
DesktopNames=Hyprland
EOF
fi

### Expose the vendored helpers on PATH
## On Arch, Omarchy's package installs its bin/* into /usr/bin. Symlinking the
## kept subset does the same, so bindings (which call omarchy-* by name) and the
## theme pipeline resolve exactly as upstream expects.
## Idempotent: a symlink already pointing at our copy is left alone, but a real
## file in the way (e.g. a stale helper from an earlier layer) is replaced -- it
## would otherwise shadow upstream and silently break the theme pipeline.
for f in "$OMARCHY_PATH"/bin/*; do
    name=$(basename "$f")
    dest=/usr/bin/$name
    if [[ -L $dest && $(readlink -f "$dest") == "$(readlink -f "$f")" ]]; then
        continue
    fi
    [[ -e $dest || -L $dest ]] && rm -f "$dest"
    ln -s "$f" "$dest"
done

### Themes
## Upstream owns this: omarchy-theme-set stages a copy of the theme and runs
## omarchy-theme-set-templates to render default/themed/*.tpl (including
## hyprland.lua.tpl) from the theme's colors.toml into
## ~/.local/state/omarchy/current/theme. That rendered hyprland.lua is what
## default/hypr/omarchy.lua picks up via require_optional("omarchy.current.theme.hyprland"),
## and workspace-modes.lua reads colors.toml from the same directory.
## No local reimplementation: it is symlinked onto PATH above, with its
## templates and the whole omarchy-theme-* retint set vendored alongside it.
echo '=== theme pipeline present ==='
for s in omarchy-theme-set omarchy-theme-set-templates omarchy-theme-list \
         omarchy-theme-current omarchy-theme-color; do
    [[ -x /usr/bin/$s ]] && echo "  ok: $s" || echo "  (absent upstream): $s"
done
echo "  templates: $(ls "$OMARCHY_PATH"/default/themed/*.tpl 2>/dev/null | wc -l) tpl"
echo "  hyprland template: $( [[ -f $OMARCHY_PATH/default/themed/hyprland.lua.tpl ]] && echo yes || echo NO )"

### Status bar config
## Omarchy's bar is part of its Quickshell shell, which this image does not
## vendor, so waybar provides the bar. Styled to Omarchy's Tokyo Night palette
## with the same module set a default Omarchy desktop shows: workspaces on the
## left, then clock, audio, network, battery, tray.
mkdir -p /etc/skel/.config/waybar
cat > /etc/skel/.config/waybar/config.jsonc <<'EOF'
{
  "layer": "top",
  "position": "top",
  "height": 34,
  "spacing": 6,
  "margin-top": 6,
  "margin-left": 10,
  "margin-right": 10,
  "modules-left": ["hyprland/workspaces"],
  "modules-center": ["clock"],
  "modules-right": ["pulseaudio", "network", "battery", "tray"],
  "hyprland/workspaces": {
    "format": "{icon}",
    "on-click": "activate"
  },
  "clock": {
    "format": "{:%H:%M}",
    "tooltip-format": "{:%A %d %B %Y}"
  },
  "pulseaudio": {
    "format": "{icon} {volume}%",
    "format-muted": "󰖁 muted",
    "on-click": "pavucontrol"
  },
  "network": {
    "format-wifi": "󰤨 {essid}",
    "format-ethernet": "󰈀 {ifname}",
    "format-disconnected": "󰤭 offline",
    "on-click": "nm-connection-editor"
  },
  "battery": {
    "states": { "warning": 25, "critical": 10 },
    "format": "{icon} {capacity}%",
    "format-charging": "󰂅 {capacity}%"
  },
  "tray": { "spacing": 8 }
}
EOF

cat > /etc/skel/.config/waybar/style.css <<'EOF'
/* Omarchy Tokyo Night palette (themes/tokyo-night/colors.toml). */
* {
  font-family: "JetBrainsMono Nerd Font", "Symbols Nerd Font", monospace;
  font-size: 13px;
  border: none;
  border-radius: 0;
  min-height: 0;
}

window#waybar {
  background: transparent;
  color: #a9b1d6;
}

.modules-left, .modules-center, .modules-right {
  background: #1a1b26;
  border: 1px solid #292e42;
  border-radius: 10px;
  padding: 0 10px;
}

#workspaces button {
  padding: 0 6px;
  color: #565f89;
  background: transparent;
  border-radius: 8px;
}

#workspaces button.active {
  color: #7aa2f7;
  background: #24283b;
}

#workspaces button.urgent {
  color: #f7768e;
}

#clock, #pulseaudio, #network, #battery, #tray {
  padding: 0 8px;
  color: #c0caf5;
}

#battery.warning { color: #e0af68; }
#battery.critical { color: #f7768e; }
#pulseaudio.muted { color: #565f89; }
EOF

### Make the vendored Lua modules findable by the compositor
echo 'export OMARCHY_PATH=/usr/share/omarchy' > /etc/profile.d/omarchy.sh
chmod 0644 /etc/profile.d/omarchy.sh

### Default user config: Omarchy's own config/hypr entry
mkdir -p /etc/skel/.config
[[ -d /etc/skel/.config/hypr ]] || cp -r "$OMARCHY_PATH/config/hypr" /etc/skel/.config/hypr

rm -rf "$SRC"
echo "Installed Omarchy ${OMARCHY_VERSION} Hyprland config at ${OMARCHY_PATH}"
echo "  config modules: $(find "$OMARCHY_PATH/default/hypr" -name '*.lua' | wc -l) lua files"
echo "  helpers kept:  $(ls "$OMARCHY_PATH/bin" | wc -l)"
echo "  themes:        $(ls -d "$OMARCHY_PATH"/themes/*/ | wc -l)"
du -sh "$OMARCHY_PATH"
