# D358 — Returning to a workspace snaps its layout, and following a move hides the old workspace

**Date:** 2027-01-02
**Status:** accepted; unit checks only, no hardware, VT, GPU or real-client gate.
**Slice:** workspace transition/layout bug fix (`rattoon/src/motion.lisp`,
`rattoon/src/compositor.lisp`, `tests/unit/rattoon.lisp`, `docs/config-and-control.md`).

**Context.**  A user report described workspace 1 with several terminals, one moved to
workspace 2 with a following move (`Super+Shift+...`), workspace 2 showing its single
terminal, and then `Super+1` back to workspace 1 showing overlapping/mis-sized windows
(old positions, new sizes).  Two separate causes were found together.  First, when
`MOVE-WINDOW-TO-WORKSPACE` followed a window through `ASSIGN-CLIENT`, the output
selection changed with `OUTPUT-SELECT` but the old workspace's client nodes were never
hidden; without a full-workspace window on the destination the old clients stayed in
the scene (and the transition still kept them around).  Second, and the visible
overlap: `CAPTURE-VISIBLE-FRAME-RECTS` used a frame's stored
`FRAME-DECORATION-NODES-RECT` as the "where it is now" rectangle even when that frame's
chrome was hidden (its workspace had not been selected).  On returning to workspace 1
after the moved window changed its layout while hidden, `APPLY-LAYOUT` saw the stale
3-stack rectangles as the animation start and started `:LAYOUT-FRAME` animations from
them.  Those animations were at progress zero (the stale rectangle) when
`ANIMATE-WORKSPACE-TRANSITION` captured `new-positions`; when the layout animations
finished first and the workspace transition (same spring duration, started later)
finished second, the workspace transition restored the stale captured positions on top
of the new geometry, leaving clients at their old rows with new sizes and overlapping
their neighbours.

**Decision.**

1. **Hidden chrome geometry is not a layout-animation start.**
   `CAPTURE-VISIBLE-FRAME-RECTS` uses a frame's stored drawn rectangle only when its
   decoration nodes are currently visible; a frame whose chrome is hidden (a workspace
   that was not selected before this pass) falls back to the model's current layout
   rectangle from `SHOWN-FRAMES`.  The old and new rectangles therefore agree for a
   returning workspace and no `:LAYOUT-FRAME` animation is started from geometry nobody
   was looking at.  The workspace transition is the only motion when switching, and its
   captured rest positions are the new layout's positions.
2. **A selection change in `ASSIGN-CLIENT` hides the workspace it leaves.**
   When `ASSIGN-CLIENT` selects a different workspace on the output (a following move, a
   rule placing a launch into a hidden workspace), it calls `SHOW-WORKSPACE previous
   NIL` before `OUTPUT-SELECT`; the normal settle then shows and places the new
   workspace's clients.  A move that stays on the same workspace is unchanged, and
   `SWITCH-WORKSPACE` keeps its animated outgoing visibility (D341, D356).
3. **A regression test covers both.**  `wayland.test.rattoon` adds
   `switching-back-after-moving-a-window-out-snaps-the-new-layout`: four terminals on
   workspace 1, one moved to workspace 2 with follow, the left windows hidden while the
   destination is shown, then `SWITCH-WORKSPACE` back with workspace slide and layout
   animations configured.  It asserts no `:LAYOUT-FRAME` animations start on the switch,
   every returned window's node starts at its new layout row, and that row survives the
   workspace transition finish.

**Consequences.**  Switching back to a workspace whose layout changed while hidden shows
the correct arrangement immediately (apart from the normal slide/fade/reveal transition),
without stale layout animations overlapping windows or being restored over the new
layout by the transition's finish.  A following move also stops leaving the old
workspace's clients drawn underneath the destination.  Existing layout-change animations
inside the selected workspace are unchanged, because their chrome is visible and their
drawn rectangle is still the animation's start; a frame hidden by a maximized or
fullscreen sibling likewise snaps rather than animating from an undrawn rectangle.

**Evidence.**  Targeted `./scripts/run-tests.sh rattoon`: **1 suite, 462 tests, 0 failed,
0 skipped — PASSED**.  Full suite: **62 suites, 1981 tests, 0 failed, 0 skipped —
PASSED**.  `./scripts/check-loads.sh` loads all six systems with
`purity: no libwayland or libwlroots in the image`; `./scripts/purity-check.sh` reports
`purity: ok`; `git diff --check` is clean.  No hardware, VT, GPU or real-client gate
was run.
