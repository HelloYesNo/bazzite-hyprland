#!/usr/bin/env python3
"""Bazzite patch for the Omarchy Quickshell menu guard batch (MenuModel.js).

The upstream guard batch answers package-presence questions with pacman: it
builds a name set from `pacman -Qq`/`pacman -Qi` and falls back to `pacman -Q`
for version constraints. Bazzite has no pacman -- the package set is rpm-ostree
layers plus Flatpak apps. This patch replaces the pacman snapshot and helpers
with rpm/flatpak-aware ones:

  - NAME-only rpm snapshot (`rpm -qa --qf '%{NAME}\n'`, ~0.55s), cached in
    $XDG_RUNTIME_DIR keyed with the boot id -- the set cannot change within a
    boot because rpm-ostree layers are staged until the next deployment.
  - A name outside the set may be a provide: `rpm -q --whatprovides` answers
    that live; a version constraint (`bash>=1`) strips to its name first.
  - Dotted names are Flatpak applications: `flatpak info` answers, memoized
    per name for the rest of the batch, so each application is asked once.

The replacement is a whole-line-range swap between two stable comment anchors,
so it survives upstream line drift. Idempotent: the marker `__omarchy_pkg_boot`
in the file short-circuits a second run.
"""
import sys

PATH = sys.argv[1] if len(sys.argv) > 1 else "/usr/share/omarchy/shell/plugins/menu/MenuModel.js"
MARKER = "__omarchy_pkg_boot"

# The block that replaces the pacman comment + guardPackageSnapshot +
# guardHelpers. Written as JS source exactly as it must appear in the file:
# `\\n` here is the JS escape for a literal backslash-n the emitted bash sees,
# and `\n` is the JS newline escape the emitted bash relies on.
NEW = r'''// Package and command presence account for most of what the guards ask, and
// asked one at a time they are almost all fork. Answer them inside the guard
// process instead. These shadow the real commands for the batch only, so they
// have to agree with them everywhere, including for no arguments at all
// (present is true of nothing, missing is not).
//
// Bazzite: the package set is the rpm NAME set -- `rpm -qa --qf '%{NAME}\n'`,
// about half a second -- and it cannot change within a boot: rpm-ostree layers
// are staged and land in the next deployment, not the running database. So the
// set is cached in $XDG_RUNTIME_DIR keyed with the boot id, and rebuilt only
// when the boot id is new or no cache is there. A name outside the set may be
// a provide, which `rpm -q --whatprovides` answers live; a version constraint
// (`bash>=1`) strips to its name before the set is asked.
//
// Dotted names are Flatpak applications, which rpm knows nothing about: the
// first guard that asks for one runs `flatpak info` and memoizes the answer
// for the rest of the batch, so each application is asked at most once.
function guardPackageSnapshot() {
  var build = '{ set -o pipefail; rpm -qa --qf "%{NAME}\\n" | sort -u; } 2>/dev/null'
  var boot = 'cat /proc/sys/kernel/random/boot_id 2>/dev/null'

  return '__omarchy_pkg_cache=${XDG_RUNTIME_DIR:+$XDG_RUNTIME_DIR/omarchy-menu-packages}\n'
    + '__omarchy_pkg_boot=""\n'
    + '__omarchy_pkg_boot=$(' + boot + ') || __omarchy_pkg_boot=""\n'
    + '__omarchy_pkg_names=()\n'
    + 'if [[ -n $__omarchy_pkg_cache && -n $__omarchy_pkg_boot ]]'
    + ' && { IFS= read -r __omarchy_pkg_line && [[ $__omarchy_pkg_line == "$__omarchy_pkg_boot" ]]'
    + ' && mapfile -t __omarchy_pkg_names; } 2>/dev/null <"$__omarchy_pkg_cache"; then :\n'
    + 'else\n'
    + '  __omarchy_pkg_names=()\n'
    + '  mapfile -t __omarchy_pkg_names < <(' + build + ')\n'
    + '  if (( ${#__omarchy_pkg_names[@]} )) && [[ -n $__omarchy_pkg_boot ]]; then\n'
    + '    { printf "%s\\n" "$__omarchy_pkg_boot" "${__omarchy_pkg_names[@]}" >"$__omarchy_pkg_cache.$$"'
    + ' && mv -f -- "$__omarchy_pkg_cache.$$" "$__omarchy_pkg_cache"; } 2>/dev/null'
    + ' || rm -f -- "$__omarchy_pkg_cache.$$" 2>/dev/null || :\n'
    + '  fi\n'
    + 'fi\n'
}

function guardHelpers() {
  return 'declare -A __omarchy_pkgs=()\n'
    + guardPackageSnapshot()
    + 'for __omarchy_pkg in "${__omarchy_pkg_names[@]}"; do __omarchy_pkgs[$__omarchy_pkg]=1; done\n'
    + 'declare -A __omarchy_flats=()\n'
    + '__omarchy_pkg_has() { local n=${1%%[<>=]*}\n'
    + '  [[ -n ${__omarchy_pkgs[$n]-} ]] && return 0\n'
    + '  case $n in\n'
    + '  *.*)\n'
    + '    case ${__omarchy_flats[$n]-} in\n'
    + '    yes) return 0 ;;\n'
    + '    no) return 1 ;;\n'
    + '    esac\n'
    + '    __omarchy_flats[$n]=no\n'
    + '    flatpak info "$n" &>/dev/null && __omarchy_flats[$n]=yes\n'
    + '    [[ ${__omarchy_flats[$n]} == yes ]] && return 0\n'
    + '    return 1\n'
    + '    ;;\n'
    + '  esac\n'
    + '  rpm -q --whatprovides "$1" &>/dev/null && return 0\n'
    + '  return 1\n'
    + '}\n'
    + 'omarchy-pkg-present() { local p; for p in "$@"; do __omarchy_pkg_has "$p" || return 1; done; return 0; }\n'
    + 'omarchy-pkg-missing() { local p; for p in "$@"; do __omarchy_pkg_has "$p" || return 0; done; return 1; }\n'
    + 'omarchy-cmd-present() { local c; for c in "$@"; do command -v "$c" &>/dev/null || return 1; done; return 0; }\n'
    + 'omarchy-cmd-missing() { local c; for c in "$@"; do command -v "$c" &>/dev/null || return 0; done; return 1; }\n'
}
'''

START_ANCHOR = "// Package and command presence"
END_ANCHOR = "// Substitute the captured answer"


def main() -> int:
    src = open(PATH).read()
    if MARKER in src:
        print(f"MenuModel.js: already patched (marker {MARKER} present), skipping")
        return 0

    lines = src.split("\n")
    start = end = None
    for i, line in enumerate(lines):
        if start is None and line.startswith(START_ANCHOR):
            start = i
        elif start is not None and line.startswith(END_ANCHOR):
            end = i
            break

    if start is None or end is None or end <= start:
        print(
            f"MenuModel.js: patch anchors not found (start={start}, end={end}); "
            "upstream layout changed -- refusing to guess",
            file=sys.stderr,
        )
        return 1

    # NEW ends with "}\n" so its split leaves one trailing empty line -- the
    # blank line that separated the block from the following comment.
    out = lines[:start] + NEW.split("\n") + lines[end:]
    open(PATH, "w").write("\n".join(out))
    print(f"MenuModel.js: replaced guard batch ({end - start} lines)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
