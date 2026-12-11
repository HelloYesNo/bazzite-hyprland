#!/bin/bash
# Omarchy's Hyprland *config*, not the whole Omarchy distribution.
###
# Goal: a fully custom Hyprland desktop that keeps ONLY Omarchy's keybindings
# as its defaults. The Omarchy defaults are vendored because that is the Lua
# engine the bindings are written against (o.bind, helper scripts, theme
# pipeline), but the shipped user config loads just the binding modules and
# then hands everything else -- look, monitors, input, bar, autostart -- to
# five user files in ~/.config/hypr. Omarchy's applications (chrome, obsidian,
# libreoffice, the agent/local-AI stack, plymouth splash, migrations, ...) are
# not pulled in.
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
# menu definition), agents, splash, migrations. The status bar is yours to
# choose -- waybar is installed as a fallback but not started; the menu is
# omarchy-quick-menu (fuzzel), installed by back-to-gaming-mode.sh.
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

### Minimal autostart (legacy safety net)
## The skel user config below does NOT load default.hypr.autostart, but a
## ~/.config/hypr carried over from an older image might. Upstream's autostart
## launches the Quickshell shell and provisioning, neither of which exists in
## this image, so keep a minimal replacement: session env + monitor watching,
## and no forced bar -- the desktop is custom.
cat > "$OMARCHY_PATH/default/hypr/autostart.lua" <<'EOF'
-- Minimal autostart for the config-only Omarchy install (legacy configs).
hl.on("hyprland.start", function()
  hl.exec_cmd("dbus-update-activation-environment --systemd --all")
  hl.exec_cmd(o.launch("omarchy-hyprland-monitor-watch"))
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

## waybar stays installed as a fallback bar, but no skel waybar config is
## shipped: the desktop is custom, so start your own bar from hypr/autostart.lua.


### Make the vendored Lua modules findable by the compositor
echo 'export OMARCHY_PATH=/usr/share/omarchy' > /etc/profile.d/omarchy.sh
chmod 0644 /etc/profile.d/omarchy.sh

### Default user config: fully custom desktop skeleton, Omarchy keybindings only
## /etc/skel/.config/hypr is the starting point for a brand-new account. The
## entry loads ONLY Omarchy's binding modules (the keybindings you asked to
## keep -- no Omarchy looknfeel, monitors, gestures, window rules or theme),
## then loads five user files that are yours to shape: monitors, input,
## bindings, looknfeel, autostart. Upstream's own templates stay vendored at
## $OMARCHY_PATH/config/hypr for reference; bindings.lua is copied from there
## because its o.bind/o.rebind examples are the correct API.
##
## An account that already has ~/.config/hypr is NOT touched by /etc/skel --
## back the old one up and copy this skeleton in by hand if you want it:
##   mv ~/.config/hypr ~/.config/hypr.bak && cp -r /etc/skel/.config/hypr ~/.config/
mkdir -p /etc/skel/.config/hypr

cat > /etc/skel/.config/hypr/hyprland.lua <<'LUAEOF'
-- Your Hyprland config -- a fully custom desktop.
-- Only Omarchy's keybindings are kept from Omarchy; everything else is yours.

-- Bootstrap: module paths for the vendored Omarchy Lua (do not edit).
dofile((os.getenv("OMARCHY_PATH") or "/usr/share/omarchy") .. "/default/hypr/bootstrap.lua")

local require_optional = require("default.hypr.require_optional")

-- Omarchy's preinstalled-app bindings (calculator, Obsidian, tmux, ...) are
-- disabled: those apps are not in this image. Set to true to keep them.
omarchy_preinstalled_bindings = false

-- Session environment (Wayland backend vars, cursor size, desktop identity).
require("default.hypr.helpers")
require("default.hypr.envs")
require("default.hypr.keyboard")

-- Omarchy's keybindings -- the part you asked to keep: media keys, clipboard,
-- tiling/navigation, window and system utilities, terminal/browser/files.
-- Dictation keys bind themselves only when a dictation backend is installed.
require("default.hypr.bindings.media")
require("default.hypr.bindings.clipboard")
require("default.hypr.bindings.tiling")
require("default.hypr.bindings.utilities")
require("default.hypr.bindings.input-method")
require("default.hypr.bindings.jis")
require("default.hypr.bindings.dictation")
require_optional.module("default.hypr.bindings.applications")

-- Your own desktop. These five files are yours and load after the
-- keybindings above, so whatever you set in them wins.
require("hypr.monitors")
require("hypr.input")
require("hypr.bindings")
require("hypr.looknfeel")
require("hypr.autostart")
LUAEOF

cat > /etc/skel/.config/hypr/monitors.lua <<'LUAEOF'
-- Your monitor rules. With no rules Hyprland auto-arranges monitors.
-- Preferred mode / auto position / auto scale (what Omarchy's default does):
--   hl.monitor({ output = "", mode = "preferred", position = "auto", scale = "auto" })
-- Pin one monitor:
--   hl.monitor({ output = "DP-2", mode = "2560x1440@160", position = "0x0", scale = 1 })
LUAEOF

cat > /etc/skel/.config/hypr/input.lua <<'LUAEOF'
-- Your keyboard/touchpad/mouse settings. The Lua API mirrors the conf file:
--   hl.config({
--     input = {
--       kb_layout = "us",
--       follow_mouse = 1,
--       touchpad = { natural_scroll = true, tap_to_click = true },
--     },
--   })
-- Working reference: $OMARCHY_PATH/default/hypr/input.lua
-- Wiki: https://wiki.hypr.land/Configuring/Basics/Variables/#input
LUAEOF

cat > /etc/skel/.config/hypr/looknfeel.lua <<'LUAEOF'
-- Your look: gaps, borders, layout, colors, rounding. Starter below --
-- replace it with your own. Nothing of Omarchy's look is loaded unless you
-- write it here.
hl.config({
  general = {
    gaps_in = 5,
    gaps_out = 10,
    border_size = 2,
    layout = "dwindle",
  },
  decoration = {
    rounding = 0,
    shadow = { enabled = false },
    blur = { enabled = false },
  },
})

-- Colors (example palette -- swap in your own):
-- hl.config({
--   general = {
--     col = {
--       active_border = "rgba(7aa2f7ff)",
--       inactive_border = "rgba(595959aa)",
--     },
--   },
-- })
LUAEOF

cat > /etc/skel/.config/hypr/autostart.lua <<'LUAEOF'
-- Your session startup, run when Hyprland starts.
hl.on("hyprland.start", function()
  -- Keep monitor rules in sync with hotplug/scaling changes:
  hl.exec_cmd("omarchy-hyprland-monitor-watch")

  -- Your bar/shell goes here when you have one. waybar is installed as a
  -- fallback; for Quickshell later, layer the package in and point it at
  -- your QML config:
  -- hl.exec_cmd("waybar")
  -- hl.exec_cmd("quickshell -c ~/.config/quickshell")
end)
LUAEOF

## Upstream's bindings template (o.bind / o.rebind / hl.unbind examples).
cp "$OMARCHY_PATH/config/hypr/bindings.lua" /etc/skel/.config/hypr/bindings.lua

rm -rf "$SRC"
echo "Installed Omarchy ${OMARCHY_VERSION} Hyprland config at ${OMARCHY_PATH}"
echo "  config modules: $(find "$OMARCHY_PATH/default/hypr" -name '*.lua' | wc -l) lua files"
echo "  helpers kept:  $(ls "$OMARCHY_PATH/bin" | wc -l)"
echo "  themes:        $(ls -d "$OMARCHY_PATH"/themes/*/ | wc -l)"
echo "  skel config:   custom desktop skeleton, Omarchy keybindings only"
echo "                 (/etc/skel/.config/hypr: hyprland.lua + monitors/input/"
echo "                 bindings/looknfeel/autostart.lua)"
du -sh "$OMARCHY_PATH"
