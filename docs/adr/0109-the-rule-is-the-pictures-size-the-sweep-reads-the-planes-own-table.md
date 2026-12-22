# D109 — The rule is the picture's size; the sweep reads the plane's own table

**Date:** 2026-11-29
**Status:** measured the D108 probe, added the size and scaling sweeps (580 tests, 0 failed);
the table is the next run's answer.
**Slice:** direct scanout on the card -- the cursor plane, from "which number" to "which rule"

D108's probe ran on `card1` (`/tmp/console8.log`) and refused:

    vt: cursor picture at the pointer's size on plane 103: errno 22 (Invalid argument) --
    so the crop is not the only difference: a small whole picture is refused too

With D107's two answers beside it, the three measurements now read:

| framebuffer shown | where | answer |
|---|---|---|
| 256x256 of the cursor buffer, whole | cursor plane 103 | accepted |
| 16x16 of the same buffer (`SRC 16x16`) | cursor plane 103 | **EINVAL** |
| 256x256 of the same buffer, whole | primary plane 68 | accepted |
| a 16x16 framebuffer, whole | cursor plane 103 | **EINVAL** |

So the framebuffer is not the problem, the crop is not the problem, and the picture being
smaller than the plane's maximum *is*: **the cursor plane takes a picture of some size or
sizes between 16x16 and 256x256, and nothing in this code has ever asked which.**  The only
size ever offered whole was the maximum, which the driver names itself with
`DRM_CAP_CURSOR_WIDTH/HEIGHT`, and the stale plane state D107 found -- `SRC 256x256 ->
CRTC 256x256` -- says the last thing to use this plane also used it at full size.

**What landed.** Two more `TEST_ONLY` probes on the same once-per-scanout refusal path,
both asked in the run that prints them and neither programming anything:

  sizes   a whole ARGB8888 picture at 16, 32, 64, 128 and 256 square, plus the pointer's
          own rectangle; each buffer is created for the question, `ADDFB`ed, offered
          whole, and destroyed with the question
  scale   the plane's maximum picture shown at half its size, which is the one thing a
          per-size fix cannot answer: a pointer on a scale-2 output sends a destination
          that is not its source's size, whatever the buffer is

    vt: cursor whole-picture sizes on plane 103: 16x16 refused(22), 32x32 refused(22),
    64x64 accepted, ... -- the smallest whole picture this plane takes is 64x64
    vt: cursor scaling on plane 103: a 256x256 picture shown at 128x128 <answer> -- ...

The maximum is in the table on purpose: it is the control this run is already known to
accept, so a table with no acceptance at all is the table that says the probe is broken
rather than the card.  `:UNKNOWN` is a size the card would not be asked -- a buffer it
would not create is not a picture it refused, and the two must not be read as one.

**Evidence.** One new test replaces D108's (580 total): the table renders refused sizes with
their errno, accepted sizes plainly, names the smallest accepted one, distinguishes "not
asked" from "refused" and keeps a not-asked size out of the minimum; the scaling line says
accepted, refused and not-asked, and what each means for a scaled pointer.  Suite green;
`drm-gate` 55 checks, 0 failed.

**What this does not do.** It still does not put the pointer on the plane, and it does not
prove any particular fix.  What it decides is the *shape* of the fix: if the plane takes
sizes from some floor up, the cursor buffer becomes a square of that class with the pointer
image in the corner and the rest transparent, committed whole and positioned so the hotspot
lands under the pointer -- no crop, no scale, and the plane still owns the pointer.  If the
scaling probe is refused, scaled pointers have to stay composited, which is the honest
outcome and not a defect to hide.

**The lesson.** "Which of these three things is wrong" was the right question three probes
ago, and each answer narrowed the candidates instead of naming the culprit -- because the
culprit was a *number the code never asked about*, and the driver's own capability table was
the place to read it.  Ask the device what it accepts before designing the fix; the
alternative is a fix that changes two numbers and reintroduces the third.
