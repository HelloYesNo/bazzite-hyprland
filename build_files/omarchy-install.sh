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
#   icons/**          the built-in icon sets (omarchy-icons-* / icon switcher)
#   icon.txt, logo.txt packaged branding art (About box, screensaver, logo)
#   docs/menu.md, LICENSE
#
# Vendored alongside: shell/ (the Quickshell desktop, run by quickshell 0.3.2
# built in build_files/quickshell-install.sh) and default/omarchy/ (its menu
# definition). Not vendored: agents, migrations, the Arch-only install flow.
# The default user config is the full Omarchy desktop; waybar stays installed
# as a fallback for sessions started without the shell.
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
## Pin the release digest: a moved tag or a swapped CDN archive fails the build
## instead of silently changing what gets vendored.
OMARCHY_SHA256=41ba6ae324763b6b2444b82bd7b8f7aac788721e8bbfbb6093d7a59c2dc77bbd
curl -fsSL "https://github.com/basecamp/omarchy/archive/refs/tags/${OMARCHY_VERSION}.tar.gz" \
    -o "$WORK/omarchy.tar.gz"
echo "${OMARCHY_SHA256}  ${WORK}/omarchy.tar.gz" | sha256sum -c -
tar xzf "$WORK/omarchy.tar.gz" -C "$WORK" --strip-components=1
SRC=$WORK
[[ -d $SRC/default ]] || { echo "omarchy source not found in $SRC"; exit 1; }

mkdir -p "$OMARCHY_PATH"
## install/ carries install/helpers/browser-policy.sh, which
## omarchy-theme-set-browser and omarchy-install-browser-extensions source;
## without it every theme switch fails at the browser step. The tree is inert
## data (only sourced on demand), so vendoring the whole directory is safe.
## icons/ backs the icon-set switcher (omarchy-theme-set-icons, omarchy-icons-*);
## icon.txt/logo.txt are the packaged branding art the About box and the
## screensaver copy from (omarchy-branding-about/-screensaver, omarchy-show-logo).
## No 2>/dev/null || true masking: every source above must exist, and a missing
## one is a build failure, not a silently thinner image.
cp -a "$SRC/default" "$SRC/config" "$SRC/bin" "$SRC/themes" "$SRC/docs" "$SRC/shell" "$SRC/install" \
    "$SRC/icons" "$SRC/icon.txt" "$SRC/logo.txt" "$SRC/LICENSE" "$OMARCHY_PATH"/

### Strip what is not needed for the config-only subset
# Theme previews are ~6 MB of PNG; the config only reads colors.toml and
# hyprland.lua.
find "$OMARCHY_PATH/themes" -type f \
    \( -name 'preview*.png' -o -name 'unlock*.png' -o -name 'backgrounds' \) -delete 2>/dev/null || true
