#!/bin/bash
#
# omarchy-bazzite.sh -- finish the Omarchy port for Bazzite.
#
# omarchy-install.sh (the step before this one) vendors Omarchy 4.6.0's config,
# themes, shell and the pruned helper tree, but its BFS seeds only scan the Lua
# / QML / JS / shell trees -- the JSONC menu is not a seed, so menu-only helpers
# get pruned, and the Arch package helpers (pacman, AUR, boot control) are dead
# weight on an ostree system. This step finishes the port:
#
#   1. Writes the Bazzite pkg bridges and override scripts over the Arch ones
#      (rpm-ostree/flatpak instead of pacman; staged layering with a reboot
#      note instead of live installs).
#   2. Installs the omarchy-local-ai engine (the models panel's backend): pure
#      Python, rootless-Podman model servers, digest-pinned catalog. The closure
#      whitelists the name because the engine is not a helper in the tarball.
#   3. Rewrites the vendored menu to its Bazzite dispositions (id-keyed: HIDE
#      deletes the entry, REWRITE splices action/when/disabled/checked).
#   4. Vendors the whole applications/ dir (webapp launchers route through the
#      shipped omarchy-launch-webapp), and drops the dead HEY/Zoom/Herdr
#      launchers (region lists + desktop files + icons).
#   5. Re-vendors every omarchy-* helper the FINAL menu (plus the explicit
#      seeds Panel.qml and the terminal bindings reach) transitively needs,
#      with an EXCLUDE list of Arch-only dead paths (boot control, factory
#      reset, passwordless login, AUR plumbing). Unresolved references fail
#      the build -- the menu never offers a broken helper.
#   6. Patches the two vendored scripts that still name pacman/docker:
#      omarchy-models (pkexec pacman -> pkg bridge) and
#      omarchy-install-docker-dbs (sudo docker run -> podman run; skipped
#      when the closure pruned it along with the hidden menu entries).
#   7. Patches the Quickshell menu guard batch off pacman onto rpm/flatpak
#      (boot-id-cached NAME snapshot + flatpak info for dotted names).
#   8. Bundles nodejs (AI CLI npm installers) and mise (dev-env installer),
#      sha256-pinned.
#   9. Re-runs the PATH symlink loop for everything new.
#   10. Menu root escalation: installs upstream's sudoers.d grants and the
#       tmpfiles boot-cleanup rule, relaxes the sudo script's libalpm hook
#       check, and enables hyprpolkitagent so pkexec calls get a dialog.
#   11. fastfetch: vendored config + alias override over Bazzite's, ostree
#       patches for the pacman-dependent version helpers, version file.
#   12. Plymouth: script plugin package, omarchy theme, plymouthd.conf.
#   13. Session seed: a one-shot-per-account user unit that seeds branding for
#       accounts predating the port, restages a placeholder-only theme state
#       onto the packaged wallpapers, seeds the default theme on accounts with
#       none; the theme switcher's epoch-mtime preview gate is patched off and
#       omarchy-update-available (the rpm-ostree probe for the bar widget) ships.
#   14. Validate: every bash helper parses (menu-token and reference
#       resolution, and the MenuModel.js check, run in the sections above).
#
# No Docker anywhere: podman is the container runtime, and the sudoless-docker
# menu entries are hidden by the rewrite.

set -euo pipefail

OMARCHY_PATH=/usr/share/omarchy
OMARCHY_VERSION=v4.6.0
OMARCHY_TARBALL_URL="https://github.com/basecamp/omarchy/archive/refs/tags/${OMARCHY_VERSION}.tar.gz"
BAZZITE_DIR=/tmp/omarchy-bazzite
MENU="$OMARCHY_PATH/default/omarchy/omarchy-menu.jsonc"
MISE_VERSION=v2026.12.7

[[ -d $OMARCHY_PATH/bin ]] || { echo "omarchy-install.sh must run first" >&2; exit 1; }
[[ -f $MENU ]] || { echo "menu not found at $MENU" >&2; exit 1; }
[[ -d $BAZZITE_DIR ]] || { echo "bind mount $BAZZITE_DIR missing" >&2; exit 1; }

WORK=$(mktemp -d /tmp/omarchy-bazzite-work.XXXXXX)
trap 'rm -rf "$WORK"' EXIT
SRC="$WORK/omarchy-src"
mkdir -p "$SRC"

