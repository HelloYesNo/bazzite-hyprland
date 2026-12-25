# Extra tooling for two workloads on this box: the Mandy/Leonida GTA6 recomp
# (Vulkan debugging) and Unsloth / ROCm local AI on Strix Halo (gfx1151).
###
# Nothing here is required to boot Hyprland; `ujust omarchy-rice` and the
# compositor work without it. Sizes are the ones measured on Bazzite
# 45.20261205: Vulkan group ~29 MiB download, ROCm group ~406 MiB download.
set -ouex pipefail

### Vulkan / graphics debugging (GTA6 recomp)
## The recomp is D3D12 through windows-rs, so the *build* needs no Vulkan at
## all -- the cross-build only needs clang-cl/lld-link and the msvc target,
## which live in the mamba env and xwin sysroot outside the image. What Vulkan
## does provide is the layer stack the runtime is actually exercised through
## (d3d12 -> vkd3d-proton -> Vulkan), which is what the dropped-dispatch and
## frozen-animation bugs need to be diagnosed.
dnf5 install -y --setopt=install_weak_deps=False \
    vulkan-validation-layers \
    vulkan-headers vulkan-loader-devel \
    spirv-tools glslang \
    renderdoc apitrace vkBasalt \
    clinfo

### PengVIn: running the recomp title natively (patched Mesa/RADV + Ray Regeneration)
## PengVIn builds its patched RADV driver and the AMD Ray Regeneration bridge on
## this machine, and its setup check answers an immutable host with "install
## first" when a dependency is missing. Beyond what the groups above and the
## Omarchy build steps already ship (libxcb-devel, wayland-devel, cargo, flex,
## bison), three were verified missing on the 2026-12-24 image build:
##   - libxshmfence-devel + libXrandr-devel: Fedora keeps the xshmfence >= 1.1
##     and xrandr >= 1.3 pkg-config modules in the -devel packages, so the Mesa
##     build cannot find them with the runtime libraries alone.
##   - patch: RR's build runs `patch -p1` on dxil-spirv (its rdna4.patch).
dnf5 install -y --setopt=install_weak_deps=False \
    libxshmfence-devel libXrandr-devel patch

### ROCm / local AI (Strix Halo, gfx1151)
## The image already ships rocm-runtime, rocm-comgr, rocm-opencl and
## amd-smi/rocm-smi. What is missing is the HIP toolchain that torch-ROCm and
## the Unsloth kernels expect, plus a compiler stack for wheels with no
## prebuilt for gfx1151.
dnf5 install -y --setopt=install_weak_deps=False \
    rocminfo rocm-hip hipcc rocm-llvm \
    rocm-bandwidth-test \
    python3-devel cmake ninja-build ccache

### Rust toolchain for the Mandy/Leonida GTA6 recomp
## The workspace pins channel 1.98.1 with target x86_64-pc-windows-msvc
## (d3d12/rust-toolchain.toml), and it cross-builds a Windows PE from Linux
## with clang-cl + lld-link against an xwin sysroot.
##
## Fedora 45 packages BOTH halves of that:
##   rustup            1.29.3  -- only rustup can install a foreign target std;
##                               the `rust`/`cargo` RPMs ship no windows-msvc
##                               files at all, so dnf's cargo cannot build
##                               leonida.exe no matter how many -j you give it.
##   clang + lld       23.1.6  -- provide /usr/bin/clang-cl and /usr/bin/lld-link,
##                               replacing the mamba env at
##                               /run/media/system/SPACE/tools/mamba/envs/win.
## The xwin SDK (headers/libs) is still needed on disk; it is not in the image.
dnf5 install -y --setopt=install_weak_deps=False \
    rustup clang lld llvm-devel \
    gcc gcc-c++ make pkgconf-pkg-config \
    openssl-devel

## Fedora's rustup package installs only /usr/bin/rustup-init, not /usr/bin/rustup.
## They are the same binary -- upstream's distribution ships rustup as a symlink
## to rustup-init, and it behaves as `rustup` when invoked under that name --
## so without this every `rustup ...` command reports "not found" even though
## the package is installed.
ln -sf rustup-init /usr/bin/rustup

## Record what landed, so the build log shows the toolchain resolved.
echo '=== Rust cross-build toolchain ==='
for c in rustup cargo rustc clang clang-cl lld-link ld.lld; do
    printf '  %-10s %s\n' "$c" "$(command -v "$c" 2>/dev/null || echo '(via rustup, per-user)')"
