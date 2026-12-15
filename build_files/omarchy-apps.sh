#!/bin/bash
###
# Omarchy's companion apps, built from source.
#
# Omarchy ships its own small apps only through omarchy-pkgs (Arch PKGBUILDs);
# there are no Fedora packages or flatpaks for them, so the vendored Omarchy
# config ends up pointing at binaries that do not exist on this image. Each one
# is built here from the upstream release so the existing keybindings, window
# rules and menu entries actually resolve.
#
#   omacut    C++/Qt Quick video trimmer   (CMake)
#   omaview   C++/Qt Quick picture viewer  (CMake; also needs wayland-protocols)
#   omawrite  C++/Qt Quick markdown editor (CMake)
#   omacalc   C++/Qt Quick calculator      (CMake; SUPER + SHIFT + Q / XF86Calculator)
#   plain     C++/Qt Quick config-file editor (CMake; Omarchy's default editor,
#             what SUPER + SHIFT + N launches)
#   omarchy-screensaver  Rust Wayland screensaver (cargo)
#   omarchy-task-manager CMake + Rust task manager (release tarball)
#
# The Qt apps use the same CMake/Qt toolchain Folio uses (folio-install.sh), so
# the build deps mirror that script plus qt6-qtmultimedia for the media apps.
#
# omafeed (RSS reader) is deliberately NOT built: its v0.3.1 source archive is
# unavailable upstream, and it drags in webkitgtk-6.0 + gtk4 -- heavy for a
# non-core app, against this image's no-bloat goal.
#
# rust/cargo here are the native Fedora RPMs. dev-tools.sh installs rustup later
# for the Windows cross-build; the two coexist (rustup ships only rustup-init,
# no cargo shim), and these builds use the native cargo. task-manager's
# rust-toolchain.toml pins 1.98.1, but that pin is only honoured by rustup --
# native cargo ignores it and builds with Fedora's 1.100 (the crate is edition
# 2021, so it is fine).
set -ouex pipefail

### Pinned sources. Each SHA is the commit its tagged release pointed at when
### this file was written (omacut v0.8.4, omaview v0.1.2, omawrite v0.7.9,
### omacalc v0.4.2, plain v0.4.2, omarchy-screensaver v1.3.1 -- an annotated
### tag, so this is its peeled commit). The git fetches go by commit, not tag:
### a moved tag or a rewritten history fails the build instead of silently
### changing what ships. task-manager is a release tarball, pinned by digest.
OMACUT_SHA=${OMACUT_SHA:-d222d31079f3dc28052739dc248fc044237b6880}
OMAVIEW_SHA=${OMAVIEW_SHA:-4cd158ea43a6e63ae37d69fdc286fda03c5e7902}
OMAWRITE_SHA=${OMAWRITE_SHA:-7c794f283dbbc938677c073493b050d52c4284ca}
OMACALC_SHA=${OMACALC_SHA:-e43fd0ac47d17a8fccd005754d7c9423a2cad9a8}
PLAIN_SHA=${PLAIN_SHA:-7ad163e1d9832b903ed9a7267265b42674951d6a}
OMASCREENSAVER_SHA=${OMASCREENSAVER_SHA:-b3026b63999908bf424eae62194aa95df5e4d24c}
OMATASKMANAGER_REF=${OMATASKMANAGER_REF:-v0.1.1}
OMATASKMANAGER_SHA256=${OMATASKMANAGER_SHA256:-172fcf67770d3a67783907d5451c8e5f2fb38992d4ee2ea8a397a59d15b4b1c0}

### Build deps
## Qt: base (Core/Gui/Network/Concurrent/Widgets/PrintSupport/DBus/Test),
## base-private (GuiPrivate, used by omaview/omawrite), declarative
## (Qml/Quick/QuickControls2), multimedia (omacut/omaview). wayland-devel ships
## wayland-scanner, which omaview needs to scan protocols at build time.
dnf5 install -y --setopt=install_weak_deps=False \
    cmake ninja-build gcc-c++ git pkgconf-pkg-config \
    qt6-qtbase-devel qt6-qtbase-private-devel qt6-qtdeclarative-devel \
    qt6-qtmultimedia-devel \
    wayland-devel wayland-protocols-devel \
    rust cargo

### Runtime libs/plugins the apps load at run time
## qt6-qtmultimedia: omacut/omaview playback; qt6-qtimageformats: extra image
## codecs for omaview; qt6-qtsvg: omaview SVG; ffmpeg: omacut trim backend;
## zbar: zbarimg, the QR decoder omarchy-capture-qr shells out to;
## desktop-file-utils + hicolor-icon-theme: menu/icon registration.
dnf5 install -y --setopt=install_weak_deps=False \
    qt6-qtmultimedia qt6-qtimageformats qt6-qtsvg \
    ffmpeg zbar hicolor-icon-theme desktop-file-utils

WORK=/tmp/omarchy-apps
rm -rf "$WORK"
mkdir -p "$WORK"

### Rust builds: give cargo a CARGO_HOME it can actually create.
## cargo 1.100's package-cache lock dies with EEXIST against the default
## /root/.cargo in this build environment -- "failed to acquire package cache
## lock" -> "failed to create directory `/root/.cargo`" -> "File exists" --
## which is what killed the 2026-12-13 builds at the screensaver step. Point
## cargo at a fresh dir under the build's tmpfs instead: it does not
## pre-exist, so cargo creates it cleanly, and it is torn down with $WORK.
## The screensaver cargo build and task-manager's cmake-driven cargo both
## inherit it.
export CARGO_HOME="$WORK/cargo-home"

