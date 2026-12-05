# Extra tooling for two workloads on this box: the Mandy/Leonida GTA6 recomp
# (Vulkan debugging) and Unsloth / ROCm local AI on Strix Halo (gfx1151).
###
# Nothing here is required to boot Hyprland; `ujust omarchy-rice` and the
# compositor work without it. Sizes are the ones measured on Bazzite
# 45.20261205: Vulkan group ~29 MiB download, ROCm group ~406 MiB download.
set -ouex pipefail

### Vulkan / graphics debugging ([[0mGTA6 recomp[[0m)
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

### ROCm / local AI ([[0mStrix Halo, gfx1151[[0m)
## The image already ships rocm-runtime, rocm-comgr, rocm-opencl and
## amd-smi/rocm-smi. What is missing is the HIP toolchain that torch-ROCm and
## the Unsloth kernels expect, plus a compiler stack for wheels with no
## prebuilt for gfx1151.
dnf5 install -y --setopt=install_weak_deps=False \
    rocminfo rocm-hip hipcc rocm-llvm \
    rocm-bandwidth-test \
    python3-devel cmake ninja-build ccache

### Notes printed at build time so the image log records them
## torch/unsloth themselves are wheels, not RPMs, and must match ROCm 7.2:
##   uv pip install --torch-backend=rocm7.2 unsloth
## The python3-devel here is for building sparse/attention extensions when no
## gfx1151 wheel exists (HSA_OVERRIDE_GFX_VERSION is NOT needed: gfx1151 is
## natively in ROCm 7.2).
echo "Installed Vulkan debugging + ROCm HIP toolchain"