done
rustup --version 2>&1 | head -1 || true
rpm -q rustup clang lld 2>/dev/null || true

## The pinned toolchain itself is installed per-user, not baked into the image:
## it is ~1 GB, pinned to 1.98.1, and belongs with the rest of the recomp setup.
## Run once as your user (matches d3d12/rust-toolchain.toml exactly):
##   rustup toolchain install 1.98.1 --target x86_64-pc-windows-msvc \
##          --component rustfmt clippy
## Then /run/media/system/SPACE/GTA\ Recomp/build-leonida.sh works without the
## mamba env on PATH. Each cargo job still takes 1-2 GB of RAM: keep JOBS low.

## torch/unsloth themselves are wheels, not RPMs, and must match ROCm 7.2:
##   uv pip install --torch-backend=rocm7.2 unsloth
## The python3-devel here is for building sparse/attention extensions when no
## gfx1151 wheel exists (HSA_OVERRIDE_GFX_VERSION is NOT needed: gfx1151 is
## natively in ROCm 7.2).
echo "Installed Vulkan debugging + ROCm HIP toolchain"

### Reverse engineering + Windows binary tooling (decomp/recomp projects)
###
### For projects like the Mandy/Leonida GTA6 recomp: the work is reading,
### debugging and rebuilding Windows PE binaries, so the image gets the RE/
### disassembly set, Wine to actually run leonida.exe (run-mandy.sh launches it
### under Wine), and the LLVM PE tooling. Wine is not in the Bazzite base; the
### rest come from Fedora 45 (verified on this host's repos: radare2 5.9.8,
### gdb 18.1, binwalk 3.1.0, wine 11.23).
###
### dnf5 fails on an explicitly requested package that is already installed,
### so the list is filtered against rpm -q first.
missing=()
for pkg in wine radare2 gdb binwalk elfutils strace ltrace patchelf \
           llvm clang-tools-extra; do
    rpm -q "$pkg" >/dev/null 2>&1 || missing+=("$pkg")
done
if ((${#missing[@]})); then
    dnf5 install -y --setopt=install_weak_deps=False "${missing[@]}"
fi
## llvm provides llvm-objdump/llvm-readobj/llvm-nm (the practical PE inspectors;
## binutils' objdump reads PE too but LLVM's output is what the d3d12/vkd3d
## diagnostics expect). clang-tools-extra adds clangd/clang-format/clang-tidy
## for reading and editing the C++ side of recomp projects.

### xwin: the CLI that downloads/repacks the MSVC CRT + Windows SDK sysroot
## used for the clang-cl /winsysroot cross-build (Jake-Shadle/xwin, prebuilt
## static musl binary from its releases). The sysroot itself is NOT baked into
## the image (~630 MB and lives on disk with the rest of the recomp setup);
## this makes it regenerable or refreshable anywhere, e.g.:
##   xwin splat --accept-license --use-winsysroot-style --output <dir>
## (strace, installed above, is what `xwin minimize` needs to trace a build.)
XWIN_VERSION=${XWIN_VERSION:-0.10.0}
XWIN_TARBALL="xwin-${XWIN_VERSION}-x86_64-unknown-linux-musl"
WORK=/tmp/xwin-build
rm -rf "$WORK"
mkdir -p "$WORK"
cd "$WORK"
curl -fsSLO "https://github.com/Jake-Shadle/xwin/releases/download/${XWIN_VERSION}/${XWIN_TARBALL}.tar.gz"
curl -fsSLO "https://github.com/Jake-Shadle/xwin/releases/download/${XWIN_VERSION}/${XWIN_TARBALL}.tar.gz.sha256"
## The .sha256 release asset is a bare hash with no filename, so compare directly.
want=$(tr -d '[:space:]' < "${XWIN_TARBALL}.tar.gz.sha256")
got=$(sha256sum "${XWIN_TARBALL}.tar.gz" | cut -d' ' -f1)
[[ $want == "$got" ]] || { echo "!! xwin tarball checksum mismatch" >&2; exit 1; }
tar xzf "${XWIN_TARBALL}.tar.gz" -C "$WORK" --strip-components=1
install -m0755 "$WORK/xwin" /usr/bin/xwin
rm -rf "$WORK"

xwin --version
echo "Installed decomp/recomp tooling: wine, radare2, gdb, binwalk, xwin, llvm-objdump"
