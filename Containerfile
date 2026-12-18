# Allow build scripts to be referenced without being copied into the final image
FROM scratch AS ctx
COPY build_files /

# Base Image
## Bazzite's GNOME + NVIDIA base. The GTX 1050 Ti is a Pascal GPU (GP107), and
# Pascal has no GSP -- the open NVIDIA kernel module (the nvidia-open flavor)
# requires GSP firmware and simply refuses to bind it, which is why the
# bazzite-deck-nvidia / -nvidia-open bases left nvidia-smi dead on this laptop.
# Pascal/Maxwell/Volta are supported only by the proprietary driver, which
# Bazzite ships as the nvidia-lts flavor (the 580.x branch, the last one
# supporting pre-Turing GPUs) on the bazzite-nvidia / bazzite-gnome-nvidia tags.
# The GNOME variant is used so remove-gnome.sh strips the desktop stack down to
# Hyprland, matching the main branch's deck-gnome layout. Trade-off: this base
# is not a deck image, so it carries no SDDM / bazzite-autologin / steamosctl /
# gamescope session -- login is GDM (see desktop-mode.sh) and Game Mode is not
# available.
FROM ghcr.io/ublue-os/bazzite-gnome-nvidia:stable
# Clean Hyprland image: Bazzite GNOME NVIDIA base (nvidia-lts, proprietary
# Pascal driver) + the Hyprland/Omarchy desktop stack, Omarchy's Hyprland config
# (keybindings, themes, helpers), and the Rust/C++/Vulkan dev toolchains. Boots
# into Hyprland via GDM autologin. The AMD-only local-LLM layer (gufo engine +
# ROCm HIP toolchain + the gufo-store model tooling) is dropped on this branch:
# it targets an NVIDIA GPU, where gufo/ROCm cannot run.

## Other possible base images include:
# FROM ghcr.io/ublue-os/bazzite:latest
# FROM ghcr.io/ublue-os/bluefin-nvidia:stable
#
# ... and so on, here are more base images
# Universal Blue Images: https://github.com/orgs/ublue-os/packages
# Fedora base image: quay.io/fedora/fedora-bootc:41
# CentOS base images: quay.io/centos-bootc/centos-bootc:stream10

### [IM]MUTABLE /opt
## Some bootable images, like Fedora, have /opt symlinked to /var/opt, in order to
## make it mutable/writable for users. However, some packages write files to this directory,
## thus its contents might be wiped out when bootc deploys an image, making it troublesome for
## some packages. Eg, google-chrome, docker-desktop.
##
## Uncomment the following line if one desires to make /opt immutable and be able to be used
## by the package manager.

# RUN rm /opt && mkdir /opt

### MODIFICATIONS
## make modifications desired in your image and install packages by modifying the build.sh script
## the following RUN directive does all the things required to run "build.sh" as recommended.

RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    --mount=type=cache,dst=/var/cache \
    --mount=type=cache,dst=/var/log \
    --mount=type=tmpfs,dst=/tmp \
    /ctx/build.sh

### Hyprland desktop stack
## From COPRs (kambiz/hyprland-stack for hyprland 0.57.2 with Lua support,
## pm4rcin/Hyprland for the portal and the hypr tools, che/nerd-fonts). The
## COPRs are enabled and disabled again inside the script, so the final image
## keeps only the packages, not the repos.
RUN --mount=type=bind,from=ctx,source=/hyprland-install.sh,target=/tmp/hyprland-install.sh \
    --mount=type=cache,dst=/var/cache \
    --mount=type=tmpfs,dst=/tmp \
    bash /tmp/hyprland-install.sh

### Remove the GNOME desktop
## This base (bazzite-gnome-nvidia) is a silverblue/GNOME image, so the GNOME
## desktop stack ships in it; this image's desktop is Hyprland. Removing the
## GNOME stack also frees org.freedesktop.secrets from gnome-keyring so
## oo7-daemon (the image's secret service) starts cleanly. GDM is the display
## manager here and must survive the removal -- remove-gnome.sh guards it.
## The removal is guarded (absent packages are skipped).
RUN --mount=type=bind,from=ctx,source=/remove-gnome.sh,target=/tmp/remove-gnome.sh \
    --mount=type=cache,dst=/var/cache \
    --mount=type=tmpfs,dst=/tmp \
    bash /tmp/remove-gnome.sh

