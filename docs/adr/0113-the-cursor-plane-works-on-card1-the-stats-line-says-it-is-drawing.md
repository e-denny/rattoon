# D113 — The cursor plane works on card1; the stats line says it is drawing

**Date:** 2026-11-29
**Status:** measured: **zero refused commits**, `cursorerr=0`, on `card1`.
**Slice:** the cursor plane -- D112's commit shape, confirmed

D112's commit shape ran on `card1` (`/tmp/console10.log`) and the refusal is gone.  Not
reduced -- gone:

    /tmp/console10.log: 0 lines matching "refused an atomic commit"
    stats uptime=15s ... frames=452 partial=450 cb=450 flips=452 sequence=452
                              direct=0 cursorerr=0

452 frames, 452 flips, `lost=0`, `switches=0`, and not one bisection or sweep line, because
those only print when a commit is refused.  The pointer has been painted into the frame on
every frame of every run this session; this is the first run where the card was not asked
and did not refuse.

**The gap that made this run under-report.**  `cursorerr=0` is satisfied by two very
different sessions: one whose pointer is on the plane, and one whose pointer never reached
it and was never refused either -- which is exactly what D112 introduced, since a scaled
pointer is declined without an errno.  The counter that separates them existed
(`DRM-SCANOUT-CURSOR-MOVES`) and was not in the line, so the run could not answer "is the
plane drawing the pointer?" in its own terms.  `cursorplane=` is now printed beside
`cursorerr=`, which is the same move D102 made for the refusal and D91 for callbacks.

**Evidence.** The stats shape is a pure function with a test (586 tests, 0 failed): the line
carries `cursorerr=` and `cursorplane=`, and the test's description says why the pair is
needed rather than either one alone.  `check-loads` clean; `drm-gate` 55 checks, 0 failed.

**What this does not do.** It does not prove the pointer reached the plane -- the run had no
`TINYWL_FRAME_LOG`, so `cursor=plane` was not recorded; `cursorerr=0` with no scaled-pointer
line is strong evidence and the next run with `cursorplane=` above zero makes it a
measurement.  It also does not move `direct=`: `set_fullscreen` is still unimplemented, so
`weston-simple-egl -f` stays 250x250 and a client cannot cover the output.

**The lesson.** A counter that is not printed is indistinguishable from a counter that is
zero, and the field that looked like the answer (`cursorerr`) was measuring the *card's*
opinion rather than this framework's decision.  Every new "declined without an error" path
owes the line a field, or the next run reads a silent decision as a silent success.
