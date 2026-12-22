# D115 — set_fullscreen fills the output; the compositor places the window

**Date:** 2026-11-30
**Status:** implemented and unit-tested (591 tests, 0 failed); walked on card1 -- the configure
and the coverage land, direct scanout does not engage (D116).
**Slice:** the phase-5 sentence's second half -- direct scanout's last blocker

`direct=` has been 0 in every hardware run because `xdg_toplevel.set_fullscreen` was a logged
no-op: a client could ask, and no configure ever told it what to become, so
`weston-simple-egl -f` stayed 250x250 and D97's refusal list stopped at its first clause
("one client buffer covering the output").

**The split, and why:**

| layer | owns | because |
|---|---|---|
| protocol layer | the state, the array, the size to restore | a configure is a protocol fact |
| hook on the wl_surface | where the window sits | layout is the compositor's (D7) |

- `set-toplevel-fullscreen (toplevel w h)` / `unset-toplevel-fullscreen (toplevel)`, exported:
  they send the configure and record the state.  The first fullscreen call saves the configure
  the window had (`restore-size`); unset sends it back with no fullscreen state, and is a no-op
  for a window that was never fullscreen.
- `toplevel-fullscreen-requested` / `toplevel-fullscreen-ended`: generics dispatched on the
  surface, default = log once and change nothing.  A transport-only server has no output to
  fill, and a client told it is fullscreen on a screen nobody sized draws a wrong frame.
- cf's method: node to (0,0), configure at `compositor-width` x `compositor-height` -- the
  *layout* size, so a scale-2 screen is configured at half its device size (D49) -- and the
  node's old position saved so leaving fullscreen puts a cascaded window back.  A window that
  asked before its first commit has no old position: it is placed at the origin and stays
  there, which is the honest answer rather than a guessed cascade slot.

**A defect this exposed.** `set-toplevel-activated` built its state array from `activated`
alone, so the next focus change would have told a fullscreen client it was not fullscreen.
The array is now recomputed from the compositor's flags by `toplevel-state-array` --
fullscreen, then activated, in the enum's own order -- which is the "complete, never patched"
rule of docs/framework.md §6 applied to a second state.

**Measured (in-process, no card):** five new tests, 586 -> 591, 0 failed.  They record the
configures instead of sending them (`recording-toplevel` and `recording-shell`: D85's
recording-device trick applied to the server's events).  One configure at 512x400 with state
`(2)` and the node at (0,0); unset configures the saved 200x150 with an empty array and spends
the saved size; a focus change keeps `(2 4)` then `(2)`, at the fullscreen size both times;
unset without fullscreen sends nothing; a surface that belongs to no compositor gets no
configure and no claim.

**Measured, headless but end to end** (`/tmp/fullscreen-probe.lisp`, a throwaway probe, not in
the repository): a real `weston-simple-egl -f -o` against an 800x600 headless GL session --
`client 1: surface 13 fullscreen at 800x600`; `configured: 800x600 states (2 4)`; the scene's
draw list is `BUFFER x=0 y=0 w=800 h=600` plus the 16x16 cursor `IMAGE`; output 800x600
scale 1.  So the whole path works on a real client: request, configure, ack, a buffer the
size of the output, at the output's origin.  D97's first clause is now satisfied, not merely
reachable.

**What this does not do.** It has not run on card1, so no `direct=` number exists yet and the
phase-5 sentence is unmeasured until the user's run.  What is unverified is neither the
protocol nor the scene but the card: one opaque dma-buf client buffer covering the screen
still has to be accepted by the primary plane (D96's `IN_FORMATS` check and `ADDFB2`).
It does not centre or border-fill a client that declines to fill the output (the spec allows
both; this asks for the output's size and leaves a small client small, which D97's refusal
list already handles).  It does not
restore the position of a window that was fullscreen before it mapped.  Maximise and minimise
are still recorded no-ops, and a fullscreen configure does not consult the min/max size hints.

**The lesson.** A state array is a claim about the *whole* surface, so it has to be derived
from one place every time.  A configure built from the one field that changed is a stale claim
about every field that did not, and a client cannot tell the difference.