### Fetch the upstream tarball (re-vendor + patch source)
## Same pinned digest the install step verified; a moved tag fails here too.
echo "=== fetching omarchy ${OMARCHY_VERSION} ==="
OMARCHY_SHA256=41ba6ae324763b6b2444b82bd7b8f7aac788721e8bbfbb6093d7a59c2dc77bbd
curl -fsL "$OMARCHY_TARBALL_URL" -o "$WORK/omarchy.tar.gz"
echo "${OMARCHY_SHA256}  ${WORK}/omarchy.tar.gz" | sha256sum -c -
tar -xzf "$WORK/omarchy.tar.gz" --strip-components=1 -C "$SRC"
[[ -d $SRC/bin ]] || { echo "tarball bin/ missing" >&2; exit 1; }

### 1. Bridges and overrides first, so the closure below sees the real refs
echo "=== writing pkg bridges + override scripts ==="
for f in "$BAZZITE_DIR"/omarchy-*; do
    name=$(basename "$f")
    install -m 755 "$f" "$OMARCHY_PATH/bin/$name"
done

### 2. The local-model engine (omarchy-local-ai) -- the models panel's backend
## Pure Python 3.11+ (the base ships 3.15), runs rootless Podman model servers
## from a digest-pinned catalog that ships with it. The vendored omarchy-models
## wrapper routes `omarchy models <cmd>` here; the closure whitelists the name
## because the engine is not a helper in the tarball's bin/. Install the tree
## where the Arch package would put it and symlink the entry script, so the
## wrapper, the agents panel and the engine's own catalog lookup all resolve.
echo "=== installing omarchy-local-ai engine ==="
OLA_VERSION=v0.25.0
OLA_SHA256=3f7511fe3805693083ab78c74b0ce516da86ad86be04c243535bd8c394acf3e6
curl -fsL "https://github.com/omacom/omarchy-local-ai/archive/refs/tags/${OLA_VERSION}.tar.gz" \
    -o "$WORK/ola.tar.gz"
echo "${OLA_SHA256}  ${WORK}/ola.tar.gz" | sha256sum -c -
mkdir -p /usr/share/omarchy-local-ai
tar -xzf "$WORK/ola.tar.gz" --strip-components=1 -C /usr/share/omarchy-local-ai
ln -sfn /usr/share/omarchy-local-ai/omarchy-local-ai /usr/bin/omarchy-local-ai
# The NetworkManager dispatcher hook (DGX Spark cable probe) is inert without
# an Infiniband port; install it where the Arch package would, if NM is present.
if [[ -d /etc/NetworkManager/dispatcher.d ]]; then
    install -m 755 /usr/share/omarchy-local-ai/system/90-omarchy-local-ai-link \
        /etc/NetworkManager/dispatcher.d/90-omarchy-local-ai-link
fi

### 3. Menu dispositions
echo "=== rewriting menu ==="
python3 "$BAZZITE_DIR/menu-rewrite.py" "$MENU"

### 4. applications/ (webapp launchers; omarchy-launch-webapp routes them)
echo "=== vendoring applications/ ==="
mkdir -p "$OMARCHY_PATH/applications"
cp -a "$SRC/applications/." "$OMARCHY_PATH/applications/"

## HEY/Zoom/Herdr have no install path on this image: no flatpak or rpm, and
## their desktop files' Exec targets (omarchy-webapp-handler-hey/-zoom,
## omarchy-launch-terminal-herdr) do not exist either. Drop them from the
## region launcher lists and delete the dead desktop files + icons. The menu
## never reaches them: the HEY CLI entries are gated off, and the Herdr desktop
## entry installs via its own official installer, not these files.
sed -i '/^Herdr$/d; /^HEY$/d; /^Zoom$/d' \
    "$OMARCHY_PATH"/default/regions/global/applications \
    "$OMARCHY_PATH"/default/regions/cn/applications
rm -f "$OMARCHY_PATH"/applications/Herdr.desktop \
      "$OMARCHY_PATH"/applications/HEY.desktop \
      "$OMARCHY_PATH"/applications/Zoom.desktop \
      "$OMARCHY_PATH"/applications/icons/HEY.png \
      "$OMARCHY_PATH"/applications/icons/Zoom.png

### 5. nodejs + npm for the AI CLI installers (they npm-install to ~/.local at runtime)
## Fedora splits npm out of the nodejs package: nodejs is just /usr/bin/node,
## and nodejs-npm owns /usr/bin/npm (tracking the default nodejs version).
echo "=== bundling nodejs + npm ==="
dnf5 install -y --setopt=install_weak_deps=False nodejs nodejs-npm
node --version
npm --version

### 6. Closure: re-vendor everything the final menu transitively reaches
echo "=== closure re-vendor ==="
python3 - "$SRC/bin" "$OMARCHY_PATH/bin" "$MENU" <<'PY'
import os, re, shutil, sys