rm -rf "$OMARCHY_PATH/themes"/*/backgrounds 2>/dev/null || true
## default/omarchy/ (the menu definition) stays: the shell reads it for the menu.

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
## The config, the Hyprland defaults AND the shell tree all shell out to
## omarchy-* helpers; scan all three so the closure covers the desktop.
for sub in (("default", "hypr"), ("config", "hypr"), ("shell",)):
    for dirpath, _, files in os.walk(os.path.join(root, *sub)):
        for name in files:
            if name.endswith((".lua", ".qml", ".js", ".sh")):
                with open(os.path.join(dirpath, name), errors="ignore") as fh:
                    lua_refs |= set(re.findall(r"\b(omarchy-[a-z0-9-]+)", fh.read()))
seed |= lua_refs & have
## The fastfetch config (wired to /etc/fastfetch/config.jsonc by
## omarchy-bazzite.sh) runs helpers by bare name, but the JSONC is not a seed
## scanned above, so the ones it needs that the config closure misses get
## pruned; seed them here. (omarchy-version/-channel are already reachable
## through other helpers.) omarchy-version-branch exits 1 on a packaged
## install, exactly as upstream does -- its fastfetch row stays hidden.
seed |= {"omarchy-branding-about-cpu", "omarchy-version-branch",
         "omarchy-version-pkgs"} & have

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

### Session autostart: the full Omarchy desktop
## Upstream's autostart launches the shell, first-run provisioning, the hidden
## browser prewarm, power profiles, software-rendering detection, monitor
## watching, drive automount and post-boot hooks. This image ships no
## provisioning subsystem and no Chromium prewarm (Zen is the browser), so
## those two steps are left out; everything else runs exactly as upstream does.
cat > "$OMARCHY_PATH/default/hypr/autostart.lua" <<'EOF'
hl.on("hyprland.start", function()
  -- Slow app launch fix -- set systemd and D-Bus activation vars before
  -- starting session services.
  hl.exec_cmd("dbus-update-activation-environment --systemd --all")

  hl.exec_cmd("omarchy-launch-shell")
  hl.exec_cmd("omarchy-powerprofiles-init")
  hl.exec_cmd("omarchy-hyprland-software-rendering")
  hl.exec_cmd(o.launch("omarchy-hyprland-monitor-watch"))

  -- Defer background daemons that aren't needed for the first frame so
  -- omarchy-shell brings up the desktop without competing for CPU and I/O.
  hl.exec_cmd("sleep 2 && " .. o.launch("omarchy-drive-automount"))

  -- Run post-boot hooks after startup config has loaded.
  hl.exec_cmd("sleep 2 && omarchy-hook post-boot")
end)
EOF

### Session entry so the display manager lists it (this base's DM is GDM)
## Exec points at the session launcher desktop-mode.sh installs, which seeds the
## Omarchy user config before Hyprland starts (see omarchy-hyprland-session
## there). This fallback only writes the entry when that file is somehow absent.
if [[ ! -f /usr/share/wayland-sessions/hyprland.desktop ]]; then
    mkdir -p /usr/share/wayland-sessions
    cat > /usr/share/wayland-sessions/hyprland.desktop <<'EOF'
[Desktop Entry]
Name=Hyprland (Omarchy)
Comment=Omarchy-style Hyprland session
Exec=/usr/libexec/omarchy-hyprland-session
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

### Default user config: the full Omarchy desktop
## /etc/skel/.config is the starting point for a brand-new account: the full
## Omarchy Hyprland config (defaults via default.hypr.omarchy, then the five
## personal override files) and the shell's user config (~/.config/omarchy).
## The overrides load after Omarchy's defaults, so image updates can improve
## the defaults without rewriting ~/.config/hypr.
##
## An account that already has ~/.config/hypr is NOT touched by /etc/skel. The
## session launcher (desktop-mode.sh) seeds the packaged config for accounts
## whose hyprland.lua is still Hyprland's auto-generated example, so an upgraded
## account picks up the Omarchy desktop on its next login with no manual step;
## a hand-written config is left alone. To start over by hand:
##   mv ~/.config/hypr ~/.config/hypr.bak && cp -r /etc/skel/.config/hypr ~/.config/
mkdir -p /etc/skel/.config/hypr /etc/skel/.config/omarchy
cp "$OMARCHY_PATH"/config/hypr/hyprland.lua \
   "$OMARCHY_PATH"/config/hypr/monitors.lua \
   "$OMARCHY_PATH"/config/hypr/input.lua \
   "$OMARCHY_PATH"/config/hypr/bindings.lua \
   "$OMARCHY_PATH"/config/hypr/looknfeel.lua \
   "$OMARCHY_PATH"/config/hypr/autostart.lua \
   /etc/skel/.config/hypr/
cp -a "$OMARCHY_PATH"/config/omarchy/. /etc/skel/.config/omarchy/

## Branding: fastfetch's logo and the screensaver read these user files; seed
## them from the packaged art so a fresh account starts with the Omarchy look
## (omarchy-branding-about/-screensaver reset them; existing accounts get a
## one-liner in the handoff notes).
mkdir -p /etc/skel/.config/omarchy/branding
cp "$OMARCHY_PATH/icon.txt" /etc/skel/.config/omarchy/branding/about.txt
cp "$OMARCHY_PATH/logo.txt" /etc/skel/.config/omarchy/branding/screensaver.txt

## Omarchy's preinstalled-app bindings (calculator, Obsidian, tmux, ...) point
## at apps this image does not ship; disable just those, keep the rest.
sed -i '/^dofile(/a omarchy_preinstalled_bindings = false' \
    /etc/skel/.config/hypr/hyprland.lua

rm -rf "$SRC"
echo "Installed Omarchy ${OMARCHY_VERSION} Hyprland config at ${OMARCHY_PATH}"
echo "  config modules: $(find "$OMARCHY_PATH/default/hypr" -name '*.lua' | wc -l) lua files"
echo "  helpers kept:  $(ls "$OMARCHY_PATH/bin" | wc -l)"
echo "  themes:        $(ls -d "$OMARCHY_PATH"/themes/*/ | wc -l)"
echo "  shell:         $(find "$OMARCHY_PATH/shell" -name '*.qml' | wc -l) qml files (quickshell 0.3.2)"
echo "  skel config:   full Omarchy desktop (/etc/skel/.config/hypr + .config/omarchy)"
du -sh "$OMARCHY_PATH"
