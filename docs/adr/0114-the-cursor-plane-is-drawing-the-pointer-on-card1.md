# D114 — The cursor plane is drawing the pointer on card1

**Date:** 2026-11-29
**Status:** measured and confirmed: `cursor=plane` on 641 of 641 frames, 0 refusals.
**Slice:** the cursor plane -- the arc D83 opened, closed

D113 measured `cursorerr=0` and could not say whether the pointer was on the plane or merely
never refused.  The run that answers it (`/tmp/console11.log`, `/tmp/frames11.log`) had the
frame log on:

    cursor=plane                     641 of 641 frames
    direct=0 cursorerr=0 cursorplane=602 .. 451     (two stats lines, same run)
    "refused an atomic commit"        0 lines

So the plane is not merely tolerated -- it is the thing drawing the pointer, on every frame,
with a real GPU client on screen (`cli=0,0,250,250` on 638 frames, `weston-simple-egl`'s
250x250 surface, disconnected at the end of the run).

**What it took, in order**, because the sequence is the point rather than any one change:

| decision | what it established |
|---|---|
| D101 | which path the screen took -- the first line that made "atomic" visible at all |
| D102 | the pointer refusal was counted and printed, not just caught |
| D103 | a refused commit printed its request: the only evidence EINVAL leaves |
| D104 | the CRTC the connector is already on -- the atomic modeset started working |
| D106-D110 | four probes: both halves refused, the plane and the framebuffer cleared, 64x64 and up accepted, **the picture's size is the rule** |
| D111 | the cursor path became testable, and a hidden client pointer stopped sticking |
| D112 | the commit shows the **whole buffer** at its own size |
| D113 | `cursorplane=` beside `cursorerr=`, so "drawing" and "not refused" are different lines |
| D114 | 641 of 641 frames on the plane, on the card |

**What this does not do.** It does not make `direct=` non-zero: `set_fullscreen` is still a
no-op, so a client cannot cover the output and direct scanout has nothing to engage on.  It
does not scale: a scale-2 output or a buffer-scale 2 pointer stays composited (D112), which
the measured scaling in D110 makes fixable rather than blocked.  It does not shrink the
cursor buffer below the plane's maximum, so 240x240 of a 256x256 picture is cleared and
scanned for every pointer.  And the D86 stall is still unexplained; nothing here bears on it.

**The lesson.** This was nine decisions for a feature that had "worked" since D83, and only
one of them changed behaviour: the rest made the truth readable.  A defect that a person can
see (a pointer) and a log cannot describe will survive every rewrite of the code that owns
it, because there is nothing to fail.
