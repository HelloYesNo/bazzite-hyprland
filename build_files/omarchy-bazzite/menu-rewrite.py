#!/usr/bin/env python3
"""Omarchy menu rewriter for the Bazzite port.

Reads the vendored omarchy-menu.jsonc and applies an id-keyed disposition table:
  - HIDE   -> delete the whole entry line
  - REWRITE-> field-level splice of "when"/"disabled"/"checked"/"action"/
              "description" within the single-line entry (json.dumps escaping;
              insert missing fields before the trailing })
  - INSERT -> append brand-new entry lines (ids that do not exist upstream)
              directly after a matching anchor line

The table is keyed by menu id, not line number, so it is stable against upstream
line drift. Entries that become empty (a header whose children are all hidden)
are auto-hidden by MenuModel.js, so headers are not listed here. MenuModel
infers each item's parent from its id prefix and enumerates children in file
order, so an inserted entry shows up under its prefix parent at the anchor's
position.
"""
import json
import re
import sys

MENU = sys.argv[1] if len(sys.argv) > 1 else "/usr/share/omarchy/default/omarchy/omarchy-menu.jsonc"

# ---------------------------------------------------------------------------
# HIDE: entries with no working Bazzite equivalent (Arch-only, broken chains,
# or apps this image deliberately does not ship).
# ---------------------------------------------------------------------------
HIDE = {
    # install.cli -- Arch/AUR-only CLIs (remove counterparts hidden too: the
    # apps are not installable here, so the remove entries are dead weight)
    "install.cli.basecamp", "install.cli.hey", "install.cli.cloudflare", "install.cli.hunk",
    "remove.cli.basecamp", "remove.cli.hey", "remove.cli.cloudflare", "remove.cli.hunk",
    # install.browser -- no flatpak/rpm path we ship
    "install.browser.brave-origin", "install.browser.ladybird",
    # remove.browser -- same
    "remove.browser.brave-origin", "remove.browser.ladybird",
    # setup.default.dictation -- dictation apps not shipped (only children exist)
    "setup.default.dictation.hex", "setup.default.dictation.superwhisper", "setup.default.dictation.voxtype",
    # setup.default.terminal -- ghostty not shipped
    "setup.default.terminal.ghostty",
    # setup.default.editor -- cursor/emacs not shipped
    "setup.default.editor.cursor", "setup.default.editor.emacs",
    # setup.default.browser -- brave-origin/ladybird not shipped
    "setup.default.browser.brave-origin", "setup.default.browser.ladybird",
    # setup.security -- fingerprint chain broken (omarchy-lock-fingerprint absent),
    # sudoless-docker (no docker group; podman rootless), secure-boot (Arch boot tooling)
    "setup.security.fingerprint", "setup.security.sudoless-docker", "setup.security.secure-boot",
    # remove.security -- same broken/Arch-only chains
    "remove.security.fingerprint", "remove.security.sudoless-docker",
    # trigger.share -- clipboard/file/folder share use absent omarchy-menu-share
    "trigger.share.clipboard", "trigger.share.file", "trigger.share.folder",
    # system.snapshots -- omarchy-boot-backend/omarchy-snaps absent (not systemd-boot)
    "system.snapshots", "system.snapshots.restore",
    # update -- channel/kernel/firmware/password are Arch/btrfs-specific
    "update.channel", "update.channel.stable", "update.channel.rc",
    "update.channel.edge", "update.channel.dev",
    "update.kernel", "update.firmware", "update.password",
    # install.ai.desktop -- all hidden now (installs go through bbrew)
    "install.ai.desktop.amp", "install.ai.desktop.antigravity", "install.ai.desktop.chatgpt",
    "install.ai.desktop.claude", "install.ai.desktop.grok-bot", "install.ai.desktop.hermes",
    "install.ai.desktop.lm-studio", "install.ai.desktop.openclaw", "install.ai.desktop.opencode",
    "install.ai.desktop.perplexity", "install.ai.desktop.t3-code",
    # install.ai.cli -- all hidden now (installs go through bbrew)
    "install.ai.cli.amp", "install.ai.cli.antigravity", "install.ai.cli.crush",
    "install.ai.cli.cursor", "install.ai.cli.deepseek", "install.ai.cli.devin",
    "install.ai.cli.freebuff", "install.ai.cli.grok", "install.ai.cli.kilo",
    "install.ai.cli.minimax", "install.ai.cli.muse", "install.ai.cli.oh-my-pi", "install.ai.cli.ori",
    # remove.ai.desktop -- keep none
    "remove.ai.desktop.hermes", "remove.ai.desktop.amp", "remove.ai.desktop.antigravity",
    "remove.ai.desktop.chatgpt", "remove.ai.desktop.claude", "remove.ai.desktop.grok-bot",
    "remove.ai.desktop.lm-studio", "remove.ai.desktop.openclaw", "remove.ai.desktop.opencode",
    "remove.ai.desktop.perplexity", "remove.ai.desktop.t3-code",
    # remove.ai.cli -- all hidden now (removals go through bbrew)
    "remove.ai.cli.amp", "remove.ai.cli.antigravity", "remove.ai.cli.crush",
    "remove.ai.cli.cursor", "remove.ai.cli.deepseek", "remove.ai.cli.devin",
    "remove.ai.cli.freebuff", "remove.ai.cli.grok", "remove.ai.cli.kilo",
    "remove.ai.cli.minimax", "remove.ai.cli.muse", "remove.ai.cli.oh-my-pi", "remove.ai.cli.ori",
    # install.terminal -- ghostty not shipped
    "install.terminal.ghostty",
    # install.gaming -- Arch-only / unavailable
    "install.gaming.retroarch", "install.gaming.geforce-now", "install.gaming.xbox-controllers",
    "install.gaming.battlenet", "install.gaming.retro-launcher", "install.gaming.tools",
    # remove.gaming -- steam/retroarch/geforce/xbox/battlenet have no remove path
    "remove.gaming.steam", "remove.gaming.retroarch", "remove.gaming.geforce-now",
    "remove.gaming.xbox-controllers", "remove.gaming.battlenet",
    # install.service -- nordvpn/once not shipped
    "install.service.nordvpn", "install.service.once",
    # install.style.font -- iosevka/maple nerd-font packages not mapped
    "install.style.font.iosevka", "install.style.font.maple",
    # install.editor -- Grok Build (cursor) is AUR-only, no flatpak/rpm path
    "install.editor.cursor",
    # install.windows / remove.windows -- root docker daemon based
    "install.windows", "remove.windows",
    # install.aur / preinstalls -- Arch package machinery
    "install.aur", "install.preinstalls", "remove.preinstalls",
    # remove.dictation -- dictation apps not shipped (header + children)
    "remove.dictation", "remove.dictation.hex", "remove.dictation.superwhisper",
    "remove.dictation.voxtype",
    # remove.factory-reset -- Limine/@factory-snapshot specific
    "remove.factory-reset",

    # -------------------------------------------------------------------
    # Install/Remove redesign. bbrew (Homebrew + Flatpak TUI, via
    # bbrew-helper) and AppImage Pool replace the per-channel package
    # entries. Install keeps: Package (bbrew), AppImage (inserted), Web App,
    # TUI, Style. Remove keeps: Package (bbrew), AppImage (inserted), Theme,
    # Icons, Security (its children keep the upstream when-gates: fido2 on
    # pam-u2f present, sshd on the service enabled). Everything else is
    # hidden; headers auto-hide once their children are gone.
    # -------------------------------------------------------------------
    # install.ai.* -- AI CLIs/apps install via bbrew now
    "install.ai.cli.claude", "install.ai.cli.codex", "install.ai.cli.copilot",
    "install.ai.cli.kimi", "install.ai.cli.ollama", "install.ai.cli.opencode",
    "install.ai.cli.qwen", "install.ai.desktop.herdr",
    # install.browser.* -- browsers install via bbrew or Setup > Default >
    # Browser (which installs on demand and sets the default in one step)
    "install.browser.brave", "install.browser.chrome", "install.browser.chromium",
    "install.browser.edge", "install.browser.firefox", "install.browser.zen",
    # install.cli.github
    "install.cli.github",
    # install.development.* -- core toolchains (Rust, C/C++, make, cmake, gdb)
    # are baked into the image; the rest installs via bbrew
    "install.development.clojure", "install.development.docker-dbs",
    "install.development.dotnet", "install.development.elixir",
    "install.development.elixir.elixir", "install.development.elixir.phoenix",
    "install.development.go", "install.development.java",
    "install.development.javascript", "install.development.javascript.bun",
    "install.development.javascript.deno", "install.development.javascript.node",
    "install.development.ocaml", "install.development.php",
    "install.development.php.laravel", "install.development.php.php",
    "install.development.php.symfony", "install.development.python",
    "install.development.rails", "install.development.rust",
    "install.development.scala", "install.development.zig",
    # install.editor.*
    "install.editor.emacs", "install.editor.helix", "install.editor.sublime",
    "install.editor.vim", "install.editor.vscode", "install.editor.zed",
    # install.gaming.*
    "install.gaming.epic", "install.gaming.heroic", "install.gaming.lutris",
    "install.gaming.minecraft", "install.gaming.moonlight", "install.gaming.steam",
    "install.gaming.vibes", "install.gaming.xbox-cloud",
    # install.service.*
    "install.service.1password", "install.service.bitwarden",
    "install.service.dingtalk", "install.service.dropbox",
    "install.service.microsoft", "install.service.notion", "install.service.signal",
    "install.service.slack", "install.service.tailscale", "install.service.wechat",
    # install.terminal.*
    "install.terminal.alacritty", "install.terminal.foot", "install.terminal.kitty",
    # remove.ai.cli.*
    "remove.ai.cli.claude", "remove.ai.cli.codex", "remove.ai.cli.copilot",
    "remove.ai.cli.kimi", "remove.ai.cli.ollama", "remove.ai.cli.opencode",
    "remove.ai.cli.qwen",
    # remove.browser.*
    "remove.browser.brave", "remove.browser.chrome", "remove.browser.chromium",
    "remove.browser.edge", "remove.browser.firefox", "remove.browser.zen",
    # remove.cli.github
    "remove.cli.github",
    # remove.development.*
    "remove.development.clojure",
    "remove.development.dotnet", "remove.development.elixir",
    "remove.development.elixir.elixir", "remove.development.elixir.phoenix",
    "remove.development.go", "remove.development.java",
    "remove.development.javascript", "remove.development.javascript.bun",
    "remove.development.javascript.deno", "remove.development.javascript.node",
    "remove.development.ocaml", "remove.development.php",
    "remove.development.php.laravel", "remove.development.php.php",
    "remove.development.php.symfony", "remove.development.python",
    "remove.development.rails", "remove.development.rust",
    "remove.development.scala", "remove.development.zig",
    # remove.gaming.*
    "remove.gaming.epic", "remove.gaming.heroic", "remove.gaming.lutris",
    "remove.gaming.minecraft", "remove.gaming.moonlight", "remove.gaming.tools",
    "remove.gaming.vibes", "remove.gaming.xbox-cloud",
    # remove.service.*
    "remove.service.1password", "remove.service.dropbox", "remove.service.microsoft",
    "remove.service.ssh-agent", "remove.service.tailscale",
    # remove.tui / remove.webapp -- TUIs and web apps are managed through
    # bbrew now
    "remove.tui", "remove.webapp",
}