tarball, deployed, menu = sys.argv[1], sys.argv[2], sys.argv[3]
TOKEN = re.compile(r"[A-Za-z0-9_.-]+")
have_tb = {f for f in os.listdir(tarball) if os.path.isfile(os.path.join(tarball, f))}
have_dep = {f for f in os.listdir(deployed) if os.path.isfile(os.path.join(deployed, f))}

# Arch-only dead paths: boot control, factory reset, passwordless login (Arch
# mkinitcpio/LUKS machinery that does not exist on ostree), AUR plumbing, and
# the install-time provisioning helpers. References to these are tolerated
# gaps -- the menu never reaches them after the rewrite.
EXCLUDE = {
    "omarchy-boot-backend", "omarchy-boot-switch", "omarchy-boot-notify",
    "omarchy-boot-rebuild", "omarchy-boot-sync", "omarchy-boot-secure",
    "omarchy-channel-set", "omarchy-channel-current",
    "omarchy-refresh-pacman", "omarchy-apply-pacman", "omarchy-dev-link",
    "omarchy-dev-unlink", "omarchy-system-factory-reset",
    "omarchy-system-factory-reset-finish", "omarchy-hibernation-setup",
    "omarchy-provision-owner", "omarchy-lifecycle-dispatch",
    "omarchy-update-restart", "omarchy-update-system-pkgs",
    "omarchy-update-aur-pkgs", "omarchy-update-boot",
    "omarchy-update-analyze-logs", "omarchy-update-orphan-pkgs",
    "omarchy-update-legacy-mac-check", "omarchy-update-keyring",
    "omarchy-update-apple-graphics", "omarchy-update-pkg-prune",
    "omarchy-update-dev",
    "omarchy-setup-security-secure-boot", "omarchy-setup-security-secure-boot-resume",
    "omarchy-setup-security-sudoless-docker", "omarchy-remove-security-sudoless-docker",
    "omarchy-remove-security-fingerprint", "omarchy-install-browser",
    "omarchy-pkg-aur-add", "omarchy-pkg-aur-install", "omarchy-install-npm-cli",
    "omarchy-emacs", "omarchy-webapp-handler", "omarchy-pkgs", "omarchy-local-ai",
}

def body(name):
    for d in (deployed, tarball):
        p = os.path.join(d, name)
        if os.path.isfile(p):
            return open(p, errors="ignore").read()
    return None

def refs(name):
    b = body(name)
    if b is None:
        return set()
    return {t for t in TOKEN.findall(b) if t in have_tb and t != name and t not in EXCLUDE}

menu_text = open(menu, errors="ignore").read()
menu_tokens = {t for t in TOKEN.findall(menu_text) if t.startswith("omarchy-")}
# Tokens that are desktop-file Exec patterns or prose, not helper names.
WHITELIST = {"omarchy-webapp-handler", "omarchy-emacs", "omarchy-pkgs", "omarchy-local-ai"}

# The menu is not a BFS seed upstream, so menu-only helpers were pruned; seed
# from the rewritten menu, plus Panel.qml's omarchy-models and the terminal
# bindings' omarchy-install-terminal.
seeds = (menu_tokens & have_tb) | {"omarchy-models", "omarchy-install-terminal"}
seeds = {s for s in seeds if s not in EXCLUDE}

reachable = set(seeds)
frontier = set(seeds)
while frontier:
    nxt = set()
    for name in frontier:
        for r in refs(name):
            if r not in reachable:
                reachable.add(r)
                nxt.add(r)
    frontier = nxt

to_vendor = sorted(n for n in reachable if n in have_tb and n not in have_dep)
for n in to_vendor:
    dest = os.path.join(deployed, n)
    shutil.copy2(os.path.join(tarball, n), dest)
    os.chmod(dest, 0o755)

resolvable = have_dep | set(to_vendor)
fail = 0

bad_menu = sorted(t for t in menu_tokens
                  if t in have_tb and t not in resolvable and t not in WHITELIST)
if bad_menu:
    print("UNRESOLVED menu tokens: " + ", ".join(bad_menu), file=sys.stderr)
    fail = 1

unresolved = {}
for name in sorted(reachable):
    bad = refs(name) - resolvable
    if bad:
        unresolved[name] = sorted(bad)
if unresolved:
    for n, bad in sorted(unresolved.items()):
        print(f"UNRESOLVED {n}: {', '.join(bad)}", file=sys.stderr)
    fail = 1

print(f"menu tokens={len(menu_tokens)} seeds={len(seeds)} "
      f"reachable={len(reachable)} vendored={len(to_vendor)}")
sys.exit(fail)
PY

### 7. Patch the vendored scripts that still name pacman / docker
echo "=== patching vendored scripts ==="
python3 - <<'PY'
import os
import sys

