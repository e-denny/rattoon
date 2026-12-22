# D73 — Only visible change is damage, and a buffer's debt is not a reason to re-sample a client

**Date:** 2026-11-28
**Status:** accepted (the visible-damage half is in; the copy half is the next slice)
**Slice:** the periodic flash on the GPU VT session

The user ran the GPU path twice: Emacs alone, and then an animating `weston-simple-shm`
with a terminal and Emacs on top.  Emacs flashed occasionally in the second and never in
the first.  Two frame logs with the area fields (`/tmp/frames2.log`, 1328 frames;
`/tmp/frames3.log`, 2771) made the difference visible: with Emacs alone the clients'
damage was empty in 835 frames and Emacs's pixels were only ever sampled where Emacs
itself had just committed them; with an animation underneath, **220 frames** in
frames3 painted a whole 806x563 window while the only client change was a 216x216 box
under it, and 17 frames presented with nothing changed at all.

**Decision.**

1. **A client's damage counts only where it can be seen.**  `scene-damage-between`
   intersects each item's own damage with what nothing opaque above it covers -- the same
   subtraction that decides the item's clip, done in the same back-to-front order --
   before that damage becomes the frame's change.  An animation under an opaque window
   then produces *no* change, therefore no debt for the other scanout buffer, therefore
   no frame: the compositor stops flipping sixty times a second to paint pixels nobody
   can see.
2. **Geometry damage is still not culled.**  A rectangle that is painted where it cannot
   be seen costs a composite and is never wrong; culling it is an optimisation with its
   own failure modes (a move that uncovers), and this slice is about correctness.  A
   stacking change is `:FULL` before any of this runs, so order changes never reach the
   culled path.
3. **A buffer's debt should be copied, not recomposed -- and that is the next slice.**
   With two scanout buffers, each buffer repaints what it missed by re-compositing the
   windows from their *live* client buffers.  A window above another client's animation
   is therefore re-sampled at the animation's rate, and Emacs paints in place in a single
   shm buffer (measured earlier: one buffer for 2188 frames), so a sample can catch
   pixels it has not committed: a flash of the window above, one refresh long.  Once (1)
   is in place that repair no longer happens for *invisible* changes, but it still
   happens for visible ones that overlap another window, and the fully correct fix is to
   repair the missed pixels by **copying them from the other scanout buffer** -- which
   holds exactly the frame this one missed, and holds pixels that were, by definition,
   committed.  It is a blit rather than a composite, so it is also cheaper.  That needs a
   copy primitive in the seam and a preparer that says which part of the damage is a
   debt; it is recorded here so the design is not rediscovered.

**Evidence.**  Two new unit tests in `wayland.test.render` state the rule directly: a
fully occluded client change produces **no** frame damage, and a half-occluded one
produces exactly the visible half (`(20 10 10 20)` for an animation at x 10..30 with the
top window covering 0..20).  The suite goes from 513 to **515 tests in nineteen suites**
(`./scripts/run-tests.sh`, PASSED) -- including the older invariants that would catch
over-culling: an opaque window uncovering what it hid still repaints, a moved node still
damages both places, and an incremental frame still equals a full repaint pixel for
pixel (clause 19's scene half).  The gate is **26 passed, 0 failed, 2 skipped**; parity is
unchanged at headless **53** and nested **62** with descriptors `4 -> 4`.  What the fix
should look like in the log: with an animation under a static window, `chg=empty
cli=…` (the animation's own damage is still reported by the client, and now contributes
nothing), `req=empty`, and **no line at all** -- a frame log that stops growing is the
fix's signature.

What this does not do: it has not been confirmed on the screen yet (the confirming run is
`frames4.log` with the same two windows), it does not implement the copy half of (3), and
it does not measure what the culling saves in `draw=` -- the prediction is that frames3's
220 whole-window repairs disappear entirely.

The lesson: **damage is a statement about what a person can see, not about what a client
did.**  Every earlier slice computed damage from client reports and item geometry, and
was right because one window filled the screen; the first session with an animation
*underneath* something turned the difference into a visible defect -- and the log could
only show it once it reported areas instead of bounds.