# ---------------------------------------------------------------------------
# REWRITE: id -> {field: new-raw-shell-value}. field in
# when/disabled/checked/action/description
# ---------------------------------------------------------------------------
REWRITE = {}

def add(id, **fields):
    REWRITE[id] = fields

FT = "omarchy-launch-floating-terminal-with-presentation"

# --- install.package / remove.package : bbrew, the Homebrew + Flatpak TUI ---
# bbrew-helper (Bazzite /usr/bin) sets up brew's environment, installs bbrew
# when missing, then runs the TUI. Inside bbrew, press f to filter to the
# installed packages; it installs and removes brew formulae/casks and flatpaks.
BBREW = f"{FT} bbrew-helper"
add("install.package",
    description="Homebrew and Flatpak packages (bbrew)",
    action=BBREW)
add("remove.package",
    description="Press f in bbrew to filter installed packages",
    action=BBREW)

# --- setup.default.browser.* : checked via xdg-mime, action installs flatpak + sets default ---
BROWSERS = {
    # id: (flatpak-id, display-name, glyph)
    "chromium": ("org.chromium.Chromium", "Chromium", "\uf268"),
    "chrome":   ("com.google.Chrome", "Chrome", "\uf02af"),
    "brave":    ("com.brave.Browser", "Brave", "\uf059f"),
    "edge":     ("com.microsoft.Edge", "Edge", "\uf01e9"),
    "firefox":  ("org.mozilla.firefox", "Firefox", "\uf0239"),
}
# omarchy-install-app opens its own floating terminal and does not block, so
# nothing may be chained after it (upstream never does): the already-present
# case sets the default directly, the install case runs the whole chain inside
# the terminal it opens.
for key, (fid, name, glyph) in BROWSERS.items():
    set_default = (f'env -u BROWSER XDG_CURRENT_DESKTOP= xdg-settings set default-web-browser {fid}.desktop '
                   f'&& omarchy-notification-send -g {glyph} "$(omarchy-i18n default.browserSet {name})"')
    add(f"setup.default.browser.{key}",
        checked=f'[[ "$(env -u BROWSER XDG_CURRENT_DESKTOP= xdg-mime query default x-scheme-handler/http 2>/dev/null)" == "{fid}.desktop" ]]',
        action=(f'if omarchy-pkg-present {fid}; then {set_default}; '
                f"else {FT} 'omarchy-pkg-add {fid} && {set_default}'; fi"))

