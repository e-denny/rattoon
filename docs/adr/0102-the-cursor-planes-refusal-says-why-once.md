# D102 — The cursor plane's refusal says why, once

**Date:** 2026-11-29
**Status:** added and tested (574 tests, 0 failed); the reason itself is the next run's answer.
**Slice:** the hardware attempt at direct scanout (D98/D101) -- the pointer never reached a plane

D101's line answered half the question.  On `card1` the first program of the screen is refused
with `EINVAL` and falls back to legacy; a cable-change reprogram then succeeds atomically.  But
the frame log from the same run says `cursor=frame` on **all 645 frames**, including the ones
after that atomic reprogram -- so the cursor plane is either absent or refusing, and it has been
refusing silently since D83.

`VT-OUTPUT-SYNC-CURSOR` catches a `DRM-ERROR`, counts it in `VT-OUTPUT-CURSOR-ERRORS`, hides the
plane best-effort and answers `:SCENE` so the frame paints the pointer -- which is the right
behaviour (a refused pointer must not cost a session) and the wrong evidence, because the counted
refusal was never printed and never in the statistics line.  So "the pointer is composited" had
three possible causes with no way to tell them apart: no plane at all, a plane the kernel refuses,
or an image the plane cannot sample.

**What landed.** The first refusal is logged with its condition text, and the statistics line
carries `cursorerr=` beside `direct=`:

    tinywl: stats ... direct=0 cursorerr=17 seat=10 input=9 ...

One line and one field, both cheap in a run that happens anyway.  A non-zero `cursorerr` with
`cursor=frame` means the plane exists and will not take the pointer -- a planeless screen would
stay at 0 -- and the logged condition names which property or rectangle the kernel objected to.

**What this does not do.** It does not fix the cursor plane, and it does not fix the `EINVAL` on
first program, which is the bigger of the two: with no atomic path there is no plane list, no
`IN_FORMATS` and therefore no direct scanout at all, whatever the pointer does.  Both are
diagnosed on the next run rather than guessed at here.

**The lesson.** A refusal that is caught, counted and not printed is a counter nobody reads. D84
learned this for lost frames (`lost=` in the stats line), D90 for closed descriptors
(`seatclosed=`), D91 for callbacks (`cb=`) -- and the cursor plane, written in the same decision
that established the pattern (D83), was the one place the pattern was not finished.
