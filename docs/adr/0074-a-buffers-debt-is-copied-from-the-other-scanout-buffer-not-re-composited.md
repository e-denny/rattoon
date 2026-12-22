# D74 — A buffer's debt is copied from the other scanout buffer, not re-composited

**Date:** 2026-11-28
**Status:** accepted (confirmed on the screen: `frames5.log`)
**Slice:** D73's second half — the periodic flash's other half

D73 stopped *invisible* client change from becoming a frame's change, and predicted the
confirming run would show no line at all while an animation was covered.  The user ran it
(`/tmp/frames4.log`, 155 s, 9278 frames, the build at `3747bf6`) and reported a flash
during startup and resizing, then none -- and then, after closing and restarting Emacs,
"occasional flashes well after start up, looking like the original problem".  The log says
exactly what D73 said was still there: whole-window change from the compositor's inference
happened in four clusters, all at window-map moments, so D73's half held; but the *debt*
was still repaired by re-compositing.  In the second Emacs session (27 s) Emacs committed
its whole 3005x1659 window 18 times and the compositor re-sampled that window from Emacs'
live shm buffer **75 times** -- 47 of them after the restart burst -- against 15 in the
first session's idle 30 s.  Emacs paints in place in a single buffer, so a sample taken
between two of its paints is a half-painted window on screen for one refresh.

**Decision.**

1. **The other scanout buffer holds the frame this one missed, and it is copied.**  Two
   buffers alternate, so when buffer B is about to be drawn, buffer A holds frame N-1: the
   exact frame B lacks, with pixels that were committed when they were painted.  B's debt
   is therefore repaired by a **copy** from A, not by compositing the windows again -- so
   the repair reads no client buffer at all.  With D73 in place this closes the class for
   opaque stacks: a frame's damage never includes a region a window covers, so a client is
   sampled only just after its own commit, which is the one moment its pixels are
   guaranteed to be settled.
2. **The copy is a seam primitive, because both renderers must do it.**  `copy-target-region`
   takes a region of one target to the same place in another, as SRC, not OVER.  pixman
   composites with `pixman_image_composite32` and `PIXMAN_OP_SRC`; GLES2 has no
   `glBlitFramebuffer` (it is GLES3) and needs none -- the renderer already draws a texture
   into a rectangle, and the copy is that draw with the quad built the other way up
   (`:flip-y nil`, texture coordinates 0..1), so destination row *R* samples source row *R*.
   That is not a style choice: a *target's* row 0 is not a *buffer's* row 0 (an owned
   target's row 0 is the frame's bottom, a dma-buf target's is its top, D71), and reusing
   the buffer path draws the copy upside down -- measured, see the Evidence.  A pair that
   disagrees about `target-flip-y` answers NIL and the caller paints instead.
3. **It is offered only when it is certainly right.**  The copy happens when the other
   buffer's recorded frame is exactly the frame being drawn minus one and its target still
   exists.  Both are false on the first frame, after a disable, and whenever a frame was
   skipped; then the backend returns NIL and the compositor paints, which is slower and
   always correct.  A debt of `:full` is copied whole, because the whole of a one-frame-old
   buffer *is* the frame.
4. **The preparer answers three values and the log gains `cpy=`.**  The frame preparer now
   returns the target, what must still be painted (the debt minus what was copied), and
   what it copied.  The compositor keeps that third fact as `COMPOSITOR-FRAME-COPY` -- a
   frame can change nothing, paint nothing, and still have copied a frame's worth of
   pixels, and it must still be presented -- and the frame line prints `cpy=<area>/<rects>`
   beside `px=`, so the next console run can show a repair that read no client.

**Evidence.**  `copy-target-region` is implemented and pinned in both renderers.  A new
unit test copies two regions between pixman targets and asserts the pixels inside are the
source's and the pixels beside them are not (SRC, not OVER), and the recording renderer
gains the method so "every drawing call reaches the renderer's own method" still holds
across the seam.  Clause 27 gains a seventh case: a frame repaired by a copy with a
translucent veil painted over the copied pixels, compared against the same frame painted
whole -- **9 checks, 0 failed**, on both renderers and against each other.  That case caught
the orientation bug: reusing `draw-texture` gave `3408 of 43200 bytes differ`, first at
pixel 968 — the top-left corner of the green rectangle reading background — which is a
vertical flip and is now `:flip-y nil` with a comment saying why.  Clause 28 gains the
imported pair ("one scanout target copies into another", and the copy is
**11520 pixels equal** in the mapping): **8 checks, 0 failed**.  The VT path's own tests
changed contract where the old ones asserted the *paint*: the second frame no longer paints
the fresh buffer but copies it, and the test now compares **every pixel** of the copy
against the buffer it came from rather than counting frames; a second test takes a debt that
is a region (the pointer band) and asserts the next frame copies exactly that band, paints
nothing, and lands the same pixels.  Suite **515 -> 518 tests in nineteen suites**, gate
**26 passed, 0 failed, 2 skipped**, parity unchanged at headless **53** and nested **62**
with descriptors `4 -> 4`, `loaded cl-rattoon`, purity clean.

**Confirmed on the screen.**  The user ran the GPU path on VT 2 with an animating
`weston-simple-shm`, a terminal and Emacs, and reported "looks much better";
`/tmp/frames5.log` (6676 frames, 112 s) says what changed.  Frames that *painted* a whole
window while the client changed only the 216x216 box fell from **449** in frames4 (2.9/s)
to **116** (1.0/s), and all 116 are in **two clusters** -- `t=21.6..22.8` and
`68.4..69.9`, a window being dragged and resized, where the frame's change really is the
whole window and geometry damage is not culled by design.  Nothing periodic is left.
**670** frames copied a whole window instead of re-compositing it.  The invariants hold
**6676/6676** (flip user-data matched, `front` after = the buffer drawn), no frame was
presented with `chg=empty` and `req=empty`, and `wait` p50 is 14.8 ms with `gap` p50 16.7
-- the vblank arithmetic is untouched.  The log also shows the cost this slice did not
optimise: **3426 frames (51%) have `px=46656/1 cpy=46656/1`**, the animation's own box
copied and then painted, because the debt is the previous frame's change and the change is
the same box.  That is one small quad and it does not appear in `draw=` at all (the copy
runs in the preparer, before the timer starts), which is itself worth knowing: `draw=` no
longer measures all of a frame's GPU work.  The fix is an ordering change -- copy
`debt \ change`, once the change is known -- and is the next slice.

What this does not do: a *translucent* window above another client's visible change
is still re-sampled, because its change is visible and it must be composited from
something -- the general answer is the per-buffer texture cache, which snapshots a
buffer at commit; the copy is one draw per rectangle rather than a scissored blit; and
the copy is **unconditional**, so on the steady animation the frame both copies and
paints the same box, which is 51% of frames5's lines (see the confirming run above).

The lesson: **a repair must not read the thing it is repairing *from*.**  D73 removed the
reason to re-sample a window for an invisible change; the remaining reason was the
compositor's own bookkeeping, and the buffer next door already held the answer.
