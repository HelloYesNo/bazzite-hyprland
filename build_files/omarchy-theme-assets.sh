#!/bin/bash
#
# omarchy-theme-assets.sh -- complete the theme LOOK for Bazzite.
#
# Omarchy's tarball ships each theme's colours.toml but NOT its wallpapers: the
# stills ship as the separate omarchy-themes-backgrounds package into
# /usr/share/omarchy/themes/<name>/backgrounds/ (see docs/theming.md). The
# config-only install step (omarchy-install.sh) strips the tarball's empty
# backgrounds, so without this step every theme has no wallpaper and switching
# themes shows none -- "the wallpapers are not available."
#
# This vendors that package (sha256-pinned release tarball) into every shipped
# theme's backgrounds/ dir, and registers Omarchy's icon font. The config-only
# subset ships default/fonts/omarchy/omarchy.ttf but never puts it on the font
# path, so the bar's Omarchy mark (U+E900, BarWidget.qml) and the
# omarchy-theme-bg-generate fallback (which draws a background with
# -font omarchy) cannot find the family. Registering it fixes both.
#
# Runs after omarchy-install.sh (which deletes themes/*/backgrounds).
set -ouex pipefail

OMARCHY_PATH=/usr/share/omarchy
BG_VERSION=v2026.12.01
BG_SHA256=b2b779c26ccc2049a93540afd27fee88899ac1d2163e304a812fadb695f15ca4

WORK=$(mktemp -d /tmp/omarchy-theme-assets.XXXXXX)
trap 'rm -rf "$WORK"' EXIT

### 1. Theme wallpapers (omarchy-themes-backgrounds)
## The repo layout is <theme>/<still>; the package installs every <theme>/* as
## /usr/share/omarchy/themes/<theme>/backgrounds/<still>. Only image files are
## copied, so the repo's .github/ tooling and docs never land in a theme.
echo "=== vendoring theme backgrounds ==="
curl -fsL "https://github.com/omacom/omarchy-themes-backgrounds/archive/refs/tags/${BG_VERSION}.tar.gz" \
    -o "$WORK/bg.tar.gz"
echo "${BG_SHA256}  ${WORK}/bg.tar.gz" | sha256sum -c -
tar -xzf "$WORK/bg.tar.gz" --strip-components=1 -C "$WORK"
rm -f "$WORK/bg.tar.gz"

copied=0
covered=0
for themedir in "$WORK"/*/; do
    theme=$(basename "$themedir")
    [[ $theme == .* ]] && continue
    [[ -d "$OMARCHY_PATH/themes/$theme" ]] || continue
    dest="$OMARCHY_PATH/themes/$theme/backgrounds"
    mkdir -p "$dest"
    find "$themedir" -maxdepth 1 -type f \
        \( -iname '*.webp' -o -iname '*.jpg' -o -iname '*.jpeg' -o -iname '*.png' -o -iname '*.gif' -o -iname '*.bmp' \) \
        -exec cp -t "$dest" {} +
    n=$(find "$dest" -maxdepth 1 -type f | wc -l)
    if (( n > 0 )); then covered=$((covered+1)); fi
    copied=$((copied+n))
done
echo "  themes covered: $covered, wallpaper files: $copied"

## Every shipped theme must have at least one wallpaper. A theme the repo does
## not cover falls back to the drawn Omarchy mark, which needs the font below.
missing=0
for t in "$OMARCHY_PATH"/themes/*/; do
    [[ -d $t ]] || continue
    if ! find "$t/backgrounds" -maxdepth 1 -type f \
            \( -iname '*.webp' -o -iname '*.jpg' -o -iname '*.jpeg' -o -iname '*.png' -o -iname '*.gif' \) \
            -print -quit 2>/dev/null | grep -q .; then
        echo "  WARNING: no wallpaper for theme $(basename "$t") (drawn-mark fallback)"
        missing=$((missing+1))
    fi
done
(( missing == 0 )) || echo "  ($missing theme(s) without packaged wallpapers)"

### 2. Omarchy icon font (bar's Omarchy mark + bg-generate fallback)
## Install the shipped ttf onto the font path and refresh the cache. /usr/share
## /fonts is in fontconfig's scan path (/etc/fonts/fonts.conf), so this registers
## the family system-wide for quickshell (fontFamily: "omarchy") and magick.
echo "=== registering omarchy icon font ==="
font_src="$OMARCHY_PATH/default/fonts/omarchy/omarchy.ttf"
if [[ -f $font_src ]]; then
    install -Dm644 "$font_src" /usr/share/fonts/omarchy/omarchy.ttf
    fc-cache -f >/dev/null 2>&1 || true
    if fc-list | grep -q '/usr/share/fonts/omarchy/omarchy.ttf'; then
        echo "  ok: omarchy family registered ($(fc-match -f '%{family}\n' omarchy))"
    else
        echo "  WARNING: omarchy family not in fontconfig after fc-cache" >&2
    fi
else
    echo "  WARNING: $font_src absent; omarchy icon font not registered" >&2
fi

echo "=== omarchy-theme-assets: done ==="