### ---- Qt Quick apps (CMake) ----------------------------------------------
## Build only the main target: each upstream CMakeLists also declares test
## executables (they need Qt6::Test), which we skip -- configure still sees the
## Test component (qt6-qtbase-devel provides it) but the tests are not compiled
## or installed. asset_dir is where each repo keeps its icon/desktop files.
## build_qt_app <name> <commit-sha> <asset_dir> [extra_license_relpath]
## asset_dir is where the repo keeps its icon/desktop; extra_license_relpath is
## an optional second licence file to ship (omawrite bundles an OFL font).
build_qt_app() {
    local name=$1 sha=$2 asset_dir=$3 extra_license=${4:-}
    git init -q "$WORK/$name"
    git -C "$WORK/$name" remote add origin "https://github.com/omacom/$name"
    git -C "$WORK/$name" fetch -q --depth 1 origin "$sha"
    git -C "$WORK/$name" checkout -q FETCH_HEAD
    cmake -S "$WORK/$name" -B "$WORK/$name/build" -DCMAKE_BUILD_TYPE=Release >/dev/null
    cmake --build "$WORK/$name/build" --target "$name" -j"$(nproc)"
    install -Dm755 "$WORK/$name/build/$name" "/usr/bin/$name"
    install -Dm644 "$WORK/$name/$asset_dir/$name.svg" \
        "/usr/share/icons/hicolor/scalable/apps/$name.svg"
    install -Dm644 "$WORK/$name/$asset_dir/$name.desktop" \
        "/usr/share/applications/$name.desktop"
    install -Dm644 "$WORK/$name/LICENSE" \
        "/usr/share/licenses/$name/LICENSE"
    if [ -n "$extra_license" ] && [ -f "$WORK/$name/$extra_license" ]; then
        install -Dm644 "$WORK/$name/$extra_license" \
            "/usr/share/licenses/$name/$(basename "$extra_license")"
    fi
    rm -rf "$WORK/$name"
}

## omacut, omawrite and plain keep their icon/desktop under pkgbuild/; omaview
## under share/.
build_qt_app omacut   "$OMACUT_SHA"   pkgbuild
build_qt_app omaview  "$OMAVIEW_SHA"  share
build_qt_app omawrite "$OMAWRITE_SHA" pkgbuild fonts/OFL.txt
build_qt_app omacalc  "$OMACALC_SHA"  pkgbuild fonts/OFL.txt
build_qt_app plain    "$PLAIN_SHA"    pkgbuild

### ---- omarchy-screensaver (Rust) -----------------------------------------
## omarchy-launch-screensaver (vendored in the Omarchy config) execs
## /usr/lib/omarchy-screensaver/omarchy-screensaver, so install the cargo binary
## there. Edition 2024 needs rustc >= 1.85; Fedora ships 1.100.
git init -q "$WORK/screensaver"
git -C "$WORK/screensaver" remote add origin https://github.com/omacom/omarchy-screensaver
git -C "$WORK/screensaver" fetch -q --depth 1 origin "$OMASCREENSAVER_SHA"
git -C "$WORK/screensaver" checkout -q FETCH_HEAD
cd "$WORK/screensaver"
export CARGO_TARGET_DIR="$WORK/screensaver/target"
cargo build --release --locked
install -Dm755 "$WORK/screensaver/target/release/omarchy-launch-screensaver" \
    /usr/lib/omarchy-screensaver/omarchy-screensaver
install -Dm644 "$WORK/screensaver/LICENSE" \
    /usr/share/licenses/omarchy-screensaver/LICENSE
rm -rf "$WORK/screensaver"

### ---- omarchy-task-manager (CMake + Rust) --------------------------------
## Source ships as a GitHub release tarball (not a git-tag archive). The release
## tag carries the leading v (v0.1.1) but the tarball filename and the extracted
## directory drop it (omarchy-task-manager-0.1.1), so strip it for those. cmake
## drives cargo for the Rust core and qt_add_executable for the Qt UI;
## cmake --install lays down the binary, a systemd user unit, icon and desktop.
TM_VER=${OMATASKMANAGER_REF#v}
curl -sL --fail \
    "https://github.com/tcballard/omarchy-task-manager/releases/download/$OMATASKMANAGER_REF/omarchy-task-manager-$TM_VER.tar.gz" \
    -o "$WORK/task-manager.tar.gz"
echo "${OMATASKMANAGER_SHA256}  $WORK/task-manager.tar.gz" | sha256sum -c -
tar xzf "$WORK/task-manager.tar.gz" -C "$WORK"
cd "$WORK/omarchy-task-manager-$TM_VER"
cmake -S . -B build -G Ninja \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX=/usr >/dev/null
cmake --build build -j"$(nproc)"
DESTDIR= cmake --install build
rm -rf "$WORK"

### Register desktop entries / icon cache (matches the Arch .install hooks)
command -v update-desktop-database >/dev/null 2>&1 && update-desktop-database -q || true
command -v gtk-update-icon-cache   >/dev/null 2>&1 && gtk-update-icon-cache -q -t -f /usr/share/icons/hicolor || true

### Sanity: each binary must exist and be executable
for bin in /usr/bin/omacut /usr/bin/omaview /usr/bin/omawrite /usr/bin/omacalc /usr/bin/plain \
           /usr/lib/omarchy-screensaver/omarchy-screensaver \
           /usr/bin/omarchy-task-manager; do
    test -x "$bin" || { echo "!! missing $bin"; exit 1; }
done
echo '=== Omarchy apps installed ==='
ls -la /usr/bin/omacut /usr/bin/omaview /usr/bin/omawrite /usr/bin/omacalc /usr/bin/plain \
       /usr/bin/omarchy-task-manager \
       /usr/lib/omarchy-screensaver/omarchy-screensaver 2>/dev/null