path = "/usr/share/omarchy/bin/omarchy-models"
body = open(path).read()
if "/usr/bin/pacman" in body:
    old_comment = """    # The agents panel starts a setup in the background, with no terminal to
    # ask for a password in, so polkit asks for it instead. The panel shows
    # the setup's row while this runs and reads the reason from the Error
    # line; pkexec's 126 is the password dialog dismissed, passed on as is."""
    new_comment = """    # The agents panel starts a setup in the background, with no terminal to
    # ask for it in. The panel shows the setup's row while this runs and reads
    # the reason from the Error line."""
    old_code = """      pkexec /usr/bin/pacman -S --noconfirm --needed -- "${packages[@]}"
      status=$?
      if (( status == 126 )); then
        echo "Error: Authentication was cancelled"
        exit 126
      elif (( status != 0 )) || omarchy-pkg-missing "${packages[@]}"; then
        echo "Error: Couldn't install ${packages[*]}"
        exit 1
      fi"""
    new_code = """      # Bazzite: layer through the pkg bridge (sudo or root). A staged install
      # is not queryable until the next reboot, so there is no post-install
      # verify here; the bridge prints what happened.
      omarchy-pkg-add "${packages[@]}" || {
        echo "Error: Couldn't install ${packages[*]}"
        exit 1
      }"""
    for old, new in ((old_comment, new_comment), (old_code, new_code)):
        if old not in body:
            sys.exit(f"omarchy-models: patch anchor not found:\n{old}")
        body = body.replace(old, new, 1)
    open(path, "w").write(body)
    print("omarchy-models: pkexec pacman -> pkg bridge")
else:
    print("omarchy-models: already patched, skipping")

# docker-dbs: podman is the runtime; the ports are all 127.0.0.1 above 1024,
# so the containers run rootless. The docker-dbs menu entries are hidden, so
# the closure prunes this helper and the patch is skipped when it's absent.
path = "/usr/share/omarchy/bin/omarchy-install-docker-dbs"
if not os.path.isfile(path):
    print("omarchy-install-docker-dbs: pruned with the hidden menu entries, skipping")
else:
    body = open(path).read()
    n = body.count("sudo docker run")
    if n == 0 and "podman run" not in body:
        sys.exit("omarchy-install-docker-dbs: no 'sudo docker run' lines found; upstream drifted")
    if n:
        body = body.replace("sudo docker run", "podman run")
        open(path, "w").write(body)
        print(f"omarchy-install-docker-dbs: {n} sudo docker run -> podman run")
    else:
        print("omarchy-install-docker-dbs: already patched, skipping")
    if "sudo docker" in body:
        sys.exit("omarchy-install-docker-dbs: stray sudo docker reference remains")
PY

### 8. Menu guard batch off pacman
echo "=== patching MenuModel.js guards ==="
python3 "$BAZZITE_DIR/menu-model-patch.py" \
    "$OMARCHY_PATH/shell/plugins/menu/MenuModel.js"
node --check "$OMARCHY_PATH/shell/plugins/menu/MenuModel.js"

### 9. mise for the dev-env installers (not in any repo; sha256-pinned release)
echo "=== bundling mise ==="
case "$(uname -m)" in
  x86_64)  MISE_ARCH=x64;   MISE_SHA256=a2d323c21b4e5386fe556aef130f2268620ad0a2fc4c7aff664e4275868a749f ;;
  aarch64) MISE_ARCH=arm64; MISE_SHA256=98442d0a565fbd25a8e1393e9a830c8f118215210713065668109bada9e507a4 ;;
  *) echo "unsupported arch for the mise bundle: $(uname -m)" >&2; exit 1 ;;
esac
curl -fsL "https://github.com/jdx/mise/releases/download/${MISE_VERSION}/mise-${MISE_VERSION}-linux-${MISE_ARCH}.tar.gz" \
    -o "$WORK/mise.tar.gz"
echo "${MISE_SHA256}  ${WORK}/mise.tar.gz" | sha256sum -c -
# Ship only the binary: the tarball's mise.d is a 403KB PGO artifact and the
# man page is dead weight here. The release binary is unstripped (~205MB).
tar -xzf "$WORK/mise.tar.gz" -C "$WORK" mise/bin/mise
if ! command -v strip >/dev/null 2>&1; then
    dnf5 install -y --setopt=install_weak_deps=False binutils
fi
strip "$WORK/mise/bin/mise"
install -m 755 "$WORK/mise/bin/mise" /usr/bin/mise
/usr/bin/mise --version

