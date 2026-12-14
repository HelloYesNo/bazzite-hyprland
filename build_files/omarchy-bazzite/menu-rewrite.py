#!/usr/bin/env python3
"""Omarchy menu rewriter for the Bazzite port.

Reads the vendored omarchy-menu.jsonc and applies an id-keyed disposition table:
  - HIDE   -> delete the whole entry line
  - REWRITE-> field-level splice of "when"/"disabled"/"checked"/"action" within
              the single-line entry (json.dumps escaping; insert missing fields
              before the trailing })

The table is keyed by menu id, not line number, so it is stable against upstream
line drift. Entries that become empty (a header whose children are all hidden)
are auto-hidden by MenuModel.js, so headers are not listed here.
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
    # install.ai.desktop -- keep only herdr
    "install.ai.desktop.amp", "install.ai.desktop.antigravity", "install.ai.desktop.chatgpt",
    "install.ai.desktop.claude", "install.ai.desktop.grok-bot", "install.ai.desktop.hermes",
    "install.ai.desktop.lm-studio", "install.ai.desktop.openclaw", "install.ai.desktop.opencode",
    "install.ai.desktop.perplexity", "install.ai.desktop.t3-code",
    # install.ai.cli -- keep claude/codex/opencode/copilot/kimi/qwen/ollama
    "install.ai.cli.amp", "install.ai.cli.antigravity", "install.ai.cli.crush",
    "install.ai.cli.cursor", "install.ai.cli.deepseek", "install.ai.cli.devin",
    "install.ai.cli.freebuff", "install.ai.cli.grok", "install.ai.cli.kilo",
    "install.ai.cli.minimax", "install.ai.cli.muse", "install.ai.cli.oh-my-pi", "install.ai.cli.ori",
    # remove.ai.desktop -- keep none
    "remove.ai.desktop.hermes", "remove.ai.desktop.amp", "remove.ai.desktop.antigravity",
    "remove.ai.desktop.chatgpt", "remove.ai.desktop.claude", "remove.ai.desktop.grok-bot",
    "remove.ai.desktop.lm-studio", "remove.ai.desktop.openclaw", "remove.ai.desktop.opencode",
    "remove.ai.desktop.perplexity", "remove.ai.desktop.t3-code",
    # remove.ai.cli -- keep claude/codex/copilot/kimi/ollama/opencode/qwen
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
}

# ---------------------------------------------------------------------------
# REWRITE: id -> {field: new-raw-shell-value}. field in when/disabled/checked/action
# ---------------------------------------------------------------------------
REWRITE = {}

def add(id, **fields):
    REWRITE[id] = fields

FT = "omarchy-launch-floating-terminal-with-presentation"

# --- install.cli.github / remove.cli.github (gh via rpm) ---
add("install.cli.github",
    disabled="omarchy-pkg-present gh",
    action="omarchy-install-app 'GitHub CLI' gh")
add("remove.cli.github",
    when="omarchy-pkg-present gh",
    action=f"{FT} omarchy-pkg-remove gh")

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

# --- install.browser.* : rpm-or-flatpak guard + flatpak install ---
BROWSER_RPM = {  # id -> rpm name to also probe (None = flatpak-only)
    "chromium": "chromium", "chrome": "google-chrome", "edge": "microsoft-edge-stable",
    "brave": "brave-browser", "firefox": "firefox", "zen": None,
}
BROWSER_FLATPAK = {
    "chromium": "org.chromium.Chromium", "chrome": "com.google.Chrome",
    "edge": "com.microsoft.Edge", "brave": "com.brave.Browser",
    "firefox": "org.mozilla.firefox", "zen": "app.zen_browser.zen",
}
BROWSER_NAME = {"chromium": "Chromium", "chrome": "Chrome", "edge": "Edge",
                "brave": "Brave", "firefox": "Firefox", "zen": "Zen"}
for key, fid in BROWSER_FLATPAK.items():
    rpm = BROWSER_RPM[key]
    guard = (f"omarchy-pkg-present {rpm}" if rpm else "") 
    if rpm:
        guard += f" || omarchy-pkg-present {fid}"
    else:
        guard = f"omarchy-pkg-present {fid}"
    add(f"install.browser.{key}",
        disabled=guard,
        action=f"omarchy-install-app '{BROWSER_NAME[key]}' {fid}")
    add(f"remove.browser.{key}",
        when=guard,
        action=f"{FT} omarchy-pkg-remove " + (f"{rpm} {fid}" if rpm else fid))

# --- install.ai.cli.* : guard checks ~/.local/bin/<bin> or PATH (npm-installed) ---
AI_CLI = {"claude": "claude", "codex": "codex", "opencode": "opencode",
          "copilot": "copilot", "kimi": "kimi", "qwen": "qwen"}
for key, bin in AI_CLI.items():
    guard = f'[[ -x "$HOME/.local/bin/{bin}" ]] || omarchy-cmd-present {bin}'
    add(f"install.ai.cli.{key}", disabled=guard)
    add(f"remove.ai.cli.{key}", when=guard,
        action=f"{FT} 'omarchy-remove-ai-cli {key}'")
# ollama needs no rewrite: the shipped install action already detects the GPU
# variant and calls omarchy-install-app (the bridge maps ollama-cuda/rocm to the
# Fedora `ollama` rpm), and omarchy-remove-ai-ollama is vendored verbatim.

# --- trigger.share.receive : LocalSend via flatpak ---
# Same no-chaining rule: install runs the whole add-and-launch inside the
# terminal it opens; an installed LocalSend launches directly.
add("trigger.share.receive",
    action=('if omarchy-pkg-present org.localsend.localsend_app; then '
            'uwsm-app -- flatpak run org.localsend.localsend_app; '
            f"else {FT} 'omarchy-pkg-add org.localsend.localsend_app && "
            "(setsid uwsm-app -- flatpak run org.localsend.localsend_app >/dev/null 2>&1 &)'; fi"))

# --- install.service.* : flatpak guard + omarchy-install-app ---
SERVICES = {
    "1password": ("com.onepassword.OnePassword", "1Password"),
    "bitwarden": ("com.bitwarden.desktop", "Bitwarden"),
    "dropbox":   ("com.dropbox.Client", "Dropbox"),
    "dingtalk":  ("com.dingtalk.DingTalk", "DingTalk"),
    "notion":    ("com.notion.app.desktop.notion", "Notion"),
    "signal":    ("org.signal.Signal", "Signal"),
    "slack":     ("com.slack.Slack", "Slack"),
    "wechat":    ("com.tencent.WeChat", "WeChat"),
}
for key, (fid, name) in SERVICES.items():
    add(f"install.service.{key}",
        disabled=f"omarchy-pkg-present {fid}",
        action=f"omarchy-install-app '{name}' {fid}")

# --- remove.service.* : flatpak/rpm-aware removal ---
add("remove.service.1password",
    when="omarchy-pkg-present com.onepassword.OnePassword",
    action=f"{FT} omarchy-pkg-remove com.onepassword.OnePassword")
add("remove.service.dropbox",
    when="omarchy-pkg-present com.dropbox.Client",
    action=f"{FT} omarchy-pkg-remove com.dropbox.Client")
# The vendored omarchy-remove-service-tailscale handles the plugin, webapp and
# user unit, so the shipped action is kept; only pkg-drop needed the bridge.
add("remove.service.tailscale",
    when="omarchy-pkg-present tailscale")

# --- install.gaming.* : flatpak/rpm install via omarchy-install-app ---
GAMING = {
    "steam":    ("steam", "Steam"),                       # rpm name
    "epic":     ("com.epicgames.launcher", "Epic Games"),
    "minecraft":("com.mojang.Minecraft", "Minecraft"),
    "moonlight":("com.moonlight_stream.Moonlight", "Moonlight"),
    "lutris":   ("net.lutris.Lutris", "Lutris"),
    "heroic":   ("com.heroicgameslauncher.hgl", "Heroic Games Launcher"),
}
for key, (target, name) in GAMING.items():
    add(f"install.gaming.{key}",
        disabled=f"omarchy-pkg-present {target}",
        action=f"omarchy-install-app '{name}' {target}")

# --- remove.gaming.* : flatpak-aware removal ---
REMOVE_GAMING = {
    "epic": "com.epicgames.launcher", "minecraft": "com.mojang.Minecraft",
    "lutris": "net.lutris.Lutris", "heroic": "com.heroicgameslauncher.hgl",
    "moonlight": "com.moonlight_stream.Moonlight",
}
for key, fid in REMOVE_GAMING.items():
    if key == "moonlight":
        add(f"remove.gaming.{key}",
            when=f"omarchy-pkg-present {fid}",
            action=f"{FT} 'omarchy-pkg-remove {fid}; rm -rf \"$HOME/.config/Moonlight\"'")
    else:
        add(f"remove.gaming.{key}",
            when=f"omarchy-pkg-present {fid}",
            action=f"{FT} omarchy-pkg-remove {fid}")
# tools: the base packages are the terra-* rpm names on Bazzite; removal is
# tolerant (ostree layers can't always be shrunk; the script reports that).
add("remove.gaming.tools",
    when="omarchy-pkg-present terra-mangohud || omarchy-pkg-present terra-gamescope",
    action=f"{FT} omarchy-pkg-remove terra-gamescope terra-mangohud")

# --- install.editor.* : canonical rpm/flatpak guards, shipped installers ---
# The actions stay `FT omarchy-install-editor-<x>`; the vendored overrides for
# those four install flatpak/rpm and leave the CLI shim (code/zeditor/subl) the
# default-editor launcher needs.
add("install.editor.emacs", disabled="omarchy-pkg-present emacs")
add("install.editor.vscode", disabled="omarchy-pkg-present com.visualstudio.code")
add("install.editor.zed", disabled="omarchy-pkg-present dev.zed.Zed")
add("install.editor.sublime", disabled="omarchy-pkg-present com.sublimehq.SublimeText")

# ---------------------------------------------------------------------------
# Apply
# ---------------------------------------------------------------------------
FIELD_RE = {
    "when": r'"when"\s*:\s*"(?:[^"\\]|\\.)*"',
    "disabled": r'"disabled"\s*:\s*"(?:[^"\\]|\\.)*"',
    "checked": r'"checked"\s*:\s*"(?:[^"\\]|\\.)*"',
    "action": r'"action"\s*:\s*"(?:[^"\\]|\\.)*"',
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

    out, hidden, rewritten, seen_hide, seen_rw = [], 0, 0, set(), set()
    id_re_cache = {}
    for line in lines:
        m = re.match(r'^\s*"([A-Za-z0-9_.-]+)"\s*:', line)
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
            continue
        out.append(line)

    missing_hide = sorted(HIDE - seen_hide)
    missing_rw = sorted(set(REWRITE) - seen_rw)
    sys.stderr.write(f"hidden={hidden} rewritten={rewritten} kept={len(out)}\n")
    if missing_hide:
        sys.stderr.write("WARNING: HIDE ids not found in menu: " + ", ".join(missing_hide) + "\n")
    if missing_rw:
        sys.stderr.write("WARNING: REWRITE ids not found in menu: " + ", ".join(missing_rw) + "\n")

    with open(MENU, "w", encoding="utf-8") as fh:
        fh.write("\n".join(out))

if __name__ == "__main__":
    main()