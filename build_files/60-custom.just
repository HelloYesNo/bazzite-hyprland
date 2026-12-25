# Bazzite-local ujust recipes, imported by /usr/share/ublue-os/justfile through
# its optional `import? "/usr/share/ublue-os/just/60-custom.just"` slot -- no
# base-justfile patching needed.
#
# Opt-in installs for the two TUIs Omarchy binds keys to but does not ship on
# this image. Both publish checksummed Linux release binaries; these recipes pin
# a version, verify the SHA-256, and install to ~/.local/bin (already on PATH).
# Nothing here needs sudo, and nothing is installed unless you run a recipe --
# the rest of the image is unaffected.
#
#   ujust cliamp-install / cliamp-uninstall   music TUI   (SUPER + SHIFT + ALT + M)
#   ujust herdr-install  / herdr-uninstall    agent TUI   (SUPER + CTRL + RETURN)
#   ujust clean-gnome-flatpaks                remove the GNOME/bloat flatpaks a
#                                             prior Bazzite setup left on /var
#
# The keybindings are rebound in the skel Hyprland config (desktop-extras.sh);
# they launch the TUI through omarchy-launch-or-focus-tui once the binary is on
# PATH. Until then the key opens a terminal that exits at once.

cliamp-version := "2.5.0"
herdr-version := "0.9.5"

alias ci := cliamp-install
alias cu := cliamp-uninstall
alias hi := herdr-install
alias hu := herdr-uninstall

# Install cliamp (terminal music player, github.com/bjarneo/cliamp).
[group("omarchy")]
cliamp-install:
    #!/usr/bin/env bash
    set -euo pipefail
    ver="{{ cliamp-version }}"
    case "$(uname -m)" in
      x86_64)   asset="cliamp-linux-amd64"; sum="81e08ccc2b48f4ba5a4b293283a01448c945bc3dff6012b6dedf6be8ef6bc8c2" ;;
      aarch64)  asset="cliamp-linux-arm64"; sum="e470739537ae06b3055db2ad94335f88a617dca14e2865e613cd225f55157daf" ;;
      *) echo "cliamp-install: unsupported architecture $(uname -m)" >&2; exit 1 ;;
    esac
    base="https://github.com/bjarneo/cliamp/releases/download/v${ver}"
    tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
    echo "Downloading cliamp ${ver} (${asset})..."
    curl -fsSL --retry 3 "$base/$asset" -o "$tmp/$asset"
    actual="$(sha256sum "$tmp/$asset" | awk '{print $1}')"
    [[ "$actual" == "$sum" ]] || { echo "checksum mismatch for $asset (got $actual)" >&2; exit 1; }
    mkdir -p "$HOME/.local/bin"
    install -m755 "$tmp/$asset" "$HOME/.local/bin/cliamp"
    echo "cliamp ${ver} installed to ~/.local/bin/cliamp"
    command -v ffmpeg    >/dev/null 2>&1 || echo "note: cliamp plays audio through ffmpeg, which is not on PATH -- install it for full playback"
    command -v yt-dlp    >/dev/null 2>&1 || echo "note: for video audio cliamp wants yt-dlp -- install it with rpm-ostree (e.g. rpm-ostree install yt-dlp, then reboot)"

# Remove the cliamp binary installed by cliamp-install.
[group("omarchy")]
cliamp-uninstall:
    @rm -f "$HOME/.local/bin/cliamp"
    @echo "cliamp removed from ~/.local/bin"

# Install herdr (agent/TUI manager, herdr.dev).
[group("omarchy")]
herdr-install:
    #!/usr/bin/env bash
    set -euo pipefail
    ver="{{ herdr-version }}"
    case "$(uname -m)" in
      x86_64)   asset="herdr-linux-x86_64";   sum="14d9e8bc8b4a9e0118d77c32266f76d461f09b40342eb23752960bd89f59929d" ;;
      aarch64)  asset="herdr-linux-aarch64";  sum="17d7536f2da50859523680ef279dffcac8e4a235f4e46fe8da6c2ec44141897c" ;;
      *) echo "herdr-install: unsupported architecture $(uname -m)" >&2; exit 1 ;;
    esac
    base="https://github.com/herdrdev/herdr/releases/download/v${ver}"
    tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
    echo "Downloading herdr ${ver} (${asset})..."
    curl -fsSL --retry 3 "$base/$asset" -o "$tmp/$asset"
    actual="$(sha256sum "$tmp/$asset" | awk '{print $1}')"
    [[ "$actual" == "$sum" ]] || { echo "checksum mismatch for $asset (got $actual)" >&2; exit 1; }
    mkdir -p "$HOME/.local/bin"
    install -m755 "$tmp/$asset" "$HOME/.local/bin/herdr"
    echo "herdr ${ver} installed to ~/.local/bin/herdr"

