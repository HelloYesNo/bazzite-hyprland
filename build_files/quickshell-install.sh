#!/bin/bash
###
# Quickshell 0.3.2, built from source -- the Omarchy shell's engine.
#
# Fedora 45 packages quickshell 0.2.1, but Omarchy 4.x's shell targets 0.3.x:
# its migrations moved to the packaged 0.3.1+ build and rely on 0.3's
# synchronous instance kill on restart, and the shell tree uses 0.3-era APIs
# (IpcHandler, Quickshell.Services.*, Quickshell.Bluetooth). No newer package
# exists in the Fedora repos or the hypr COPRs, so build upstream v0.3.2 here.
#
# Everything it needs is in the Fedora repos except cpptrace (crash handler),
# which Omarchy disables at runtime anyway (QS_DISABLE_CRASH_HANDLER in
# omarchy-launch-shell), so CRASH_HANDLER is compiled out instead of vendored.
#
# mesa is versionlocked by Bazzite, so mesa-libgbm-devel cannot match the
# installed mesa version and dnf refuses it. quickshell's dmabuf buffer module
# needs its pkg-config metadata (gbm + egl), but the package only ships
# headers/.so symlinks/pkg-config -- the runtime libgbm.so is already present
# via mesa-libgbm -- so it lands --nodeps. Verified in a throwaway container.
set -ouex pipefail

QUICKSHELL_VERSION=${QUICKSHELL_VERSION:-v0.3.2}

### Build deps; the runtime libs come along as their dependencies
dnf5 install -y --setopt=install_weak_deps=False \
    cmake ninja-build gcc-c++ git pkgconf-pkg-config \
    qt6-qtbase-devel qt6-qtbase-private-devel qt6-qtdeclarative-devel \
    qt6-qtsvg-devel qt6-qtwayland-devel qt6-qtshadertools qt6-qtshadertools-devel \
    cli11-devel \
    wayland-devel wayland-protocols-devel libdrm-devel glib2-devel \
    pipewire-devel jemalloc-devel pam-devel polkit-devel \
    libglvnd-devel vulkan-headers

### mesa-libgbm-devel under the versionlock (headers/pkg-config only)
cd /tmp
dnf5 download mesa-libgbm-devel
rpm -ivh --nodeps mesa-libgbm-devel-*.rpm
rm -f mesa-libgbm-devel-*.rpm

### Build + install
## The GitHub mirror tracks upstream releases; git.outfoxxed.me (the origin)
## was unreachable from this network at build time.
WORK=/tmp/quickshell-build
rm -rf "$WORK"
git clone --depth 1 --branch "$QUICKSHELL_VERSION" \
    https://github.com/quickshell-mirror/quickshell "$WORK"
cd "$WORK"
cmake -B build -G Ninja \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX=/usr \
    -DUSE_JEMALLOC=ON \
    -DCRASH_HANDLER=OFF
ninja -C build
ninja -C build install
rm -rf "$WORK"

quickshell --version