# D108 — The crop is the trigger; the next run tests the fix's own shape

**Date:** 2026-11-29
**Status:** measured the D107 sweep, added the last probe (579 tests, 0 failed); the answer is
the next run's.
**Slice:** direct scanout on the card -- the cursor plane, from "which thing" to "which number"

D107's sweep ran on `card1` (`/tmp/console7.log`) and named one of its three candidates:

    vt: cursor sweep on plane 103: the framebuffer whole accepted; the same framebuffer on
    the primary plane accepted -- the crop is the trigger: the plane takes the picture whole

So the framebuffer is not the problem (a plane that works takes it), the plane is not the
problem (it takes the same framebuffer whole), and the request's `SRC 16x16` out of a
**256x256** framebuffer is.  That is the one thing this framework does on the cursor plane
and on no other: every other plane shows a whole framebuffer.

`cursorerr` still climbs (598 / 899 / 1200 at 5 s intervals) and `direct=0`, so nothing else
in the run changed.

**Why this needed no new insight, only one more probe.**  D107's sweep moved two numbers at
once -- the crop *and* the destination size -- because the whole-framebuffer probe used the
plane's maximum (256x256).  "The crop is the trigger" is therefore true of the pair it
measured, and the remaining question is which half a fix has to change: if a framebuffer the
pointer's own size is accepted whole, the fix is *the framebuffer becomes the pointer*; if it
is refused, the cursor picture itself has a size rule and the crop was a coincidence.

**What landed.** A third probe on the same once-per-scanout refusal path: create a dumb
buffer exactly `SRC-WIDTH x SRC-HEIGHT` (the pointer's size), `ADDFB` it, commit it whole
`TEST_ONLY` on the cursor plane, destroy it.  Never mapped, so no pixel is touched, and
nothing is programmed -- but it is the *shape* a fix would commit, so the run that asks the
question also tests the fix in advance.  One line:

    vt: cursor picture at the pointer's size on plane 103: accepted -- so the framebuffer is
    the pointer: a crop of a larger one is what the plane refuses

Four answers, all named: accepted (the fix's shape works), refused (a small whole picture is
refused too, so the crop was not the only difference), `:not-needed` (the refused request
already showed its whole framebuffer -- nothing left to ask), and `:unknown` (the probe could
not ask; the fix is then not proven in advance).  A buffer created for a probe is destroyed
with it in an `unwind-protect`, so a refused question cannot leak a framebuffer.

**Evidence.** One new test (579 total) covers the four answers.  Suite green; `check-loads`
clean; `drm-gate` unchanged at 55 checks.

**What this does not do.** It does not change how the pointer is drawn: on this card it is
still painted into the scene every frame.  It also says nothing about a *scaled* pointer --
`DRM-CURSOR-PLANE-RECT` writes a destination size larger or smaller than the source when an
output or a client has a buffer scale, and if the plane insists the picture be shown whole
then scaling is refused for the same reason a crop is, which would leave those pointers
composited.  That is a consequence to measure, not to assume.

**The lesson.** A bisection is only as fine as its probes are *shapes somebody would commit*.
The whole-framebuffer probe was a shape no compositor ever sends -- it answered a real
question ("is the framebuffer bad?"), but the useful question was one step further: "is the
framebuffer I *should* be sending good?"