# --- trigger.share.receive : LocalSend via flatpak ---
# Same no-chaining rule: install runs the whole add-and-launch inside the
# terminal it opens; an installed LocalSend launches directly.
add("trigger.share.receive",
    action=('if omarchy-pkg-present org.localsend.localsend_app; then '
            'uwsm-app -- flatpak run org.localsend.localsend_app; '
            f"else {FT} 'omarchy-pkg-add org.localsend.localsend_app && "
            "(setsid uwsm-app -- flatpak run org.localsend.localsend_app >/dev/null 2>&1 &)'; fi"))

# ---------------------------------------------------------------------------
# INSERT: brand-new entries that do not exist upstream, spliced in directly
# after the anchor line. Keyed by anchor id -> list of (new_id, fields); the
# fields dict is emitted in insertion order.
# ---------------------------------------------------------------------------
INSERT = {}

def ins(anchor, new_id, **fields):
    INSERT.setdefault(anchor, []).append((new_id, fields))

# AppImage Pool is a manager: it browses AppImageHub and installs, launches,
# and removes AppImages, so the install and remove entries share one action.
# Present -> launch detached; missing -> floating terminal installs it first,
# then launches (install-on-demand keeps the image slim).
APPIMAGE = "io.github.prateekmedia.appimagepool"
APPIMAGE_ACTION = (
    f"if omarchy-pkg-present {APPIMAGE}; then "
    f"uwsm-app -- flatpak run {APPIMAGE}; "
    f"else {FT} 'omarchy-pkg-add {APPIMAGE} && "
    f"(setsid uwsm-app -- flatpak run {APPIMAGE} >/dev/null 2>&1 &)'; fi"
)
PACKAGE_GLYPH = "\U000F08C7"   # the glyph install.package/remove.package use

