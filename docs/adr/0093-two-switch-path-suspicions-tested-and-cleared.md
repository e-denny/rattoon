# D93 — Two switch-path suspicions, tested and cleared

**Date:** 2026-11-29
**Status:** open question narrowed, not answered: the stall is not in the path the suite can
model.
**Slice:** phase 4 -- chasing D86's unexplained `frames=483 flips=20`

D92's walk did not reproduce the stall, so the next step was to stop reading the same code and
test the two mechanisms reading had suggested. Both are now ruled out by a test each.

**1. A client that commits while the screen is away.** The scenario in one test: two frames with
a mapped client surface (both scanout buffers painted), the seat disabled with the client's
frame callback pending, the client redraws and commits *during* the window, the seat enabled
again, three frames rendered. The result: two flips, three callbacks, and the pixels the client
committed while away are the pixels on the screen. The third frame legitimately presents nothing
-- the first frame after an enable paints whole into a fresh buffer, the second repairs the other
fresh buffer by copying it, and the third has nothing left to show. That the third frame does
*not* flip is the exact case the statistics line cannot tell from a stall, which is why D91
counts callbacks; here the callbacks keep coming, so the client is not stuck.

**2. The kernel's re-probe after our own modeset.** This was the one path the card takes that the
fake did not: every switch back in D92's walk logged one cable change and reprogrammed the screen
(`cables=` +1 per cycle), which means the poll compared its key against a connector that the
kernel had re-read *after* our program call. That makes "enable an output that already has a
screen" the ordinary path at a switch back, and an enable that replaced a live scanout without
closing it would be a CRTC's saved state and a set of framebuffers nobody would ever destroy. It
does not: the test reprograms a live screen and finds the old scanout closed, its framebuffers
returned to the card, and the new mode programmed. No leak, and no stall.

**What is left.** The parts of the machine the suite does not have: a real client process that
blocks in the protocol rather than being simulated, and a real flip that can be *lost* (D84's
EACCES race) with a real vblank behind it. Both are cheap to give it on the card, so the next
step is a harder walk rather than more code: `/tmp/vt-stall.sh` (eight cycles, twenty seconds
away each, `--stats 2`, `TINYWL_FRAME_LOG` on, `weston-simple-shm` animating) and
`/tmp/analyse-walk.py`, which reads the log one enabled window at a time -- `sequence - flips`
should stay 0 or 1 inside a window and `cb - frames` should stay constant, and growth in either
is the answer.

**Evidence.** Two new tests, 563 total, 0 failed. Neither test is decoration: the first is the
defect's own scenario as faithfully as a fake card can stage it, and the second pins the
reprogram path that the card takes once per switch and that nothing had asserted before.

**What this does not do.** It does not explain `frames=483 flips=20`, and it does not say the
stall is gone. It removes two candidates, which is worth exactly what a removal is worth: the
next attempt must involve the client process and the flip path, not the compositor's bookkeeping.

**The lesson.** "Not reproducible in the model" is a result. It says the answer lives in the part
of the machine the model does not contain -- a real process that can block, a vblank that can
refuse -- and that is a shorter list than the code was.