# Remove the herdr binary installed by herdr-install.
[group("omarchy")]
herdr-uninstall:
    @rm -f "$HOME/.local/bin/herdr"
    @echo "herdr removed from ~/.local/bin"

# Remove the GNOME/bloat flatpaks a prior Bazzite setup left on the host.
#
# These system flatpaks live in /var/lib/flatpak (host state), not in the image,
# so they persist across deployments and an image change cannot remove them. This
# image ships omacalc / omaview / folio / btop and the Omarchy editors, so the
# GNOME apps below are duplicates; Mission Center duplicates btop. The Bazzite
# flare flatpaks (Discord, Heroic, Protontricks/ProtonPlus, OBS, Warehouse,
# karere, Gear Lever, Refine, Firefox, Mozilla VPN, PrismLauncher, qBittorrent,
# Signal, VacuumTube, Flatseal, Extension Manager, Zed, Stremio, DistroShelf) are
# kept, and app data is left in place (no --delete-data).
# Removes the duplicate GNOME/bloat flatpaks (sudo; keeps app data).
[group("omarchy")]
clean-gnome-flatpaks:
    #!/usr/bin/env bash
    set -euo pipefail
    if ! command -v flatpak >/dev/null 2>&1; then
      echo "clean-gnome-flatpaks: flatpak is not installed -- nothing to do." >&2
      exit 0
    fi
    apps=(
      org.gnome.baobab org.gnome.Calculator org.gnome.Calendar org.gnome.Characters
      org.gnome.clocks org.gnome.Contacts org.gnome.Firmware org.gnome.font-viewer
      org.gnome.Logs org.gnome.Loupe org.gnome.NautilusPreviewer org.gnome.Papers
      org.gnome.Showtime org.gnome.TextEditor org.gnome.Weather
      io.missioncenter.MissionCenter
    )
    present=()
    for id in "${apps[@]}"; do
      if flatpak info "$id" >/dev/null 2>&1; then
        present+=("$id")
      fi
    done
    if (( ${#present[@]} == 0 )); then
      echo "clean-gnome-flatpaks: no duplicate GNOME/bloat flatpaks found."
      exit 0
    fi
    echo "Removing ${#present[@]} duplicate GNOME/bloat flatpak(s):"
    printf '  %s\n' "${present[@]}"
    sudo flatpak uninstall -y --non-interactive "${present[@]}"
    echo "Done. App data was left in place; reinstall anything you want with flatpak install."

# Prepare a gufo source extension's cargo registry before `gufo extension
# install` builds it offline. Extensions compile with the exact toolchain gufo
# was built with (the nix store); their cargo runs --frozen, so the registry
# must exist in CARGO_HOME first. Version pinned to the Containerfile's
# GUFO_VERSION default (0.44.0); bump both together.
[group("gufo")]
gufo-ext-prepare:
    #!/usr/bin/env bash
    set -euo pipefail
    if ! command -v nix >/dev/null 2>&1; then
      echo "gufo-ext-prepare: no gufo/nix stack in this image (built with GUFO_INSTALL=0)." >&2
      exit 1
    fi
    name="${1:?usage: ujust gufo-ext-prepare <extension-name>}"
    # A failed install keeps its checkout under .staging/source; that is where
    # the crates must be fetched from before retrying (cargo --frozen, offline).
    manifest="$(find "$HOME/.local/share/gufo/extensions/$name" \
      "$HOME/.local/share/gufo/extensions/.staging/source/src/$name" \
      -maxdepth 3 -name Cargo.toml -print -quit 2>/dev/null)"
    if [[ -z $manifest ]]; then
      echo "gufo-ext-prepare: no source checkout for '$name' under ~/.local/share/gufo/extensions -- install the extension first (its build will fail until prepared)." >&2
      exit 1
    fi
    echo "Fetching the cargo registry for '$name' in gufo's build environment..."
    exec nix develop github:gufo-org/gufo/v0.44.0 -c cargo fetch --locked --manifest-path "$manifest"

# Visual check of the agents-panel run-settings editor: opens it over a real
# model row in its own overlay window (no panel, no gear click). Quit with the
# button in the window, or: pkill -f gufo-test
[group("gufo")]
run-settings-test:
    #!/usr/bin/env bash
    set -euo pipefail
    harness=/usr/share/gufo-test
    if [[ ! -f $harness/shell.qml ]]; then
      echo "run-settings-test: harness missing from the image" >&2
      exit 1
    fi
    exec quickshell -p "$harness"
