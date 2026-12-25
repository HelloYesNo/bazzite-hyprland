#!/bin/bash
# gufo: the open-source AI engine for AMD Strix Halo (local LLMs, embeddings,
# speech, image) from https://github.com/gufo-org/gufo.git
###
# Upstream ships Linux as a Debian package, but the deb is a dead end for
# extensions: its SDK profile bakes a Debian-layout toolchain (gcc 14.2.0 at
# /usr/bin/c++, ROCm 10.1 at /opt/rocm/core-10.1) that neither a Fedora host
# nor this image's Fedora build container can reproduce. Extension modules
# only load into a gufo whose identity (SDK surface + exact toolchain strings)
# matches theirs, so against the deb `gufo extension install` fails everywhere
# outside gufo's own build environment.
#
# The store therefore comes from the gufo-builder stage in the Containerfile:
# a nixos/nix image builds <flake>#release-sdk at the pinned tag, and this
# script wires the copied store into the image. gufo and every extension
# build then share one toolchain under /nix/store, and on the host a wheel
# user runs:
#   nix develop github:gufo-org/gufo/v<GUFO_VERSION> -c gufo extension install <name>
# The builder ships the store but not the daemon wiring (no systemd there),
# so the nixbld build users, the daemon config and the unit are set up here,
# statically.
set -ouex pipefail

## GUFO_INSTALL=0 (the deck branch default): the image ships without the
## local-LLM stack -- the Containerfile's builder stage emits empty markers
## instead of the nix closure, and there is nothing to wire up here. Exit
## cleanly so the build proceeds and bootc lint stays green.
if [[ ${GUFO_INSTALL:-1} != 1 ]]; then
    echo "gufo-install: skipped (GUFO_INSTALL=${GUFO_INSTALL:-1}) -- no local-LLM stack in this image."
    exit 0
fi

GUFO_VERSION=${GUFO_VERSION:-0.44.0}
NIX_BIN=/nix/var/nix/profiles/default/bin/nix

### Release package from the builder stage
GUFO_PATH=$(cat /gufo-path)
if [[ ! -x $GUFO_PATH/bin/gufo ]]; then
    echo "gufo build output missing from the builder stage: $GUFO_PATH" >&2
    exit 1
fi
ln -sfn "$GUFO_PATH/bin/gufo" /usr/bin/gufo
## nix on the default loader path so host users can run the sanctioned
## extension flow without sourcing profiles.
ln -sfn "$NIX_BIN" /usr/bin/nix

### Source checkout for extensions that verify GUFO_CHECKOUT
## Some extension modules check gufo's source tree for public headers (the
## SDK stand-in carries no include dirs), so ship the pinned tag's checkout
## and point GUFO_CHECKOUT at it for every login shell.
if [[ -d /gufo-src ]]; then
    mkdir -p /usr/share/gufo-src
    cp -a /gufo-src/. /usr/share/gufo-src/
    rm -rf /gufo-src
    cat > /etc/profile.d/gufo-checkout.sh <<'EOF'
# gufo source checkout: extension modules that verify GUFO_CHECKOUT
# (e.g. qwen4moe_flavors) read public headers from this tree.
export GUFO_CHECKOUT=/usr/share/gufo-src
EOF
    chmod 0644 /etc/profile.d/gufo-checkout.sh
fi

### Host-side daemon setup: builds for unprivileged users go through the
### daemon as the nixbld build users (same gid/uid range the upstream
### multi-user installer uses), so wheel users need no sudo.
if ! getent group nixbld >/dev/null; then
    groupadd -g 30000 nixbld
    for i in $(seq 1 32); do
        useradd -u $((30000 + i)) -g nixbld -d /var/empty -s /sbin/nologin \
            -c "Nix build user $i" "nixbld$i"
    done
fi
mkdir -p /etc/nix
cat > /etc/nix/nix.conf <<'EOF'
experimental-features = nix-command flakes
build-users-group = nixbld
allowed-users = root @wheel
extra-substituters = https://gufo.cachix.org
extra-trusted-public-keys = gufo.cachix.org-1:rfZe3n4lHINgyoACKzs5EthIZmBNvEyCCtufUpth0PE=
EOF
cat > /etc/systemd/system/nix-daemon.service <<'EOF'
[Unit]
Description=Nix build daemon
[Service]
ExecStart=/nix/var/nix/profiles/default/bin/nix-daemon
Restart=on-failure
[Install]
WantedBy=multi-user.target
EOF
systemctl enable nix-daemon.service

### Unlimited locked memory, per gufo's install docs: with memlock capped,
### GPU work can stall for seconds while the kernel compacts memory.
cat > /etc/security/limits.d/gufo.conf <<'EOF'
* soft memlock unlimited
* hard memlock unlimited
EOF

### Fail the build if anything did not resolve (the store rpath covers the
### runtime closure; nothing is vendored onto the loader path)
bad=$(ldd /usr/bin/gufo | grep 'not found' || true)
if [[ -n $bad ]]; then
    echo "gufo runtime unresolved:" >&2
    echo "$bad" >&2
    exit 1
fi

/usr/bin/gufo --version || true