### Expose the vendored helpers on PATH (same idiom as omarchy-install.sh)
for f in "$OMARCHY_PATH"/bin/*; do
    name=$(basename "$f")
    dest=/usr/bin/$name
    if [[ -L $dest && $(readlink -f "$dest") == "$(readlink -f "$f")" ]]; then
        continue
    fi
    [[ -e $dest || -L $dest ]] && rm -f "$dest"
    ln -s "$f" "$dest"
done

### 10. Menu root escalation
## Menu root actions take two routes upstream: passwordless sudo grants for
## exact-argument commands (etc/sudoers.d) and polkit dialogs for the rest.
## Vendor both -- without them a menu click dead-ends on an unattended root
## action (sudo refuses without a tty, pkexec finds no agent to ask).
echo "=== installing sudoers grants + polkit agent ==="
mkdir -p /etc/sudoers.d /etc/tmpfiles.d
for f in "$SRC"/etc/sudoers.d/*; do
    install -m 0440 -o root -g root "$f" /etc/sudoers.d/
done
## Boot-time sweep of temporary grants: omarchy-sudo-passwordless's expiry
## timers do not survive a reboot, so early boot removes leftover grants. Its
## verify_boot_cleanup() demands this exact file.
install -m 0644 -o root -g root \
    "$SRC/etc/tmpfiles.d/omarchy-nopasswd-sudo.conf" \
    /etc/tmpfiles.d/omarchy-nopasswd-sudo.conf
## The includedir line is what makes sudo load sudoers.d at all; fail loudly
## if this image's sudo lacks it. visudo -c then parses /etc/sudoers and
## everything it includes -- i.e. the fragments just installed. A syntax error
## would break sudo for the whole system, so a failed check fails the build.
## (visudo ships with sudo, which is in the base image; no command -v guard --
## a missing visudo must fail here, not silently skip the validation.)
grep -qE 'includedir[[:space:]]+/etc/sudoers\.d' /etc/sudoers || {
    echo "!! /etc/sudoers has no includedir for /etc/sudoers.d -- grants would be dead" >&2
    exit 1
}
visudo -c >/dev/null || { echo "!! sudoers syntax check failed" >&2; exit 1; }
echo "sudoers: syntax ok"
## polkit: hyprpolkitagent is installed by hyprland-install.sh but nothing
## starts it; enable it into the graphical session so pkexec calls get a
## password dialog instead of failing unattended.
install -d /usr/lib/systemd/user/graphical-session.target.wants
ln -sfn /usr/lib/systemd/user/hyprpolkitagent.service \
    /usr/lib/systemd/user/graphical-session.target.wants/hyprpolkitagent.service
## Temporary grants gate on a libalpm hook that only exists on Arch. On ostree
## package changes go through rpm-ostree and only apply on reboot, where the
## tmpfiles rule above already sweeps stale grants -- skip the hook check when
## pacman is absent.
python3 - <<'PY'
import sys

path = "/usr/share/omarchy/bin/omarchy-sudo-passwordless"
body = open(path).read()
old = """  verify_root_path "$PACKAGE_HOOK" || return 1
  hook=$(/usr/bin/cat -- "$PACKAGE_HOOK") || return 1
  [[ $hook == '[Trigger]
Operation = Upgrade
Operation = Remove
Type = Package
Target = omarchy-settings
Target = omarchy-settings-dev

[Action]
Description = Revoking temporary Omarchy sudo grants before settings changes...
When = PreTransaction
Exec = /usr/bin/omarchy-sudo-passwordless __package-removing
AbortOnFail' ]]
}"""
new = """  # Bazzite/ostree: no pacman transaction can run, so there is no libalpm hook
  # to check. rpm-ostree changes only apply on reboot, where the tmpfiles rule
  # sweeps leftover grants; the boot-cleanup file checked above is the whole
  # guarantee here.
  if [[ -e /usr/bin/pacman ]]; then
    verify_root_path "$PACKAGE_HOOK" || return 1
    hook=$(/usr/bin/cat -- "$PACKAGE_HOOK") || return 1
    [[ $hook == '[Trigger]
Operation = Upgrade
Operation = Remove
Type = Package
Target = omarchy-settings
Target = omarchy-settings-dev

[Action]
Description = Revoking temporary Omarchy sudo grants before settings changes...
When = PreTransaction
Exec = /usr/bin/omarchy-sudo-passwordless __package-removing
AbortOnFail' ]]
  fi
}"""
## NB: the hook comparison's quoted content must stay at column 0 -- it is
## matched byte-for-byte against the hook file, and indenting it inside the
## if-block would silently break the comparison on Arch.
if old in body:
    open(path, "w").write(body.replace(old, new, 1))
    print("omarchy-sudo-passwordless: libalpm hook check gated on pacman")
elif "if [[ -e /usr/bin/pacman ]]; then" in body:
    print("omarchy-sudo-passwordless: already patched, skipping")
else:
    sys.exit("omarchy-sudo-passwordless: patch anchor not found")
PY

### 11. fastfetch: the Omarchy system-info look
## Upstream's config shells out to the omarchy-* helpers by bare name; the
## install step seeds the three it needs beyond the config closure. Bazzite
## aliases all three spellings (neofetch/neowofetch/fastfetch) to its own
## pinned config, so override all three for login shells (this file sorts
## after bazzite-neofetch.sh: b < o), and ship the config where fastfetch's
## system fallback finds it (/etc/fastfetch is listed by --list-config-paths).
echo "=== fastfetch config + helper patches ==="
install -D -m 0644 "$SRC/etc/fastfetch/config.jsonc" /etc/fastfetch/config.jsonc
## omarchy-version's pacman query cannot run here; the build writes the
## vendored version for it to print instead.
printf '%s\n' "${OMARCHY_VERSION#v}" > "$OMARCHY_PATH/version"
cat > /etc/profile.d/omarchy-fastfetch.sh <<'EOF'
# Omarchy's fastfetch config over Bazzite's aliases (this file sorts after
# bazzite-neofetch.sh, so these win in login shells). All three spellings get
# the Omarchy look with Bazzite's accent color, mirroring Bazzite's own file,
# which defines the same alias three times. The helper tree joins PATH: the
# config calls the omarchy-* helpers by bare name (the /usr/bin symlinks
# already cover them; this is belt-and-braces).
alias neofetch='/usr/bin/fastfetch --color $(/usr/libexec/bazzite-bling-fastfetch) -c /etc/fastfetch/config.jsonc'
alias neowofetch='/usr/bin/fastfetch --color $(/usr/libexec/bazzite-bling-fastfetch) -c /etc/fastfetch/config.jsonc'
alias fastfetch='/usr/bin/fastfetch --color $(/usr/libexec/bazzite-bling-fastfetch) -c /etc/fastfetch/config.jsonc'
export PATH="/usr/share/omarchy/bin:$PATH"
EOF
chmod 0644 /etc/profile.d/omarchy-fastfetch.sh
python3 - <<'PY'
import sys

def patch(path, old, new, marker):
    ## Marker FIRST: every `old` anchor below is a verbatim substring of its
    ## `new` (the patch re-emits the anchor inside the new block), so an
    ## old-first check would re-apply on a re-run instead of skipping. The
    ## marker appears only in `new`, never in the pristine upstream file.
    body = open(path).read()
    if marker in body:
        print(f"{path.rsplit('/', 1)[-1]}: already patched, skipping")
    elif old in body:
        open(path, "w").write(body.replace(old, new, 1))
        print(f"{path.rsplit('/', 1)[-1]}: patched")
    else:
        sys.exit(f"{path}: patch anchor not found")

# omarchy-version: packaged installs read the version from pacman.
patch(
    "/usr/share/omarchy/bin/omarchy-version",
    """# The edge channel installs omarchy-dev instead of omarchy, so check both.
for package in omarchy-dev omarchy; do""",
    """# Bazzite/ostree: no pacman package query; the build writes the vendored
# version into $OMARCHY_PATH/version instead.
if [[ ! -e /usr/bin/pacman ]]; then
  [[ -s $omarchy_path/version ]] || exit 1
  cat "$omarchy_path/version"
  exit 0
fi

# The edge channel installs omarchy-dev instead of omarchy, so check both.
for package in omarchy-dev omarchy; do""",
    "OMARCHY_PATH/version",
)

# omarchy-version-channel: reads the Arch mirrorlist; this image tracks stable.
patch(
    "/usr/share/omarchy/bin/omarchy-version-channel",
    """# Arch Linux ARM's mirrors are the same hosts with an arm- prefix.""",
    """# Bazzite/ostree: there is no pacman mirrorlist; this image tracks stable.
if [[ ! -e /usr/bin/pacman ]]; then
  echo stable
  exit 0
fi

# Arch Linux ARM's mirrors are the same hosts with an arm- prefix.""",
    "no pacman mirrorlist",
)

# omarchy-version-pkgs: reads /var/log/pacman.log; on ostree report the booted
# deployment's timestamp -- the last time the running system actually changed.
patch(
    "/usr/share/omarchy/bin/omarchy-version-pkgs",
    r"""upgraded=$(grep upgraded /var/log/pacman.log | tail -1 | sed -E 's/\[([^]]+)\].*/\1/')""",
    """if [[ ! -e /usr/bin/pacman ]]; then
  # rpm-ostree timestamps are epoch seconds. deployments[0] is the newest,
  # which may be a staged update not yet rebooted into, so select the booted
  # deployment explicitly.
  upgraded=$(rpm-ostree status --json | jq -r '.deployments[] | select(.booted) | .timestamp' | head -1) || upgraded=""
  [[ -n $upgraded && $upgraded != null ]] || exit 1
  upgraded=$(date -d "@$upgraded" +"%Y-%m-%d %H:%M:%S")
else
  upgraded=$(grep upgraded /var/log/pacman.log | tail -1 | sed -E 's/\\[([^]]+)\\].*/\\1/')
fi""",
    "select(.booted)",
)
PY

