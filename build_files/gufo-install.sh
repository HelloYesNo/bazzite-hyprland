#!/bin/bash
# gufo: the open-source AI engine for AMD Strix Halo (local LLMs, embeddings,
# speech, image) from https://github.com/gufo-org/gufo.git
###
# Upstream ships Linux as a Debian package (and a container image); there is no
# Fedora RPM. The .deb payload is a plain file tree -- /usr/bin/gufo, the
# /usr/lib/gufo runtime (including the bundled XRT/NPU libraries) and
# /usr/share/gufo -- so this script extracts it into the image instead of
# repackaging it. Everything the gufo binary links against is in the Fedora 45
# repos and was verified to provide the exact sonames the binary needs
# (libamdhip64.so.7, librocblas.so.5, libhipblas.so.3, libhipblaslt.so.1,
# libicuuc/libicui18n.so.76, libopus.so.0, libwebp.so.7), all of which land in
# /usr/lib64 on the default loader path -- nothing has to be vendored.
set -ouex pipefail

GUFO_VERSION=${GUFO_VERSION:-0.43.0}
DEB="gufo_${GUFO_VERSION}-1_amd64.deb"
BASE="https://github.com/gufo-org/gufo/releases/download/v${GUFO_VERSION}"

### Runtime libraries
## The .deb's Debian control names AMD's ROCm 10.1 repo packages; the Fedora
## equivalents here are rocm-hip / rocblas / hipblas / hipblaslt. libicu76 is
## the compat package because Fedora 45's default ICU is newer than the 76
## soname gufo links.
## dnf5 fails on an explicitly requested package that is already installed
## (dev-tools.sh installs rocm-hip), so only missing ones are asked for.
missing=()
for pkg in binutils rocm-hip rocblas hipblas hipblaslt \
           libicu76 opus libwebp; do
    rpm -q "$pkg" >/dev/null 2>&1 || missing+=("$pkg")
done
if ((${#missing[@]})); then
    dnf5 install -y --setopt=install_weak_deps=False "${missing[@]}"
fi

## ffmpeg is only used by gufo's audio/video output paths, and it lives in
## RPM Fusion (enabled in Bazzite's base, absent on some builds) -- install it
## when the repos offer it, never fail the build over it.
if dnf5 -q repoquery ffmpeg 2>/dev/null | grep -q .; then
    dnf5 install -y --setopt=install_weak_deps=False ffmpeg
else
    echo "note: ffmpeg not available in enabled repos -- gufo runs fine for"
    echo "      text/embeddings; add RPM Fusion and install ffmpeg for"
    echo "      audio/video output."
fi

### Fetch and verify
WORK=/tmp/gufo-build
rm -rf "$WORK"
mkdir -p "$WORK/root"
cd "$WORK"
curl -fsSLO "$BASE/$DEB"
curl -fsSLO "$BASE/$DEB.sha256"
sha256sum -c "$DEB.sha256"

### Unpack
## `ar` (binutils) splits the .deb; the payload also carries
## /etc/ld.so.conf.d entries written for Debian's ROCm layout
## (/opt/rocm/core-10.1/lib). Fedora's ROCm libraries live in /usr/lib64, so
## those entries are not taken from the package -- only the bundled XRT
## directory needs a conf line, written below.
ar x "$DEB" debian-binary control.tar.xz data.tar.xz
tar xJf data.tar.xz -C "$WORK/root"

install -Dm0755 "$WORK/root/usr/bin/gufo" /usr/bin/gufo
cp -a "$WORK/root/usr/lib/gufo" /usr/lib/gufo
cp -a "$WORK/root/usr/share/gufo" /usr/share/gufo
rm -rf "$WORK"

### Loader path for the bundled XRT runtime (NPU execution)
cat > /etc/ld.so.conf.d/gufo.conf <<'EOF'
/usr/lib/gufo/xrt/lib
EOF

### Unlimited locked memory, per gufo's install docs: with memlock capped,
### GPU work can stall for seconds while the kernel compacts memory.
cat > /etc/security/limits.d/gufo.conf <<'EOF'
* soft memlock unlimited
* hard memlock unlimited
EOF

ldconfig

### Fail the build if anything did not resolve
bad=$(ldd /usr/bin/gufo | grep 'not found' || true)
xrt_bad=$(ldd /usr/lib/gufo/libgufo_npu_xrt.so | grep 'not found' || true)
if [[ -n $bad || -n $xrt_bad ]]; then
    echo '!! gufo has unresolved libraries:' >&2
    [[ -n $bad ]] && echo "  gufo: $bad" >&2
    [[ -n $xrt_bad ]] && echo "  xrt plugin: $xrt_bad" >&2
    exit 1
fi

/usr/bin/gufo --version || true

echo "gufo ${GUFO_VERSION} installed. Check the host with: gufo diagnose"
echo "Serve a model with: gufo serve --host 0.0.0.0 --port 8080 llm --model <path-or-id>"
echo "(Users need access to /dev/kfd, /dev/dri and /dev/accel/accel0 --"
echo " sudo usermod -aG video,render \$USER if gufo diagnose asks for it.)"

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