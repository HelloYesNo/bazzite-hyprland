# Allow build scripts to be referenced without being copied into the final image
### gufo builder: nix store closure for the release package + extension SDK.
### The image ships this store instead of the deb, so gufo and every source
### extension build share one toolchain (see gufo-install.sh).
### GUFO_INSTALL=1 (default) builds the local-LLM stack; 0 ships the image
### without it -- no nix store, no gufo, none of the desktop-extras AI tooling.
### The deck branch flips this default to 0 (see its Containerfile header).
ARG GUFO_VERSION=0.44.0
ARG GUFO_INSTALL=1
FROM docker.io/nixos/nix@sha256:0d27df6117ca4a3d8cf24ff931746dcaa0f3a3f1da7daab07e5599df34b30a6a AS gufo-builder
ARG GUFO_VERSION
ARG GUFO_INSTALL
## The nixos/nix image ships with nix-command/flakes off; the flags re-enable
## them for this build only. --accept-flake-config trusts the flake's cachix
## substituter, without which the whole ROCm closure builds from source.
### GUFO_INSTALL!=1: emit empty markers so the final stage's COPYs resolve;
### gufo-install.sh exits immediately and nothing nix-shaped lands in the image.
RUN if [ "$GUFO_INSTALL" != 1 ]; then \
        mkdir -p /nix /gufo-src && : > /gufo-path; \
    else \
        nix build --extra-experimental-features "nix-command flakes" \
         --accept-flake-config \
         --print-out-paths "github:gufo-org/gufo/v${GUFO_VERSION}#release-sdk" > /gufo-path; \
    fi
## Source checkout at the same pinned tag: some extension modules verify
## GUFO_CHECKOUT against a real tree (qwen4moe_flavors checks public headers;
## the SDK stand-in carries no include dirs). gufo-install.sh ships it.
RUN if [ "$GUFO_INSTALL" = 1 ]; then \
        nix shell --extra-experimental-features "nix-command flakes" nixpkgs#git -c git clone --depth 1 --branch "v${GUFO_VERSION}" \
            https://github.com/gufo-org/gufo /gufo-src \
            && rm -rf /gufo-src/.git; \
    fi

FROM scratch AS ctx
COPY build_files /

# Base Image
FROM ghcr.io/ublue-os/bazzite-deck-gnome:stable
ARG GUFO_VERSION
ARG GUFO_INSTALL
# Clean Hyprland image: Bazzite deck base + the Hyprland/Omarchy desktop stack,
# Omarchy's Hyprland config (keybindings, themes, helpers), Rust/C++/ROCm
# toolchains and gufo for local LLMs. Boots into Desktop Mode (Hyprland).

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
## The deck-gnome base ships GNOME as its desktop; this image's desktop is
## Hyprland. Removing the GNOME stack also frees org.freedesktop.secrets from
## gnome-keyring so oo7-daemon (the image's secret service) starts cleanly.
## Verified in a throwaway container: Game Mode (gamescope) sessions, SDDM,
## steamosctl and the Hyprland stack all survive the removal.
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

### Make Hyprland the default Desktop Mode session (not GNOME)
## Bazzite's own machinery defaults non-kinoite bases to gnome.desktop, both in
## the SDDM autologin file and when switching from Game Mode to Desktop Mode.
## This overrides all of that, so Desktop Mode is Hyprland everywhere.
RUN --mount=type=bind,from=ctx,source=/desktop-mode.sh,target=/tmp/desktop-mode.sh \
    bash /tmp/desktop-mode.sh

### Keep Game Mode launchable when switching from Desktop Mode
## Omarchy's Hyprland autostart pushes the desktop session's WAYLAND_DISPLAY
## into the systemd user manager, and SDDM starts the Game Mode session as a
## user service that inherits it -- gamescope then exits trying to reconnect to
## the dead socket, and gamescope-session-plus's crash recovery bounces the
## switch straight back to Hyprland. See build_files/gamemode-session-fix.sh
## for the full mechanism and the patch it applies to the session script.
RUN --mount=type=bind,from=ctx,source=/gamemode-session-fix.sh,target=/tmp/gamemode-session-fix.sh \
    bash /tmp/gamemode-session-fix.sh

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

### Desktop extras: bar widgets (local-AI model store, btop-style resources),
### gufo-store / llm-hold / gufo-models tooling, agents-status timer units,
### Bazzite keybinding fixes.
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

### Vulkan debugging + ROCm HIP toolchain
## Optional workload support: GTA6 recomp GPU debugging, Unsloth/ROCm on gfx1151.
RUN --mount=type=bind,from=ctx,source=/dev-tools.sh,target=/tmp/dev-tools.sh \
    --mount=type=cache,dst=/var/cache \
    bash /tmp/dev-tools.sh

### gufo: local LLM engine for AMD Strix Halo (github.com/gufo-org/gufo)
## Built from the pinned nix flake (release package + extension SDK); the nix
## store in the image is its runtime closure and its extension toolchain, so
## source extensions install on the host through nix develop without sudo.
## GUFO_INSTALL=0 (the deck branch default): the builder stage emits empty
## markers, this RUN exits immediately -- no gufo, no nix, nothing AI-shaped
## in /usr or /etc/skel.
COPY --from=gufo-builder /nix /nix
COPY --from=gufo-builder /gufo-path /gufo-path
COPY --from=gufo-builder /gufo-src /gufo-src
RUN --mount=type=bind,from=ctx,source=/gufo-install.sh,target=/tmp/gufo-install.sh \
    --mount=type=cache,dst=/var/cache \
    bash /tmp/gufo-install.sh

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