echo "gufo ${GUFO_VERSION} installed from the builder stage (${GUFO_PATH})."
echo "Check the host with: gufo diagnose"
echo "Serve a model with: gufo serve --host 0.0.0.0 --port 8080 llm --model <path-or-id>"
echo "(Users need access to /dev/kfd, /dev/dri and /dev/accel/accel0 --"
echo " sudo usermod -aG video,render \$USER if gufo diagnose asks for it.)"
echo "Source extensions build in gufo's own environment:"
echo "  nix develop github:gufo-org/gufo/v${GUFO_VERSION} -c gufo extension install <name>"

### On-demand gufo server unit (shipped, deliberately NOT enabled)
## The Qwen4-35B-A3B server unit lands in /etc/skel so new accounts get it.
## It is not enabled: the model must not run in the background all the time.
## Start/stop it on demand:
##   systemctl --user start|stop gufo-serve-qwen4
## Existing accounts copy it once:
##   mkdir -p ~/.config/systemd/user
##   cp /etc/skel/.config/systemd/user/gufo-serve-qwen4.service ~/.config/systemd/user/
##   systemctl --user daemon-reload
## Paths assume the model tree at /run/media/system/SPACE/Models/gufo (this
## image's hardware layout); adjust -m/--dflash-model/--mmproj if it moves.
mkdir -p /etc/skel/.config/systemd/user
cat > /etc/skel/.config/systemd/user/gufo-serve-qwen4.service <<'EOF'
[Unit]
Description=gufo Qwen4-35B-A3B OpenAI-compatible LLM server (port 8766)
Documentation=https://github.com/gufo-org/gufo

[Service]
Type=simple
ExecStart=/usr/bin/gufo serve llm \
  -m /run/media/system/SPACE/Models/gufo/ISTA-DASLab-Qwen4-35B-A3B-GSQ-RCO-GGUF/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf \
  --served-model-name Qwen4-35B-A3B \
  --speculative dflash2 \
  --dflash-model /run/media/system/SPACE/Models/gufo/ISTA-DASLab-Qwen4-35B-A3B-GSQ-RCO-GGUF/Qwen4-35B-A3B-DFlash2-Q4_K_M.gguf \
  --mmproj /run/media/system/SPACE/Models/gufo/ISTA-DASLab-Qwen4-35B-A3B-GSQ-RCO-GGUF/mmproj-Qwen4-35B-A3B-BF16.gguf \
  --reasoning-budget 8192 \
  -p 8766 -c 128000
Restart=on-failure
RestartSec=5

[Install]
WantedBy=default.target
EOF
chmod 0644 /etc/skel/.config/systemd/user/gufo-serve-qwen4.service

### Second quant variant: IQ2_S (shipped, stopped; mutually exclusive)
## Same Qwen4-35B-A3B at 2.75 bpw: 11.88 GB on GPU (vs 14.03 GB for IQ3_XXS),
## 95.3% of the base model's task average -- a smaller GTT/RAM footprint for
## tight budgets or longer context headroom. The DFlash2 draft and the mmproj
## serve every build, so this unit reuses them. Only one gufo server may run
## at a time (port 8766 + shared GTT budget); swap with:
##   systemctl --user stop gufo-serve-qwen4 && systemctl --user start gufo-serve-qwen4-iq2s
## The bar's local-AI widget tracks both units; its toggle stops whichever is
## up and starts the IQ3_XXS default.
mkdir -p /etc/skel/.config/systemd/user
cat > /etc/skel/.config/systemd/user/gufo-serve-qwen4-iq2s.service <<'EOF'
[Unit]
Description=gufo Qwen4-35B-A3B IQ2_S OpenAI-compatible LLM server (port 8766)
Documentation=https://github.com/gufo-org/gufo
# Smaller GSQ-RCO build of the served Qwen4-35B-A3B: 2.75 bpw, 11.88 GB on GPU
# (vs 14.03 GB for IQ3_XXS), 95.3% of base-model task average. The DFlash2
# draft and the mmproj serve every build, so this unit reuses them.
# Only one gufo server may run at a time (port 8766 + shared GTT budget):
#   systemctl --user stop gufo-serve-qwen4 && systemctl --user start gufo-serve-qwen4-iq2s

[Service]
Type=simple
ExecStart=/usr/bin/gufo serve llm \
  -m /run/media/system/SPACE/Models/gufo/ISTA-DASLab-Qwen4-35B-A3B-GSQ-RCO-GGUF/Qwen4-35B-A3B-GSQ-RCO-IQ2_S-00001-of-00002.gguf \
  --served-model-name Qwen4-35B-A3B \
  --speculative dflash2 \
  --dflash-model /run/media/system/SPACE/Models/gufo/ISTA-DASLab-Qwen4-35B-A3B-GSQ-RCO-GGUF/Qwen4-35B-A3B-DFlash2-Q4_K_M.gguf \
  --mmproj /run/media/system/SPACE/Models/gufo/ISTA-DASLab-Qwen4-35B-A3B-GSQ-RCO-GGUF/mmproj-Qwen4-35B-A3B-BF16.gguf \
  --reasoning-budget 8192 \
  -p 8766 -c 128000
Restart=on-failure
RestartSec=5

[Install]
WantedBy=default.target
EOF
chmod 0644 /etc/skel/.config/systemd/user/gufo-serve-qwen4-iq2s.service