ins("install.package", "install.appimage",
    icon=PACKAGE_GLYPH, label="AppImage",
    description="AppImage Pool (install, launch, remove)",
    action=APPIMAGE_ACTION)
ins("remove.package", "remove.appimage",
    icon=PACKAGE_GLYPH, label="AppImage",
    description="AppImage Pool (install, launch, remove)",
    action=APPIMAGE_ACTION)

# VSCodium: only shown on accounts where the brew-installed codium CLI is on
# PATH; omarchy-default-editor stores "codium" and launch-editor runs it.
ins("setup.default.editor.vim", "setup.default.editor.codium",
    icon="\ue8da", label="VSCodium",
    when="omarchy-cmd-present codium",
    checked='[[ "$(omarchy-default-editor)" == "codium" ]]',
    action="omarchy-default-editor codium")

# ---------------------------------------------------------------------------
# Apply
# ---------------------------------------------------------------------------
FIELD_RE = {
    "when": r'"when"\s*:\s*"(?:[^"\\]|\\.)*"',
    "disabled": r'"disabled"\s*:\s*"(?:[^"\\]|\\.)*"',
    "checked": r'"checked"\s*:\s*"(?:[^"\\]|\\.)*"',
    "action": r'"action"\s*:\s*"(?:[^"\\]|\\.)*"',
    "description": r'"description"\s*:\s*"(?:[^"\\]|\\.)*"',
}