### 12. Plymouth: the Omarchy boot splash
## The omarchy theme is a script theme: it needs plymouth's script plugin
## (/usr/lib64/plymouth/script.so), which ships in its own package. dracut's
## plymouth-populate-initrd bundles the configured theme and the plugin module
## into the initrd and fails outright if the module is missing, so the package
## goes in before the theme lands. rpm-ostree only regenerates the initrd on
## kernel changes and the kernel is unchanged here, so the handoff notes carry
## the one-time `sudo dracut -f` that makes the splash appear.
echo "=== installing Plymouth omarchy theme ==="
dnf5 install -y --setopt=install_weak_deps=False plymouth-plugin-script
mkdir -p /usr/share/plymouth/themes/omarchy
cp -a "$SRC"/default/plymouth/. /usr/share/plymouth/themes/omarchy/
## Theme selection. /etc is the deployment's etc subvolume, so this lands with
## the new deployment. Do NOT run plymouth-set-default-theme in the build.
install -D -m 0644 "$SRC/etc/plymouth/plymouthd.conf" /etc/plymouth/plymouthd.conf

### 13. Session seed: branding, theme state, update probe
## Accounts that predate the port miss the skel-seeded branding (fastfetch
## falls back to its Fedora logo), and the old stripped image left a theme
## state whose staged backgrounds hold only the placeholder omarchy-theme-bg-
## generate drew back when the themes had no wallpapers. The theme switcher's
## preview cache is worse: its fast-signature gate keys on directory mtimes,
## which ostree pins to the epoch, so on an upgraded account the previews
## never rebuild and the theme picker opens empty forever.
##
## A one-shot-per-account systemd user unit (wired into graphical-session.target
## like hyprpolkitagent, gated by a marker so the work happens once) repairs
## all of it on the next login:
##   - branding: seed about.txt / screensaver.txt from the packaged art when
##     absent, never clobbering a copy the user edited;
##   - theme: seed the default theme headless when none is set, otherwise
##     restage the current theme headless when its staged backgrounds hold
##     only the placeholder while the packaged theme ships real wallpapers.
##     Headless skips shell IPC and the app retints; choose_theme_background
##     lands on the first real wallpaper because the placeholder is not in the
##     staged list (re-selecting the same theme does not cycle);
##   - the switcher gate is patched below, so previews rebuild on every run.
##
## The shell resolves the background link once, at startup, so a repair landing
## after that read would otherwise not take effect until the next login.
## The script ends with `omarchy-shell -q background refresh`, which makes a
## running shell re-read the link in the same login; -q keeps it a no-op when
## the shell is not up yet, and the shell then reads the repaired link when it
## starts.
##
## omarchy-update-available: the bar's SystemUpdate widget shows its icon on
## exit 0. rpm-ostree's upgrade --check exits 0 when an upgrade is available
## and 77 when the deployment is unchanged -- the Bazzite stand-in for Arch's
## pacman check.
echo "=== installing session seed ==="
cat > /usr/libexec/omarchy-bazzite-seed.sh <<'SEED'
#!/bin/bash
## One-shot-per-account repair of the Bazzite port's user state, run by
## omarchy-bazzite-seed.service on every graphical login. The marker makes
## the work happen once per account; see omarchy-bazzite.sh section 13 for
## what each step fixes. Best effort: a failed step is retried at the next
## login because the marker is only written when everything succeeded.

