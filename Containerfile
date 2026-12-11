# Allow build scripts to be referenced without being copied into the final image
FROM scratch AS ctx
COPY build_files /

# Base Image
FROM ghcr.io/ublue-os/bazzite-deck-gnome:stable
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

### Make Hyprland the default Desktop Mode session (not GNOME)
## Bazzite's own machinery defaults non-kinoite bases to gnome.desktop, both in
## the SDDM autologin file and when switching from Game Mode to Desktop Mode.
## This overrides all of that, so Desktop Mode is Hyprland everywhere.
RUN --mount=type=bind,from=ctx,source=/desktop-mode.sh,target=/tmp/desktop-mode.sh \
    bash /tmp/desktop-mode.sh

### Omarchy 4.x Hyprland config (subset)
## Installs Omarchy's Lua Hyprland config, its themes, and only the helper
## scripts that config reaches -- not Omarchy's applications. See the header of
## build_files/omarchy-install.sh for exactly what is and is not vendored.
RUN --mount=type=bind,from=ctx,source=/omarchy-install.sh,target=/tmp/omarchy-install.sh \
    --mount=type=cache,dst=/var/cache \
    --mount=type=tmpfs,dst=/tmp \
    bash /tmp/omarchy-install.sh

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
## Runs after dev-tools.sh so the ROCm packages it needs are already in place;
## the script installs whatever is still missing from the Fedora repos.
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
