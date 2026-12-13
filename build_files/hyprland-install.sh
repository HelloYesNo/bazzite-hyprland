# Hyprland desktop stack, entirely from COPRs. Quickshell (the Omarchy shell's
# engine) is not in the COPRs or Fedora repos at the version the shell needs,
# so build_files/quickshell-install.sh builds it from source.
###
# Earlier revisions of this image tried to compile the stack from source, because
# the COPRs I first checked (solopasha/hyprland, warpedgeoid/image-extras)
# stopped at Fedora rawhide or at Hyprland 0.54.3. That was wrong: these three
# projects do carry Fedora 45 builds of everything Omarchy 4.x needs.
#
#   kambiz/hyprland-stack      hyprland 0.57.2-4 (all builds succeeded for
#                              fedora-45-x86_64): aquamarine 0.16.0,
#                              hyprutils 0.14.4, hyprlang 0.6.8,
#                              hyprgraphics 0.7.0, hyprcursor 0.1.14,
#                              hyprland-protocols 0.8.0,
#                              hyprwayland-scanner 0.4.6, hyprtoolkit 0.7.0,
#                              hyprwire 0.3.1, hyprland-guiutils, hyprlock,
#                              hypridle, hyprpaper, hyprshutdown
#   pm4rcin/Hyprland           xdg-desktop-portal-hyprland 1.5.0, hyprpicker,
#                              hyprsunset, hyprpolkitagent,
#                              hyprland-plugins
#   che/nerd-fonts             nerd-fonts (symbols-only; the bar/menu glyphs)
#
# Hyprland 0.57.2 from the COPR links liblua-5.5.so and depends on it, so the
# Lua config support Omarchy 4.x is written against (o.bind / hl.dsp) is really
# compiled in -- no source build, and no lua.pc workaround, needed.
#
# Verified resolvable with Bazzite's /etc/dnf/versionlock.toml in place: the
# lock covers mesa and friends, not the hypr stack, so it is left untouched here.
set -ouex pipefail

### Enable the COPRs
for copr in \
    kambiz/hyprland-stack \
    pm4rcin/Hyprland \
    che/nerd-fonts; do
    dnf5 -y copr enable "$copr"
done

### Compositor + shell
# uwsm lives in both hypr COPRs (not in Fedora), so it must be installed here
# while those repos are still enabled -- omarchy-terminal.sh runs later, after
# the COPRs are disabled, and provides the uwsm-app wrapper around `uwsm app`.
dnf5 install -y --setopt=install_weak_deps=False \
    hyprland \
    hyprland-guiutils \
    hyprwire \
    uwsm \
    hyprlock hypridle hyprpaper hyprsunset hyprpicker

dnf5 install -y --setopt=install_weak_deps=False \
    hyprpolkitagent \
    hyprland-plugins \
    xdg-desktop-portal-hyprland

### Desktop runtime Omarchy's config, Lua modules and shell helpers expect
dnf5 install -y --setopt=install_weak_deps=False \
    waybar mako fuzzel foot alacritty kitty \
    swaybg swayidle swaylock grim slurp \
    wl-clipboard cliphist brightnessctl playerctl pavucontrol \
    polkit-kde qt6ct gnome-keyring \
    jq socat inotify-tools ImageMagick fastfetch btop \
    xdg-desktop-portal-gtk \
    nerd-fonts

### Screen recording
## omarchy-capture-screenrecording falls back to wf-recorder when
## gpu-screen-recorder is absent, so baking wf-recorder makes Omarchy's default
## ALT + PRINT recording work as-is. The file manager is Folio (Omarchy's
## default), built from source by folio-install.sh; Nautilus is not shipped.
dnf5 install -y --setopt=install_weak_deps=False \
    wf-recorder

### OCR (omarchy-capture-text: SUPER + CTRL + PRINT reads text off a region)
## The vendored helper pipes grim's output through tesseract; the English
## trained data ships as a separate package on Fedora.
dnf5 install -y --setopt=install_weak_deps=False \
    tesseract tesseract-langpack-eng

### Disable the COPRs again, so they do not stay enabled on the final image
for copr in \
    kambiz/hyprland-stack \
    pm4rcin/Hyprland \
    che/nerd-fonts; do
    dnf5 -y copr disable "$copr"
done

### Record what was installed, for the build log
# hyprland-protocols and hyprwayland-scanner are build-time dependencies of the
# hyprland package, not separate installable RPMs here, so they are not queried.
# `|| true` because rpm -q exits non-zero for any name it cannot find, and
# pipefail would turn that into a build failure.
echo '=== Hyprland stack ==='
rpm -q hyprland aquamarine hyprutils hyprlang hyprgraphics hyprcursor \
    hyprtoolkit hyprwire uwsm \
    hyprlock hypridle hyprpaper hyprsunset hyprpicker hyprpolkitagent \
    xdg-desktop-portal-hyprland nerd-fonts 2>/dev/null | sort || true

echo '=== Lua support check (must be non-empty) ==='
ldd /usr/bin/Hyprland | grep -i lua || echo '!! Hyprland is NOT linked against liblua'