def set_field(line, field, value):
    vj = json.dumps(value)
    pat = re.compile(FIELD_RE[field])
    repl = f'"{field}":{vj}'
    if pat.search(line):
        # lambda replacement: re.sub would otherwise interpret backslashes in repl
        return pat.sub(lambda _m: repl, line, count=1)
    idx = line.rfind("}")
    inner = line[:idx]
    sep = "" if inner.rstrip().endswith("{") else ","
    return inner + sep + repl + line[idx:]

def main():
    with open(MENU, encoding="utf-8") as fh:
        lines = fh.read().split("\n")

    id_re = re.compile(r'^\s*"([A-Za-z0-9_.-]+)"\s*:')
    # Pre-pass: every id already in the file, so INSERT can warn on collisions.
    existing_ids = {mid for line in lines
                    for mid in [id_re.match(line).group(1) if id_re.match(line) else None]
                    if mid}

    out, hidden, rewritten, inserted = [], 0, 0, 0
    seen_hide, seen_rw, seen_anchor, seen_ins = set(), set(), set(), set()
    for line in lines:
        m = id_re.match(line)
        if not m:
            out.append(line)
            continue
        mid = m.group(1)
        if mid in HIDE:
            hidden += 1
            seen_hide.add(mid)
            continue
        if mid in REWRITE:
            newline = line
            for field, value in REWRITE[mid].items():
                newline = set_field(newline, field, value)
            out.append(newline)
            rewritten += 1
            seen_rw.add(mid)
        else:
            out.append(line)
        if mid in INSERT:
            seen_anchor.add(mid)
            new_lines = []
            for new_id, fields in INSERT[mid]:
                if new_id in existing_ids or new_id in seen_ins:
                    sys.stderr.write(f"WARNING: INSERT id already present, skipped: {new_id}\n")
                    continue
                obj = json.dumps(fields, separators=(",", ":"), ensure_ascii=False)
                new_lines.append(f'  "{new_id}": {obj},')
                inserted += 1
                seen_ins.add(new_id)
            if new_lines:
                # The anchor is no longer the object's last member, so it needs
                # its comma back; inserted lines carry one too -- a trailing
                # comma before the closing brace is stripped by the JSONC
                # parser (MenuModel.js stripJsonc), so this is always safe.
                if not out[-1].rstrip().endswith(","):
                    out[-1] = out[-1].rstrip() + ","
                out.extend(new_lines)

    missing_hide = sorted(HIDE - seen_hide)
    missing_rw = sorted(set(REWRITE) - seen_rw)
    missing_ins = sorted(set(INSERT) - seen_anchor)
    sys.stderr.write(f"hidden={hidden} rewritten={rewritten} inserted={inserted} kept={len(out)}\n")
    if missing_hide:
        sys.stderr.write("WARNING: HIDE ids not found in menu: " + ", ".join(missing_hide) + "\n")
    if missing_rw:
        sys.stderr.write("WARNING: REWRITE ids not found in menu: " + ", ".join(missing_rw) + "\n")
    if missing_ins:
        sys.stderr.write("WARNING: INSERT anchors not found in menu: " + ", ".join(missing_ins) + "\n")

    with open(MENU, "w", encoding="utf-8") as fh:
        fh.write("\n".join(out))

if __name__ == "__main__":
    main()