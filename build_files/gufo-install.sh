#!/bin/bash
# gufo: the open-source AI engine for AMD Strix Halo (local LLMs, embeddings,
# speech, image) from https://github.com/gufo-org/gufo.git
###
# Upstream ships Linux as a Debian package, but the deb is a dead end for
# extensions: its SDK profile bakes a Debian-layout toolchain (gcc 14.2.0 at
# /usr/bin/c++, ROCm 10.1 at /opt/rocm/core-10.1) that neither a Fedora host
# nor this image's Fedora build container can reproduce. Extension modules
# only load into a gufo whose identity (SDK surface + exact toolchain strings)
# matches theirs, so against the deb `gufo extension install` fails outside
# gufo's own build environment -- on the host and inside this build alike.
#
# This image therefore ships the flake-built release package with its SDK
# (<flake>#release-sdk at the pinned tag): gufo and every extension build then
# share one toolchain under /nix/store, and on the host a wheel user runs
#   nix develop github:gufo-org/gufo/v<GUFO_VERSION> -c gufo extension install <name>
# to build modules that load into /usr/bin/gufo. The nix store stays in the
# image (it is the runtime closure); nix runs through its daemon so unprivileged
# wheel users can evaluate and build without sudo.
set -ouex pipefail

GUFO_VERSION=${GUFO_VERSION:-0.43.0}
FLAKE="github:gufo-org/gufo/v${GUFO_VERSION}"
NIX_BIN=/nix/var/nix/profiles/default/bin/nix

### Nix (the build container runs as root, so /nix is writable here)
## Daemon mode, not --no-daemon: the installer creates the nixbld build users
## and the nix-daemon unit; host users reach it through the wheel grant below.
## Single-user mode would lock every non-root user out of the shipped store.
## In the build container there is no systemd, so the daemon does not run here;
## root operates the store directly and the unit is enabled for the deployed image.
if [[ ! -x $NIX_BIN ]]; then
    cd /tmp
    curl -fsSLO https://nixos.org/nix/install
    ## Multi-user mode is the supported root install. Plain `sh install` falls
    ## back to single-user, which refuses root and then dies on sudo/pam inside
    ## the container. The daemon cannot start here (no systemd), but the store,
    ## the nixbld build users, the profile and the unit symlinks all land, and
    ## root builds without the daemon anyway. /nix pre-created so even the
    ## single-user fallback finds it already in place instead of asking sudo.
    mkdir -m 0755 /nix
    sh install --daemon || sh install --no-daemon || [[ -x $NIX_BIN ]]
fi
mkdir -p /etc/nix
grep -q '^allowed-users' /etc/nix/nix.conf 2>/dev/null ||
    echo 'allowed-users = root @wheel' >> /etc/nix/nix.conf
## Only the multi-user install ships the unit; single-user fallback leaves no
## unit behind, so enable it when it is there and stay quiet when it is not.
if [[ -e /etc/systemd/system/nix-daemon.service ]]; then
    systemctl enable nix-daemon.service
fi

### Release package with the extension SDK
out=$($NIX_BIN build --print-out-paths "$FLAKE#release-sdk")
ln -sfn "$out/bin/gufo" /usr/bin/gufo
## nix on the default loader path so host users can run the sanctioned
## extension flow without sourcing profiles.
ln -sfn "$NIX_BIN" /usr/bin/nix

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

echo "gufo ${GUFO_VERSION} installed from ${FLAKE}#release-sdk."
echo "Check the host with: gufo diagnose"
echo "Serve a model with: gufo serve --host 0.0.0.0 --port 8080 llm --model <path-or-id>"
echo "(Users need access to /dev/kfd, /dev/dri and /dev/accel/accel0 --"
echo " sudo usermod -aG video,render \$USER if gufo diagnose asks for it.)"
echo "Source extensions build in gufo's own environment:"
echo "  nix develop ${FLAKE} -c gufo extension install <name>"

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