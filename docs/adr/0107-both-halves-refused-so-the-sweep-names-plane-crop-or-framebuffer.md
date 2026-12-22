# D107 — Both halves refused, so the sweep names plane, crop or framebuffer

**Date:** 2026-11-29
**Status:** measured the D106 answer, added the second-order bisection (578 tests, 0 failed);
the sweep's answer is the next run's.
**Slice:** direct scanout on the card -- the cursor plane, narrowed to three candidates

D106's bisection ran on `card1` (`/tmp/console6.log`) and answered **errno 22 for both
shapes**:

    vt: the cursor bisection on plane 103, framebuffer 162: CRTC_ID+FB_ID alone errno 22
    (Invalid argument); with the rectangles errno 22 (Invalid argument) -- not the
    rectangles alone: the plane, the framebuffer, or the size the bare pair omits

That is the verdict D106 wrote a line for: a bare pair names an enabled plane with no
size, so its refusal may be about the size it omits rather than about the pair, and the
line declines to blame the framebuffer.  1138 refusals a run, `cursorerr=1` logged once,
`direct=0`.

**Two facts from the card that the property trail could not show** (`/tmp` probe, no master,
script deleted by design -- it is a probe, not a gate):

| | primary plane 68 | cursor plane 103 |
|---|---|---|
| `IN_FORMATS` | 320 octets: 20 formats, 9 modifiers, LINEAR (0) explicit | 56 octets: **1 format (ARGB8888), 1 modifier (LINEAR)** |
| properties | + `rotation`, `COLOR_ENCODING`, `COLOR_RANGE`, three-value blend | **no `rotation`, no `alpha`**; blend has one value (pre-multiplied) |
| state at rest | — | `FB_ID=0 CRTC_ID=0` but `CRTC_X=554 CRTC_Y=2037 CRTC_W=256 CRTC_H=256` |

The last row is worth keeping: a disabled plane keeps its last rectangles, so a commit
that names all ten properties is the only safe kind (D83 already learned the other half
of that).

The middle row is the one that costs money: the cursor plane's picture is a single size
the driver names with `DRM_CAP_CURSOR_WIDTH/HEIGHT` -- **256x256 here** -- and this code
creates the plane's buffer at that size and then commits `SRC 16x16` out of it.  Every
other plane in this framework shows a *whole* framebuffer; the cursor plane is the only
one asked to crop, and it is the only commit the card refuses.  vkms taking the same
request (D83) is exactly what a driver without hardware cursor cropping rules would do.

**What landed.** The refusal now runs a second sweep, once, after the two shapes:

    whole    the same framebuffer at its own size (256x256) on the cursor plane
    primary  the same framebuffer, whole, on the primary plane -- which this run accepts

Between them the three candidates that differ from a working commit separate:

| whole | primary | verdict |
|---|---|---|
| accepted | — | the crop is the trigger: the plane takes the picture whole |
| refused | accepted | the plane refuses this framebuffer; the framebuffer itself is accepted |
| refused | refused | the framebuffer itself: format, layout or size |
| not asked | — | the sweep could not ask both questions, so nothing is cleared |

All four are `TEST_ONLY`; nothing is programmed, and the frame still falls back to a
painted pointer.  A probe that cannot ask answers `:unknown` rather than `NIL`, because
`NIL` here means *the kernel accepted it* and a silent failure must not read as an
acceptance.

**Evidence.** One new test (578 total) covers all four verdicts, including the `:unknown`
case.  Suite green; `drm-gate` unchanged at 55 checks.

**What this does not do.** It does not fix the cursor plane, and it does not test the
modifier.  The framebuffer comes from legacy `ADDFB`, which carries no modifier array at
all -- every source that could say what the kernel stores reads *linear*, and the cursor
plane lists linear, but `GETFB2` (the ioctl that would say it outright) is not in this
FFI, so "the layout is fine" is a reading here, not a measurement.  The sweep's
`primary` probe is what tests it by consequence: if a working plane takes this
framebuffer, the layout is not what the cursor plane is objecting to.

**The lesson.** A bisection that only splits one request tells you which half of that
request is wrong only if the two halves are both *valid shapes*.  `CRTC_ID`+`FB_ID` alone
is not a valid shape of any plane, so the split was one probe short of useful, and the
probe that was missing compared the refused request against the commit this run already
knows the card accepts.
