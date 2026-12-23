# D300 — A stopped session puts the user manager's display back

**Date:** 2026-12-23
**Status:** accepted; unit tests only, no hardware needed.
**Slice:** session environment publication/restore (`rattoon/src/session.lisp`,
`rattoon/src/main.lisp`)

**Context.** D233 made a rattoon session publish its own `WAYLAND_DISPLAY` and, when
managed Xwayland was enabled, `DISPLAY` to the systemd user manager and the D-Bus
activation environment, so portals, passphrase prompters and other bus-activated
services would open on the session in front of a person rather than on the compositor it
was nested in.  It deliberately left those values behind when the session stopped.  In
practice that is not harmless: after running a rattoon session with Xwayland, the user
manager held `WAYLAND_DISPLAY=rattoon-1` and `DISPLAY=:1` after the session ended, so
`gcr-ssh-agent`'s `gcr-prompter` (activated later by a `git push`) inherited `DISPLAY=:1`
and exited with `cannot open display: :1` instead of showing its passphrase dialog on the
parent compositor.  The same stale name would misdirect any portal or service started
from the user manager after rattoon exited.

**Decision.**

1. **`MAIN` remembers the ambient display before publishing.**  The values of
   `WAYLAND_DISPLAY` and `DISPLAY` in the rattoon process are the session it was started
   from -- the parent compositor for a nested session, or the login environment for a VT
   session.  `publish-display-name` still takes the session's own name and optional
   X display and keeps its behaviour; `MAIN` keeps the two inherited values and whether it
   published a `DISPLAY` alongside the session.
2. **`RESTORE-DISPLAY-NAME` puts them back when the session stops.**  In the existing
   `UNWIND-PROTECT` cleanup, after `STOP`, `MAIN` restores the inherited values.  A
   variable with an inherited value is set back in both systemd (`systemctl --user
   set-environment`) and D-Bus activation (`dbus-update-activation-environment --systemd`).
   A variable with no inherited value is removed from systemd with `systemctl --user
   unset-environment`; `DISPLAY` is touched only when the session actually published one,
   so a session without Xwayland never claims ownership of a previous X display.
3. **The commands stay best effort and share one runner.**  `publish-display-name` and
   `restore-display-name` use `RUN-DISPLAY-ENVIRONMENT-COMMAND`: a missing command is
   skipped, a command that exists and fails logs one warning with the variables it was
   given, and neither can make a session fail to start or stop.  The D-Bus activation
   environment cannot unset a variable; a session with no inherited value can only remove
   it from systemd (the documented limitation).  A session started from a parent with
   values, which is the nested case that hit the bug, restores both.

**Consequences.** A rattoon session no longer leaves the systemd user manager and D-Bus
activation environment addressing its dead Wayland or X display.  After a nested session
stops, `WAYLAND_DISPLAY` points back at the parent compositor and `DISPLAY` back at its
X display (or is left alone when rattoon never published one).  This supersedes the
sentence in D233 that a dead session leaves a dead name behind as a deliberate choice; the
failure was a dialog that could not open at all.  A session started from a bare VT with no
inherited display removes `WAYLAND_DISPLAY` and `DISPLAY` from systemd and leaves the
D-Bus activation environment's old values alone, because that bus has no unset.

**Evidence.** `wayland.test.rattoon` adds two tests:
`restoring-display-name-puts-back-the-environment-the-session-inherited` fakes the two
commands and asserts that restoring `"wayland-0"` and `":0"` sets both values in the user
manager and D-Bus activation environment and runs no unset;
`restoring-display-name-unsets-what-the-session-did-not-inherit` asserts that restoring
`NIL NIL` calls `systemctl --user unset-environment WAYLAND_DISPLAY DISPLAY` with no set or
D-Bus call, and that restoring a session that never published X leaves `DISPLAY` alone.
The targeted rattoon suite reports 1 suite, 352 tests, 0 failed, 0 skipped; the last
full run before this slice was 58 suites, 1679 tests, 0 failed, 0 skipped, and this slice
adds two rattoon tests covered by the targeted run.  `./scripts/check-loads.sh` reports
all six systems loaded and `purity: no libwayland or libwlroots in the image`;
`./scripts/purity-check.sh` reports `purity: ok`; `git diff --check` is clean.  No live
session/gate was run for this slice.
