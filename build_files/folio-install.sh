#!/bin/bash
###
# Folio -- Omarchy's file manager, built from source.
#
# Folio (github.com/omacom/folio) is Omarchy's default file manager, but it has
# no Fedora package or flatpak (Arch-only, shipped via omarchy-pkgs), so the
# image previously stood in with Nautilus. Build it here from the upstream
# release so the file-manager keys open Folio, the way Omarchy intends.
#
# Folio is a self-contained C++/Qt Quick app: CMake globs src/, no submodules,
# no vendored deps. It targets Qt 6.10+ (it requests Qt6::GuiPrivate explicitly
# for Wayland xdg-foreign-v2 transient parents), and Fedora 45 provides Qt 6.12.
# Tests are off (-DBUILD_TESTING=OFF): the CMakeLists documents that a package
# builds Folio alone, without Qt Test.
#
# zlib: CMake's find_package(ZLIB) needs zlib.h + libz, which Fedora's
# zlib-ng-compat-devel provides; plain zlib-ng-devel only ships zlib-ng.h, so
# the compat package is the one to install.
#
# qt6-qtmultimedia / qt6-qtpdf are runtime-only: Folio's optional PDF and media
# preview viewers load those QML modules on demand; the build succeeds without
# them, but the previews would fail at runtime.
set -ouex pipefail

FOLIO_REF=${FOLIO_REF:-v0.8.7}

### Build deps; the runtime libs come along as their dependencies
dnf5 install -y --setopt=install_weak_deps=False \
    cmake ninja-build gcc-c++ git pkgconf-pkg-config \
    qt6-qtbase-devel qt6-qtbase-private-devel qt6-qtdeclarative-devel \
    glib2-devel fontconfig-devel wayland-devel zlib-ng-compat-devel

### Runtime QML modules for Folio's optional PDF/media preview viewers
dnf5 install -y --setopt=install_weak_deps=False \
    qt6-qtmultimedia qt6-qtpdf

### Build + install
WORK=/tmp/folio-build
rm -rf "$WORK"
git clone --depth 1 --branch "$FOLIO_REF" https://github.com/omacom/folio "$WORK"
cd "$WORK"
cmake -B build -G Ninja \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX=/usr \
    -DBUILD_TESTING=OFF
ninja -C build
ninja -C build install
rm -rf "$WORK"

### Sanity check: --help is handled before QGuiApplication, so it runs with no
### display server and proves the binary linked and started.
folio --help >/dev/null 2>&1