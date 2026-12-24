# Repository Guidelines

**bazzite-hyprland** is a custom bootc/Bazzite container image: a Bazzite `deck-gnome` base turned into an Omarchy-style **Hyprland** desktop, targeting AMD Strix Halo (gfx1151) with local-LLM serving via **gufo**. There is no application runtime — the "source" is build scripts, Quickshell/QML widgets, and config. Built with **Podman** (never Docker) + **just**.

## Project Overview

- OS image: Bazzite `deck-gnome` base + Hyprland 0.57 (Lua config) + Omarchy v4.6 desktop shell on Quickshell 0.3.2.
- Two modes: **Desktop Mode** = Hyprland (SDDM autologin via `steamosctl`); **Game Mode** = gamescope.
- Local AI: gufo engine (ROCm/HIP) + the `gufo-store` bridge wired into the Omarchy agents panel (port 8766).
- Dev/RE toolchains (Rust, ROCm HIP, wine, radare2, gdb) for gaming-mode work.

## Architecture & Data Flow

`Containerfile` (podman build) runs `build_files/*.sh` in order. Each script is idempotent and guarded; user-facing config lands in `/etc/skel` (new accounts) or `/usr/bin` (all accounts) — existing accounts need a manual copy (noted per script).

Build order:

1. `build.sh` — base prep (drop lemonade-server, install Zen browser, seed mimeapps, verify `hyprland.desktop`, enable `podman.socket`).
2. `hyprland-install.sh` — Hyprland 0.57.2 from COPRs + uwsm/lock/idle/paper/portal; asserts Lua linkage.
3. `remove-gnome.sh` — strip the GNOME stack + gnome-keyring.
4. `quickshell-install.sh` — build Quickshell 0.3.2 from source (Fedora ships only 0.2.1).
5. `folio-install.sh`, `omarchy-apps.sh` — Omarchy file manager + omacut/omaview/etc. from source.
6. `desktop-mode.sh` — make Hyprland the desktop session (SDDM autologin, steamosctl, login-mode services).
7. `gamemode-session-fix.sh` — keep Game Mode launchable after Hyprland sessions.
8. `omarchy-install.sh` — vendor Omarchy v4.6.0 (sha256-pinned), prune `bin/` to a dependency closure, seed `/etc/skel/.config/{hypr,omarchy}`.
9. `omarchy-theme-assets.sh` — wallpapers + icon font.
10. `omarchy-bazzite.sh` — port Omarchy to Bazzite: install `omarchy-bazzite/omarchy-*` overrides (pacman→dnf bridges, the `omarchy-models` gufo bridge), rewrite the JSONC menu, bundle nodejs/mise.
11. `desktop-extras.sh` — bar widgets (`local-ai.qml`, `resources.qml`), gufo tools, agents-panel run-settings editor patch.
12. `60-custom.just` → `/usr/share/ublue-os/just/` (ujust recipes).
13. `back-to-gaming-mode.sh`, `omarchy-terminal.sh`, `dev-tools.sh`, `gufo-install.sh` — nix-built gufo (release + extension SDK; the flake's store is the runtime closure and the sanctioned extension toolchain) + final tooling + dnf cleanup + `bootc container lint`.

Runtime flow: SDDM autologs the first human user into `hyprland.desktop`; the Omarchy Quickshell shell reads the `/etc/skel`-seeded config; the agents panel calls `gufo-store` (registry/config in `~/.config/gufo-store/`), which drives the gufo systemd units.

## Key Directories

- `build_files/` — build scripts (top-level `*.sh`; `omarchy-bazzite/` Omarchy overrides; `desktop-extras/` bar widgets + gufo tools + the QML patcher).
- `disk_config/` — BIB disk-image TOML (`disk.toml`, `iso-gnome.toml`, `iso-kde.toml`).
- `.github/workflows/` — CI (`build.yml` amd, `build-nvidia.yml`, `build-disk.yml`).

## Development Commands

- `just build [target] [tag]` — podman-build the image from `Containerfile`.
- `just build-qcow2` / `build-raw` / `build-iso` — BIB bootable images via `disk_config/*.toml`.
- `just rebuild-qcow2` — rebuild + re-BIB. `just run-vm-qcow2` / `just spawn-vm` — launch a VM.
- `just lint` (shellcheck), `just format` (shfmt), `just check` / `just fix` (Justfile syntax).
- Env overrides: `IMAGE_NAME`, `DEFAULT_TAG`, `BIB_IMAGE`.

Caveats (template leftovers — verify before relying on them):

- `image_name` still defaults to `"image-template"`; set `IMAGE_NAME` or edit the Justfile.
- `build-iso` / `rebuild-iso` / `run-vm-iso` and `build-disk.yml`'s `anaconda-iso` job reference `disk_config/iso.toml`, which does not exist (the repo ships `iso-gnome.toml` / `iso-kde.toml`). The `qcow2` / `disk.toml` path works.

## Code Conventions & Common Patterns

- Shell: `set -ouex pipefail` (a few `set -euo pipefail`); kebab-case script names; `omarchy-*` helper prefix; guarded idempotent patches that *report* upstream drift instead of mis-patching.
- dnf5 rejects explicitly-requested already-installed packages — filter with `rpm -q` first (the `missing=()` idiom).
- Every download is version + sha256-pinned (`OMARCHY_VERSION=v4.6.0`, `GUFO_VERSION=0.44.0`, `QUICKSHELL_VERSION=v0.3.2`, `MISE_VERSION`, `XWIN_VERSION`, omarchy-local-ai `v0.25.0`).
- Hyprland 0.57 uses the Lua dispatcher API: `hyprctl dispatch 'hl.dsp.exit()'`.
- QML/Quickshell widgets: `import qs.Commons` / `import qs.Ui`. Size popup cards from explicit content math — `BorderSurface` is a plain `Rectangle` whose `implicitHeight` is `0` (see `ConfirmDialog.qml`; `LocalModelSettings.qml` follows the same pattern).

## Important Files

- `Containerfile` — image definition + RUN orchestration.
- `Justfile` — build/VM/lint entrypoints.
- `build_files/omarchy-install.sh` — Omarchy vendoring + skel seeding.
- `build_files/omarchy-bazzite.sh` + `omarchy-bazzite/omarchy-models` — Bazzite port + gufo bridge.
- `build_files/desktop-extras.sh` + `desktop-extras/LocalModelSettings.qml` + `desktop-extras/agents-panel-settings-patch.py` — bar widgets + run-settings editor.
- `disk_config/disk.toml` — BIB disk layout.

## Runtime/Tooling Preferences

- Build host: Fedora/Atomic with **podman** + **just**; `bootc-image-builder` (BIB) for disk images. No Docker anywhere.
- No Node/Python app runtime — `nodejs` / `python3` are bundled only as deps for the Omarchy menu tooling.
- Target hardware: AMD Strix Halo (gfx1151), ROCm 7.2 native (no `HSA_OVERRIDE`). The `nvidia` branch targets Pascal (GTX 1050 Ti, proprietary 580.x).
- QML tooling: `qmllint` / `qml` are symlinked by `desktop-extras.sh`. Standalone `qmllint` emits unresolved `Quickshell` / `qs.*` import warnings — treat those as noise and act only on real errors. To resolve the `qs` imports for linting, map them onto the shell: `mkdir -p /tmp/qi/qs && ln -s /usr/share/omarchy/shell/{Commons,Ui} /tmp/qi/qs/`, then `qmllint -I /tmp/qi <file.qml>`.

## Testing & QA

- **No unit tests.** Validation is syntactic + CI:
  - `bash -n` / `shellcheck` (`just lint`) on all bash scripts.
  - `python3 -m py_compile` on `build_files/*.py`.
  - `qmllint` on QML widgets (filter the import noise).
  - `bootc container lint` at the end of the Containerfile.
- CI: `build.yml` (amd), `build-nvidia.yml` (nvidia branch), `build-disk.yml` (BIB disk image). Renovate / Dependabot keep the pinned versions current.
- Full verification = a real podman build (`just build`); there is no lighter harness.