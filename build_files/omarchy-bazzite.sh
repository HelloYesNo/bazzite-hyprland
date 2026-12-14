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
#      shipped omarchy-launch-webapp).
#   5. Re-vendors every omarchy-* helper the FINAL menu (plus the explicit
#      seeds Panel.qml and the terminal bindings reach) transitively needs,
#      with an EXCLUDE list of Arch-only dead paths (boot control, factory
#      reset, passwordless login, AUR plumbing). Unresolved references fail
#      the build -- the menu never offers a broken helper.
#   6. Patches the two vendored scripts that still name pacman/docker:
#      omarchy-models (pkexec pacman -> pkg bridge) and
#      omarchy-install-docker-dbs (sudo docker run -> podman run).
#   7. Patches the Quickshell menu guard batch off pacman onto rpm/flatpak
#      (boot-id-cached NAME snapshot + flatpak info for dotted names).
#   8. Bundles nodejs (AI CLI npm installers) and mise (dev-env installer),
#      sha256-pinned.
#   9. Re-runs the PATH symlink loop for everything new, then validates:
#      every menu token resolves, every reachable helper's references resolve,
#      every bash helper parses, MenuModel.js passes node --check.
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
echo "=== fetching omarchy ${OMARCHY_VERSION} ==="
curl -fsL "$OMARCHY_TARBALL_URL" | tar -xz --strip-components=1 -C "$SRC"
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
# so the containers run rootless. The sudoless-docker menu entries are hidden.
path = "/usr/share/omarchy/bin/omarchy-install-docker-dbs"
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

### Validate: every bash helper parses
echo "=== validating helpers ==="
fail=0
for f in "$OMARCHY_PATH"/bin/*; do
    [[ -f $f ]] || continue
    head -1 "$f" | grep -q 'bash' || continue
    bash -n "$f" || { echo "SYNTAX ERROR: $f" >&2; fail=1; }
done
[[ $fail -eq 0 ]] || exit 1

echo "=== omarchy-bazzite: done ==="
