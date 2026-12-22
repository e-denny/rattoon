# D75 — The repair is the debt minus what the frame will paint

**Date:** 2026-11-28
**Status:** accepted (confirmed on the screen: `frames6.log`)
**Slice:** D74's follow-up, from the confirming run's log

D74 repaired a buffer's debt by copying it out of the other scanout buffer, and the
confirming run showed that this is what stopped the flash.  Its log also showed what the
repair cost: **3426 of frames5's 6676 lines (51%) read `px=46656/1 cpy=46656/1`**.  The
debt is the previous frame's change; on a steady animation the change is the *same* box;
so every frame copied a box and then painted the same box over it.  On a 216x216
animation that is one small quad, but the same rule would copy a whole window on any frame
whose change covers what it owes, and it made the log harder to read than the fix deserves.

**Decision.**

1. **What is copied is what the paint will not cover.**  The repair is `debt \ change`,
   and when the change covers the debt there is no repair at all -- not an empty copy, no
   draw.  This is why the copy cannot happen in the frame *preparer* any more: the
   preparer chooses the buffer and knows the debt, but the change is computed after it,
   from the scene.  The two facts are asked for in one place instead.
2. **The repairer is a third hook, called by `frame-damage`.**  A backend may supply
   `compositor-frame-repairer`, called with the target and the frame's change after the
   change is known and before anything is drawn.  Its answer is **all or nothing**: a
   region means the whole remaining debt was repaired by copying it, NIL means it was not
   offered and the debt is painted as it always was.  All-or-nothing is not a shortcut --
   it is what makes the fallback correct, see the Evidence.
3. **The VT backend installs all three hooks with one call.**  `install-vt-frame-hooks`
   sets the preparer, the presenter and the repairer together, because a compositor given
   two of the three still draws correct frames: it paints the debt instead of copying it.
   The failure mode is silence, so it is made impossible to reach by adding the halves one
   at a time.

**Evidence.**  `vt-frame-repair-region` is a pure function and is tested as one: a 10x10
debt with a 10x5 change leaves the lower 50 pixels (`(0 5 10 5)`), a debt the frame paints
whole leaves nothing, a full frame leaves nothing, an untrustworthy 40x30 buffer leaves the
whole target minus the paint (1100 pixels), and no debt leaves nothing.  The second test
goes through the real hooks: move the pointer to (50,40), draw, then move it back to where
it started, so that this frame's change is exactly the previous frame's -- the debt -- and
assert that the frame paints that band and `compositor-frame-copy` is NIL.  That is the
51% case, as a unit test.  Suite **518 -> 520 tests in nineteen suites**; gate **26
passed, 0 failed, 2 skipped**; parity headless **53**, nested **62**, descriptors `4 -> 4`;
clause 27 **9 checks** and clause 28 **8 checks**, both unchanged and both still exact;
`loaded cl-rattoon`, purity clean.

The bug this slice was told about by an older test, which is the reason to record it: the
first wiring let the *preparer* skip copying when it could not offer one, and the compositor
paint only the change -- so the existing resume test failed with
`(EQ :FULL (OUTPUT-DAMAGE-BOUNDS COMPOSITOR))` returning NIL.  A resume forgets the frame
history because the pixels may not have survived the sleep; the copy declines (the other
buffer is not one frame old); and the frame was then going to paint nothing at all, leaving
whatever was in the buffer on the screen.  Handling the repair where the debt *and* the
change are both known, with an all-or-nothing answer and the old `:FULL` fallback intact,
makes that case what it was: a full repaint.

**Confirmed on the screen.**  The user ran the GPU path on VT 2 again and reported "even
better".  `/tmp/frames6.log` (5464 frames, 92 s) says the rule holds without an exception:

- **Zero frames copied more than their own debt**, and **zero copied with no debt at all**
  -- the subtraction never invents work.  The check that matters is the strongest form:
  of the **2124** frames whose debt *box* equals the change box, **2124 copied nothing**.
- **2250 frames had a debt and copied nothing**, because that frame's own paint covered it:
  the 51% of frames5 that were `px=46656/1 cpy=46656/1` are now `px=46656/1 cpy=empty`.
- Whole-window paints while the client changed only the 216x216 box fell again, **116 ->
  70**, and all 70 are in **one** cluster (`t=19.4..20.7`) -- a window being dragged.
  frames4, before D74, had 449 of them spread through the session.
- 966 frames copied a whole window -- Emacs' whole-window commits repaid by a blit, each
  one a frame that D74's predecessor would have re-composited from Emacs' live buffer.
- The invariants hold **5464/5464** (flip user-data matched, `front` after = the buffer
  drawn), and the animation-only frames -- `px=46656/1` in a 216x216 box -- draw at p50
  **0.10 ms**, p90 0.30, worst 0.9.  The run's slowest frame is 12.5 ms and it is a single
  2.5M-pixel window paint during a drag, with `cpy=empty`: not the repair.

What this does not do: the copy is still outside `draw=` (it happens with the damage
computation, before the timer starts), so the frame log's `draw=` still does not measure all
of a frame's GPU work; it is still one draw per rectangle rather than a scissored blit; and
the translucent-window case is still re-sampled (the per-buffer texture cache is the general
answer).

The lesson: **two facts about a frame's pixels belong in one place.**  "What changed" is
computed from the scene, "what this buffer missed" is recorded by the backend, and a rule
that needs both had been split across two calls -- which is how a correct copy became an
unnecessary one.