### Quickshell 0.3.2 -- the Omarchy shell's engine
## Fedora packages only quickshell 0.2.1; Omarchy 4.x's shell targets 0.3.x.
## Built from upstream v0.3.2 in build_files/quickshell-install.sh. Runs after
## remove-gnome.sh so the Qt runtime it links against installs cleanly.
RUN --mount=type=bind,from=ctx,source=/quickshell-install.sh,target=/tmp/quickshell-install.sh \
    --mount=type=cache,dst=/var/cache \
    --mount=type=tmpfs,dst=/tmp \
    bash /tmp/quickshell-install.sh

### Folio -- Omarchy's file manager, built from source
## Folio (github.com/omacom/folio) is Omarchy's default file manager but has no
## Fedora package or flatpak (Arch-only via omarchy-pkgs), so the image stood in
## with Nautilus. Build it from the upstream release so the file-manager keys
## open Folio. See build_files/folio-install.sh for the deps and the zlib-ng
## compat detail. Runs standalone; desktop-extras.sh rebinds the keys to it.
RUN --mount=type=bind,from=ctx,source=/folio-install.sh,target=/tmp/folio-install.sh \
    --mount=type=cache,dst=/var/cache \
    --mount=type=tmpfs,dst=/tmp \
    bash /tmp/folio-install.sh

### Omarchy's companion apps, built from source
## omacut / omaview / omawrite / omarchy-screensaver / omarchy-task-manager ship
## only as Arch PKGBUILDs (omarchy-pkgs), with no Fedora package or flatpak, so
## the vendored Omarchy config's bindings, window rules and menu entries point at
## binaries that do not exist. build_files/omarchy-apps.sh builds each from
## upstream so those references resolve. omafeed is skipped (broken upstream
## archive + heavy webkitgtk). Runs standalone; the config already references the
## apps, so no keybinding rebind is needed here.
RUN --mount=type=bind,from=ctx,source=/omarchy-apps.sh,target=/tmp/omarchy-apps.sh \
    --mount=type=cache,dst=/var/cache \
    --mount=type=tmpfs,dst=/tmp \
    bash /tmp/omarchy-apps.sh

### Make Hyprland the login session (GDM autologin)
## The nvidia-lts base is not a deck image: no SDDM, no bazzite-autologin, no
## steamosctl. The display manager is GDM. This installs the Hyprland session
## entry and a boot-time oneshot that autologs the first user into Hyprland, so
## the laptop lands on the Omarchy desktop instead of a bare GDM prompt.
RUN --mount=type=bind,from=ctx,source=/desktop-mode.sh,target=/tmp/desktop-mode.sh \
    bash /tmp/desktop-mode.sh

### Game Mode is not available on this base
## The nvidia-lts base carries no gamescope session (that machinery is deck-only),
## so the old gamemode-session-fix patch has nothing to patch and is dropped. The
## "Back to Gaming Mode" menu row stays hidden behind its steamosctl guard in
## back-to-gaming-mode.sh.

### Omarchy 4.x Hyprland config + Quickshell shell
## Installs Omarchy's Lua Hyprland config, its themes, the Quickshell shell
## tree, the menu definition, and the helper scripts the desktop reaches --
## not Omarchy's applications or Arch-only install flow. See the header of
## build_files/omarchy-install.sh for exactly what is and is not vendored.
RUN --mount=type=bind,from=ctx,source=/omarchy-install.sh,target=/tmp/omarchy-install.sh \
    --mount=type=cache,dst=/var/cache \
    --mount=type=tmpfs,dst=/tmp \
    bash /tmp/omarchy-install.sh

### Theme wallpapers + Omarchy icon font
## Omarchy's tarball ships theme colours but not wallpapers -- those ship as the
## separate omarchy-themes-backgrounds package, and omarchy-install.sh strips the
## (empty) backgrounds. Vendor the stills into every theme's backgrounds/ and
## register the omarchy icon font (the bar's Omarchy mark + bg-generate fallback).
## Without this, switching themes shows no wallpaper. See
## build_files/omarchy-theme-assets.sh.
RUN --mount=type=bind,from=ctx,source=/omarchy-theme-assets.sh,target=/tmp/omarchy-theme-assets.sh \
    --mount=type=tmpfs,dst=/tmp \
    bash /tmp/omarchy-theme-assets.sh

