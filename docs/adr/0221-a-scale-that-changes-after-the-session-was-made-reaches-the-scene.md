# D221 — A scale that changes after the session was made reaches the scene

**What was wrong.**  A nested session is born at scale 1 and adopts its parent's density
after its first roundtrip (`ADOPT-PARENT-SCALE`, in the nested backend's uncommitted
scale work): `(setf (COMPOSITOR-SCALE ...) 2)`.  That setter wrote
`(OUTPUT-SCALE (compositor-primary-output ...))` and nothing else, and the *scene* keeps
its own copy of the same number -- the one every caller that does not pass `:scale`
explicitly converts layout coordinates into device pixels with.  So the session's output
said 2 and its scene said 1.  The frame loop passes `:scale (output-scale output)` for
every draw list, which is why the picture was right and the bug stayed invisible; but
everything that falls back to `SCENE-SCALE` -- the background region when it is asked for
the whole scene instead of one output's rectangle, `SNAPSHOT-SURFACE`'s copy of a window,
the switcher's thumbnails, a hit test -- converted at the wrong density.  Found by
reading the state of the session the previous decision was diagnosed in: `:OUTPUT (1264
1386 2) :SCENE-SCALE 1 :TARGET (2528 2772)`.

**The fix.**  Two changes, one rule: the scene's scale *is* the primary output's scale.

- `SET-OUTPUT-SCALE` sets the scene's scale when the output it changes is the primary
  one.  That is the function that means "this screen's density changed", and it already
  forgets the frame history and rebuilds a target the framework owns, because a buffer
  painted at one density cannot be partly repainted at another; the scene's number
  belongs in that list.
- `(SETF COMPOSITOR-SCALE)` calls `SET-OUTPUT-SCALE` instead of poking the slot, so the
  adoption path gets all of it -- the scene's number, the target, the wl_output event and
  the full repaint -- and cannot diverge again.  It returns the value, as a setter should.

**Evidence.**  `a-scale-that-changes-after-the-session-was-made-reaches-the-scene` in
`wayland.test.render`: a compositor made at scale 1, `(setf (CF:COMPOSITOR-SCALE c) 2)`,
then the output's layout width (unchanged), its device width (doubled), the scene's scale
(2), and a rectangle at layout (10,10) whose first device pixel is (20,20).  Without the
fix the scene's assertion is the one that fails -- the pixel assertion passes either way,
which is exactly why the bug went unnoticed.  End to end on this machine: a nested session
inside a scale-2 parent now reports `output scale 2, scene scale 2, target 2528x2772,
output 1264x1386`; before the fix the same log line said 1.  Suite: 43 suites / 1366
tests green.

**Not in this slice.**  A *second* screen at a different density still has no scale of its
own in the scene: one scene carries one number and each output's draw is given its own
`SCALE`, so a split-density desktop works for drawing and not for a caller that asks the
scene.  Giving the scene a scale per output is a bigger change than this bug; it is
recorded here as the shape the next one would take.  The lesson: **a number that exists
twice has to be changed in one place.**
