# D122 — Direct scanout engages, and the card will not flip back

**Date:** 2026-11-30
**Status:** `direct=` left zero on card1 -- **direct scanout works** -- and the screen then froze
on the client's buffer because every later commit was refused.  Recovery added; the next run
says whether a modeset is enough.
**Slice:** the first run that engaged, and what it did to the screen

`/tmp/console16.log`, `/tmp/frames16.log`, the D118-D121 command.  Three frames in:

    vt-frame f=3 ... cli=0,0,3840,2160 ... flip=ud=3/3 ... cursor=plane direct=t

**Direct scanout engaged on card1**: a fullscreen Vulkan client's dma-buf, named to the primary
plane with its modifier, flipped and retired.  D97's sentence, measured.

Then frame 4, and every frame after it, for 4552 frames:

    vt-frame f=4 ... flip=lost
    vt: the card refused an atomic commit (errno 22); it named: 68/plane FB_ID=161

The trail says it is *our own* flip -- one plane property, `FB_ID`, a buffer of ours -- and the
card refused it.  The composited frames kept being drawn into buffer 0 and never shown, so the
screen stayed on the client's buffer (the "sleep" a person sees is a screen not updating), the
statistics read `flips=3 lost=4549`, and after ~20 s the seat took the screen away
(`switches=1`); the teardown's own restore hit the same EINVAL.  The session did not crash; it
*stopped* when the screen was gone, and the refusal that ended it was the last of 4552.

**What is certain:** the request that was refused is one our own earlier frames made
successfully (a flip of a dumb buffer to the primary plane) -- 160 refused once, then 161,
then the client's 166 -- and it stopped being acceptable the moment a *client's tiled*
framebuffer had been on the plane.  The leading explanation is that amdgpu will not cross
between a tiled client framebuffer and our linear one on a flip, because the plane's tiling
state is part of what a flips-only commit may not change.

**What changed (D122):**

- a refused **composited** flip is repaired with `SETCRTC` -- the same picture by a call that
  is allowed to reprogram the timing -- at most `+SCREEN-RECOVERY-LIMIT+` (3) times per run,
  and the repair's line carries the layout the screen had been showing, so the tiling question
  is answerable from the log;
- a flip that still refuses after the repair is a **lost frame** with one logged line
  (`vt: the screen refused a frame: ...`), never an error out of the frame loop -- the same
  rule D119 and D121 established for the import and the direct commit;
- a refused flip no longer ends a session: 4552 refusals became one line and a still-running
  compositor in the test that models this.

**Measured (in-process, no card):** 601 -> 603 tests, 0 failed.  A recording card whose flip is
refused until a modeset: the frame reaches the screen after one `SETCRTC`, the line says so,
and a card whose modeset does not help gets three attempts, five lost frames and exactly one
"the screen refused a frame" line.  `check-loads`, purity and `drm-gate` (55 checks) unchanged.

**What this does not do.**  It does not know *why* the card refused the flip -- the modeset is a
repair and a probe, not a diagnosis, and the next run's line will say whether it worked.  It
does not make `direct=` keep climbing: if the card cannot flip back, the screen is repaired and
the next direct frame may engage and freeze it again; that oscillation is visible in `lost=` and
would be the next decision.  It does not touch the cursor plane's refusals (`103/plane` in the
same run), which are the same refusal seen on the plane the pointer uses.

**The lesson.**  "Direct scanout engages" and "direct scanout is usable" are two measurements,
and the gap between them is the flip *back*.  A gate that read `direct=1` and stopped would
have called this a success while the screen was frozen.
