# D106 — A refused cursor commit is bisected, not guessed at

**Date:** 2026-11-29
**Status:** added and tested (577 tests, 0 failed); the bisection line is the next run's answer.
**Slice:** direct scanout on the card -- the cursor plane, the last refusal (D105)

D105 cleared every candidate a property list can show and left two that it cannot: an alignment
or size rule amdgpu applies to a cursor framebuffer, or a plane property whose default the DM
check rejects.  Neither is a reading problem -- the request is already complete and printed --
so the next step had to be a measurement that splits the request in half.

**What landed.** On the *first* `DRM-ERROR` from a cursor commit, `DRM-SCANOUT-COMMIT-CURSOR`
(and its dma-buf twin) asks the card the same question twice with `TEST_ONLY`, which runs the
kernel's checks -- formats, sizes, resources -- and programs nothing:

    bare   CRTC_ID and FB_ID, no rectangles
    full   the same, plus both rectangles: the request that was refused

`DRM-SCANOUT-CURSOR-PROBED-P` is set before the probe runs, so the pair is asked once per
scanout rather than once per frame; the refusal repeats every frame and the answer cannot.  The
probe is wrapped in `IGNORE-ERRORS` and the original condition is re-signalled, because a
diagnosis that cannot ask must not cost the frame it was asked about -- the frame still falls
back to a painted pointer, exactly as D102 arranged.

`DRM-TEST-COMMIT` is the piece that had no name before: a commit as a *question*, answering the
kernel's errno instead of signalling it.  `ATOMIC-COMMIT` stays the piece that treats a refusal
as a fault.

**The line, and what each answer means.**

    vt: cursor bisection on plane 103, framebuffer 161: CRTC_ID+FB_ID alone accepted;
    with the rectangles errno 22 (Invalid argument) -- the rectangles are the trigger

Three verdicts, and the third exists because the naive reading of the second is wrong:

| bare | full | verdict |
|---|---|---|
| accepted | refused | the rectangles are the trigger |
| refused | accepted | the bare pair is refused for the size it omits |
| refused | refused | not the rectangles alone: the plane, the framebuffer, or the size the bare pair omits |

A bare pair names an enabled plane with **no size**, and a kernel is entitled to refuse that for
the size it lacks rather than for the pair itself -- so a refused bare probe clears nothing, and
the line says so instead of blaming the framebuffer.

**Evidence.** One new test (577 total) covers all three verdicts and the shape of the line: the
plane and framebuffer are named, an accepted probe prints `accepted` rather than a zero errno, a
refused one carries the kernel's number, and two refusals are not reported as "the rectangles
are the trigger".  `check-loads`: `loaded rattoon`, no libwayland or libwlroots in the image.
`drm-gate`: 55 checks, 0 failed on `card1`.

**What this does not do.** It does not fix the cursor plane, and it changes nothing on the
success path: a commit that works makes no extra ioctl.  It also cannot run headlessly -- the
fake card answers no atomic ioctl at all (D99's gap), so the probe's own two commits are
unproven until the card answers; what is tested is the interpretation of them.

**The lesson.** "Ask the kernel again in a smaller shape" is a cheaper step than any further
reading, and it needed one new idea rather than a new mechanism: a commit whose *failure is the
answer* is not the same call as a commit that must succeed.  Naming that (`DRM-TEST-COMMIT`)
kept the bisection from turning `ATOMIC-COMMIT` into a function with a mode.
