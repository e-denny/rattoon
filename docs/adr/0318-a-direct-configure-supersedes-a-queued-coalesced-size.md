# D318 — A direct configure supersedes a queued coalesced size

**Date:** 2026-12-28
**Status:** accepted; unit and headless tests only, no hardware needed.
**Slice:** the title-bar maximize button and the configure queue
(`cl-wayland-server/src/xdg-shell.lisp`, `tests/unit/server.lisp`,
`tests/unit/rattoon.lisp`, `docs/framework.md`)

**Context.** Clicking a title bar's maximize button maximized the frame and its title
bar but left the client at its old size: the frame filled the output while the client
kept its previous width, exposing the wallpaper beside it.  A title-bar button press
does not focus its frame (`D316`: the press is consumed by the button, not handed to the
window under it).  When the release then maximizes an unfocused frame, `MAXIMIZE-WINDOW`
moves keyboard focus to the client first, so `SET-TOPLEVEL-ACTIVATED` queues an
activation configure through `REQUEST-CONFIGURE` carrying the size last sent (the old
slot, per D130).  The layout that follows sends the maximized configure directly with
`SET-TOPLEVEL-MAXIMIZED`, and `PLACE-WINDOW` sees the new size already recorded so it
queues nothing.  At the end of the same reactor cycle the activation idle fires and
sends the older, still-pending size; its state array is recomputed at send time, so the
client receives the `maximized` state with the old size and ends small inside the
maximized frame.  The sizes were two sources of truth: the direct configure updated
the shell's last-sent size, but the coalesced request kept the old number.

**Decision.** `SEND-CONFIGURE` drops any pending `REQUEST-CONFIGURE` before sending.
A direct configure is the compositor's answer now, so an older queued resize or
activation size must not overtake it later in the cycle.  The idle stays queued, so a
later `REQUEST-CONFIGURE` in the same cycle still shares the one send; only the stale
pending size is cleared.  This keeps D130's one-configure-per-cycle rule while making
the newest direct state change authoritative, and covers maximize, fullscreen and
unmaximize/unfullscreen alike because they all send through `SEND-CONFIGURE`.

**Consequences.** A title-bar maximize click on an unfocused frame configures the
client at the maximized content size, and the client stays the same visible size as
the frame.  The same stale-size sequence through focus activation and a direct layout
configure is closed for all toplevel state changes.  No configuration surface changes
and no new API is added.

**Evidence.** `wayland.test.server` adds
`a-direct-configure-supersedes-a-pending-coalesced-size`: it sets a maximized size,
queues an activated configure carrying that last size, sends a new direct maximized
configure, runs the cycle, and asserts that no stale configure followed and the direct
size remains the newest.  `wayland.test.rattoon` adds
`a-title-bar-maximize-button-configures-the-client-at-the-maximized-size`: with an
unfocused frame beside the focused one, clicking its maximize button leaves the newest
configure and the toplevel's remembered configure at the maximized content size (800 x
570) with the `maximized` state.  The targeted `server rattoon` run reports 2 suites,
488 tests, 0 failed, 0 skipped.  The full suite reports 59 suites, 1770 tests, 0
failed, 0 skipped.  `./scripts/check-loads.sh` loads all six systems and reports
`purity: no libwayland or libwlroots in the image`; `./scripts/purity-check.sh`
reports `purity: ok`; `git diff --check` is clean.  No live VT/DRM/nested session was
run, so the real kitty window was not retested by hand.