export OMARCHY_PATH=/usr/share/omarchy
export PATH="/usr/share/omarchy/bin:/usr/local/bin:/usr/bin:/bin"

STATE_DIR="$HOME/.local/state/omarchy"
MARKER="$STATE_DIR/bazzite-seed"

[[ -e $MARKER ]] && exit 0
mkdir -p "$STATE_DIR"
rc=0

## Branding: fastfetch reads ~/.config/omarchy/branding/about.txt and the
## screensaver reads screensaver.txt. Skel seeds only new accounts; seed the
## packaged art for existing ones.
branding="$HOME/.config/omarchy/branding"
install -d "$branding" || rc=1
[[ -e $branding/about.txt ]] || cp "$OMARCHY_PATH/icon.txt" "$branding/about.txt" || rc=1
[[ -e $branding/screensaver.txt ]] || cp "$OMARCHY_PATH/logo.txt" "$branding/screensaver.txt" || rc=1

## Theme state. Upstream seeds it on first boot (install/user/theme.sh), which
## the Arch-only installer runs and this port does not; without it a new
## account has no theme at all and an upgraded account keeps the placeholder.
mkdir -p "$HOME/.config/omarchy/themes"
theme=$(cat "$STATE_DIR/current/theme.name" 2>/dev/null || true)
if [[ -z $theme ]]; then
    OMARCHY_THEME_HEADLESS=1 omarchy-theme-set "$(omarchy-theme-default)" || rc=1