### Omarchy on Bazzite: pkg bridges, menu dispositions, guard patch, re-vendor
## Finishes the Omarchy port: replaces the Arch package helpers with rpm-ostree/
## flatpak bridges, rewrites the menu (hide Arch-only entries, point actions at
## the bridges), re-vendors every helper the final menu reaches (the install
## step's BFS seeds don't see menu-only helpers), patches the Quickshell menu
## guards off pacman, and bundles nodejs + mise for the AI CLI and dev-env
## installers. Docker stays out: podman is the runtime. See
## build_files/omarchy-bazzite.sh for the full list.
RUN --mount=type=bind,from=ctx,source=/omarchy-bazzite.sh,target=/tmp/omarchy-bazzite.sh \
    --mount=type=bind,from=ctx,source=/omarchy-bazzite,target=/tmp/omarchy-bazzite \
    --mount=type=cache,dst=/var/cache \
    --mount=type=tmpfs,dst=/tmp \
    bash /tmp/omarchy-bazzite.sh

### Desktop extras: btop-style resources bar widget, omarchy-screenshot helper +
### capture-menu wiring, bar edge-to-edge margin, QML tooling, and Bazzite
### keybinding fixes. (The local-AI model tooling -- gufo-store / llm-hold /
### gufo-models, the local-ai bar widget, agents-status timer units and the
### agents-panel run-settings editor -- is removed on this NVIDIA branch.)
## Runs after omarchy-install.sh, which creates the skel config this patches.
RUN --mount=type=bind,from=ctx,source=/desktop-extras.sh,target=/tmp/desktop-extras.sh \
    --mount=type=bind,from=ctx,source=/desktop-extras,target=/tmp/desktop-extras \
    bash /tmp/desktop-extras.sh

### ujust: opt-in installs for the TUIs Omarchy binds keys to (cliamp, herdr)
## The ublue justfile imports /usr/share/ublue-os/just/60-custom.just through
## its optional-import slot (line 18), so dropping the file there is enough --
## no base-justfile patching. Checksum-pinned release binaries land in
## ~/.local/bin; nothing is installed unless a recipe is run.
RUN --mount=type=bind,from=ctx,source=/60-custom.just,target=/tmp/60-custom.just \
    install -Dm644 /tmp/60-custom.just /usr/share/ublue-os/just/60-custom.just

RUN --mount=type=bind,from=ctx,source=/back-to-gaming-mode.sh,target=/tmp/back-to-gaming-mode.sh \
    bash /tmp/back-to-gaming-mode.sh

RUN --mount=type=bind,from=ctx,source=/omarchy-terminal.sh,target=/tmp/omarchy-terminal.sh \
    --mount=type=cache,dst=/var/cache \
    bash /tmp/omarchy-terminal.sh

### Vulkan debugging + dev toolchains
## Optional workload support: GTA6 recomp GPU debugging and the Rust/C++
## cross-build toolchain. The ROCm HIP block that used to live in dev-tools.sh
## is removed on this NVIDIA branch (see build_files/dev-tools.sh).
RUN --mount=type=bind,from=ctx,source=/dev-tools.sh,target=/tmp/dev-tools.sh \
    --mount=type=cache,dst=/var/cache \
    bash /tmp/dev-tools.sh

### Clean dnf state out of /var
## Every package step runs with --mount=type=cache,dst=/var/cache, so dnf5 leaves
## repo metadata, its log, and ldconfig's aux-cache behind in /var. bootc's
## var-tmpfiles lint check flags exactly that (content in /var with no tmpfiles
## rule), and it would re-warn on every future build. Strip it, then let
## ldconfig regenerate an aux-cache the tmpfiles rules own.
RUN --mount=type=tmpfs,dst=/tmp \
    rm -rf /var/cache/libdnf5 /var/cache/dnf /var/cache/ldconfig/aux-cache \
           /var/lib/dnf /var/log/dnf5.log /var/log/dnf.log \
           /var/log/dnf.librepo.log /var/log/hawkey.log \
    && mkdir -p /var/cache/ldconfig \
    && ldconfig

### LINTING
## Verify final image and contents are correct.
RUN bootc container lint
