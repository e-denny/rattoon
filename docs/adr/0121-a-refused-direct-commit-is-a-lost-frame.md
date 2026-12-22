# D121 — A refused direct commit is a lost frame

**Date:** 2026-11-30
**Status:** implemented and tested; the card run D120 asks for is the first that can reach it.
**Slice:** the same lesson as D119, one call further along

D119 made a refused *import* a composited frame.  The call after it had the same shape: the
direct presenter is

    (drm-scanout-present-framebuffer (vt-output-scanout output) framebuffer)

and a `drm-error` from it left the presenter, the frame loop and the session.  Reaching it is
the whole point of D120 -- naming a client's tiled framebuffer is exactly the case where the
frame was accepted and the flip may not be -- so it was guarded before handing over a run.

**What it does now:** a direct flip that fails is a lost frame (`lost=` grows, the screen keeps
the frame before it), the output forgets what its own buffers hold (the same rule any lost frame
gets, D84), and:

- not-master or a completion that never came is the VT-switch case and is *not* remembered --
  the same frame is tried again after the switch;
- any other refusal remembers the *buffer* (`vt-output-direct-refused`), releases its
  framebuffer, and says why once: `vt: no direct scanout (commit): <the card's words>`.  The
  next frame composites instead of retrying a commit the card has already refused, which on a
  30 fps screen is thirty refusals a second; the next buffer the client commits is a fresh
  question.

**Measured (in-process, no card):** 600 -> 601 tests, 0 failed.  A recording card that refuses
one flip: the frame is `:lost`, not direct, `:commit` is the recorded reason, the buffer is
remembered, the next frame composites and is shown, and the log carries one `(commit)` line.
`check-loads`, purity and `drm-gate` (55 checks) unchanged.

**What this does not do.**  It has not happened on a real card yet -- it is the guard for the
run D120 asks for, not a measured refusal.  It does not retry a remembered buffer, so a card
whose refusal was transient leaves that buffer composited until the client commits another one.
It does not distinguish a tiled-layout refusal from a scaling-limit refusal; both are the card's
words in one line, which is what a person needs to tell them apart.

**The lesson.**  A frame in flight has three points of failure -- import, framebuffer, commit --
and "the plane accepted the buffer" is said at the first, not the third.  Guarding one and not
the next is how a compositor stops being a compositor at the moment its picture finally works.
