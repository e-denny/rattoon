# D138 — A session owns what the screen is made of, and the file remembers where it was

**Date:** 2026-12-02
**Status:** implemented, tested and **walked in all three modes that this machine can
walk**: **666 tests, 0 failed** (27 in `wayland.test.rattoon`, seven new); a nested rattoon
inside the session this was written in took `weston-simple-shm`, titled it, and laid it out;
a headless session on a temp `XDG_STATE_HOME` wrote `(:version 1 :outputs (("output-1"
"1")))` with mode 0600 when SIGTERM ended it, and a session that finds a workspace name in
that file starts showing it.
**Slice:** the rest of phase 6's core item -- nested and DRM sessions, the seat and device
wiring, shutdown that gives the screen back, and the state file

D137 gave the compositor a model.  This slice gives it the places a compositor actually
runs, and takes the first step that makes a restart feel like the same session: it
remembers which workspace each output was showing.

**A session is the unit of lifecycle, not the compositor.**  A headless compositor is a
display and a frame in memory; a nested one is a window in somebody else's session, and a
VT one holds a seat, a card, an input driver and the right to program a CRTC.  Those are
different things to open and different things to close in a different order, and the
compositor is the one part they share.  So `SESSION` owns them, `START` opens them and
`STOP` gives them back, and `RATTOON:*SESSION*` is what a REPL reaches.  `MAKE-RATTOON`
stays as the headless constructor, which is also what the unit tests build when they want
a model and not a screen.

**A backend that creates the compositor needs a second entry point.**  The nested backend
calls `MAKE-HEADLESS-COMPOSITOR` itself, with the class it was given, because it has to own
the display from the first byte.  So the policy -- output, workspaces, bindings, state --
moved into `INITIALIZE-RATTOON`, which runs after the compositor exists whichever backend
made it.  A nested window resized by its parent updates the framework's compositor size,
and `SYNC-OUTPUT-SIZE` copies that to the output once per cycle, so the layout follows the
window rather than the size the session asked for at startup.

**The VT order is the constraint, and it is the same one tinywl proved.**  Opening: the
seat first (the provider enables it inside `open`), the card from the seat, the mode from
the card, the compositor at the layout size, the frame hooks, the seat's enable hook, then
libinput through the same seat.  Closing: the input driver, then the VT output -- which
restores the CRTC and gives the screen back while the descriptor and saved state are still
here -- then the seat, then the display.  A nested session destroys its window in the
parent before its own buffers, so the parent unmaps a window instead of noticing a dead
socket.  Every step is independent and stopping twice is safe, because a signal handler and
an `UNWIND-PROTECT` can both arrive.

**The state file is small, untrusted, and replaced atomically.**  Version 1 is one form:

    (:version 1 :outputs (("output-1" "2")))

It is read with `*READ-EVAL*` nil, the `KEYWORD` package and a 64 KiB cap, and a missing
file, an unreadable form, a wrong version or a malformed body is a log line and a default
session.  A recorded workspace that no longer exists is ignored for the same reason.  Writes
go to a temporary file beside the state, are chmodded 0600, and are renamed over it; the
directory is 0700.  The file is written on every workspace switch and once on the way out,
which is cheap at human pace and means a crash loses at most the switch that was in flight.

**What this does not do.**  There is still one output.  Hotplug, output configuration and
the workspace-to-output mapping are the next slice, and the state's per-output shape is
already the form that mapping needs.  There is no config reader, no rules, no launcher and
no eval channel; `--help` is the interface and a REPL is the control surface.  The frame
log and soak statistics that tinywl carries are not here yet, because there is no number
this slice needed to read off a long run.

**The lesson.**  The screen is not the compositor's to hold: it belongs to the seat that
handed over the card, and the order in which it is given back is the whole difference
between a compositor you can switch away from and one that leaves you on a black VT.  The
same is true of a parent's window and of a state file: each is held by something else, and
the slice's job is to release them in the order their owners can still act on them.

**Superseded by D342.** The session workspace state file and restore behaviour are gone completely (slice 4, D342); the workspace setup comes only from the configuration file or the built-in dynamic default.
