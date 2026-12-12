#!/usr/bin/bash
# Keep Game Mode reachable when switching from the Hyprland Desktop Mode.
#
# Why this is needed: Omarchy's Hyprland autostart runs
# `dbus-update-activation-environment --systemd --all`, which pushes the
# desktop session's DISPLAY=:0 and WAYLAND_DISPLAY=wayland-1 into the systemd
# user manager. That manager survives across session changes, and SDDM starts
# the Game Mode session as a systemd user service
# (gamescope-session-plus@.service), so gamescope inherits the dead desktop's
# WAYLAND_DISPLAY. gamescope (src/main.cpp) treats a pre-set WAYLAND_DISPLAY as
# "nested under an existing compositor": it reconnects to that socket to probe
# wp_presentation, fails when the socket is gone, and exit(1)s before it ever
# picks the DRM backend. Five such crashes trip gamescope-session-plus's
# short_session_recover, which calls `steamosctl switch-to-desktop-mode` -- so
# the switch bounces straight back to Hyprland and Game Mode is unreachable.
# (Observed live on this host: every attempt died with "Failed to connect to
# wayland socket: wayland-1.", then short_session_recover restored the desktop.)
# Upstream Bazzite never hits this because it ships no Hyprland desktop, so the
# var is never imported into the user manager.
#
# Fix: clear the inherited display variables in the session script right after
# it sources its own environment.d configuration, so gamescope starts with no
# pre-existing Wayland/X connection to probe and selects the DRM backend. The
# session exports fresh DISPLAY and GAMESCOPE_WAYLAND_DISPLAY from gamescope's
# startup socket once the compositor is up, so nothing downstream is affected.

set -ouex pipefail

GS_SESSION=/usr/share/gamescope-session-plus/gamescope-session-plus
ANCHOR='# Setup socket for gamescope'
MARKER='unset WAYLAND_DISPLAY DISPLAY'

if grep -qF "$MARKER" "$GS_SESSION"; then
	echo "gamescope-session-plus already patched"
	exit 0
fi

if ! grep -qF "$ANCHOR" "$GS_SESSION"; then
	echo "ERROR: anchor '$ANCHOR' not found in $GS_SESSION -- package layout changed?" >&2
	exit 1
fi

awk -v anchor="$ANCHOR" '
	$0 == anchor && !patched {
		print "# Clear the stale desktop-session display variables the systemd user"
		print "# manager carried over from the last session (Hyprland autostart pushes"
		print "# --all into it). gamescope exits when it tries to reconnect to a dead"
		print "# WAYLAND_DISPLAY socket instead of becoming the DRM compositor. Fresh"
		print "# DISPLAY and GAMESCOPE_WAYLAND_DISPLAY are exported from the gamescope"
		print "# startup socket below."
		print "unset WAYLAND_DISPLAY DISPLAY"
		print ""
		patched = 1
	}
	{ print }
' "$GS_SESSION" > "$GS_SESSION.new"

grep -qF "$MARKER" "$GS_SESSION.new" || {
	echo "ERROR: patch did not apply" >&2
	exit 1
}

bash -n "$GS_SESSION.new" || {
	echo "ERROR: patched session script fails syntax check" >&2
	exit 1
}

# Preserve the package file's mode (ExecStart needs the execute bit).
chmod --reference="$GS_SESSION" "$GS_SESSION.new"
mv "$GS_SESSION.new" "$GS_SESSION"

echo "Patched $GS_SESSION: stale display vars cleared before gamescope launch"