else
    staged="$STATE_DIR/current/theme/backgrounds"
    packaged="$OMARCHY_PATH/themes/$theme/backgrounds"
    real_staged=""
    while IFS= read -r -d '' f; do
        [[ ${f##*/} == omarchy.png ]] || { real_staged=$f; break; }
    done < <(find "$staged" -maxdepth 1 -type f -print0 2>/dev/null)
    if [[ -z $real_staged && -d $packaged ]]; then
        OMARCHY_THEME_HEADLESS=1 omarchy-theme-set "$theme" || rc=1
    fi
fi

(( rc == 0 )) && touch "$MARKER"

## Let a running shell re-read the background link so the repair shows in this
## login even when the shell resolved the link before the seed finished. -q
## makes it a no-op when the shell is not up yet; it then reads the repaired
## link when it starts. Never holds up the login.
if (( rc == 0 )); then
    timeout 2 omarchy-shell -q background refresh >/dev/null 2>&1 || true
fi
exit 0
SEED
chmod 0755 /usr/libexec/omarchy-bazzite-seed.sh

cat > /usr/lib/systemd/user/omarchy-bazzite-seed.service <<'UNIT'
[Unit]
Description=Seed Omarchy branding and theme state (Bazzite port)

[Service]
Type=oneshot
ExecStart=/usr/libexec/omarchy-bazzite-seed.sh

[Install]
WantedBy=graphical-session.target
UNIT
install -d /usr/lib/systemd/user/graphical-session.target.wants
ln -sfn /usr/lib/systemd/user/omarchy-bazzite-seed.service \
    /usr/lib/systemd/user/graphical-session.target.wants/omarchy-bazzite-seed.service

cat > "$OMARCHY_PATH/bin/omarchy-update-available" <<'UPDATE'
#!/bin/bash

# Bazzite bridge: system updates are rpm-ostree (staged, rebooted into on
# request). The bar's update widget shows its icon on exit 0; upgrade --check
# exits 0 when an upgrade is available and 77 when the deployment is unchanged.
exec rpm-ostree upgrade --check --quiet
UPDATE
chmod 0755 "$OMARCHY_PATH/bin/omarchy-update-available"
ln -sfn "$OMARCHY_PATH/bin/omarchy-update-available" /usr/bin/omarchy-update-available

## Theme switcher: drop the epoch-mtime preview gate. ostree pins every
## packaged file's mtime to the epoch, so the signature the gate compares is
## identical across image updates and previews -- rebuilt only when the cache
## is missing -- stay stale on upgraded accounts. Rebuilding is a handful of
## symlinks, so run it every time instead.
python3 - <<'PY'
import sys

path = "/usr/share/omarchy/bin/omarchy-theme-switcher"
body = open(path).read()
marker = "Bazzite/ostree: every packaged file's mtime is the epoch"
old = """if [[ ! -f $fast_signature_file ]] || ! cmp -s "$fast_signature_file" <(printf '%s' "$fast_signature"); then"""
new = """## Bazzite/ostree: every packaged file's mtime is the epoch, so the mtime
## signature above is byte-identical across image updates and the previews
## would never be rebuilt -- on an account upgraded onto this image the theme
## picker stays empty. Rebuild the previews on every run instead; it is only
## a handful of symlinks.
if true; then"""
if marker in body:
    print("omarchy-theme-switcher: already patched, skipping")
elif old in body:
    open(path, "w").write(body.replace(old, new, 1))
    print("omarchy-theme-switcher: preview gate -> rebuild every run")
else:
    sys.exit("omarchy-theme-switcher: patch anchor not found")
PY

### 14. Validate: every bash helper parses
echo "=== validating helpers ==="
fail=0
for f in "$OMARCHY_PATH"/bin/* /usr/libexec/omarchy-bazzite-seed.sh; do
    [[ -f $f ]] || continue
    head -1 "$f" | grep -q 'bash' || continue
    bash -n "$f" || { echo "SYNTAX ERROR: $f" >&2; fail=1; }
done
[[ $fail -eq 0 ]] || exit 1

echo "=== omarchy-bazzite: done ==="
