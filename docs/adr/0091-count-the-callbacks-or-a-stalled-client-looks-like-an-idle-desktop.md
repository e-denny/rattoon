# D91 — Count the callbacks, or a stalled client looks like an idle desktop

**Date:** 2026-11-29
**Status:** accepted and tested: 561 tests, 0 failed. The defect it exists to see is still
open.
**Slice:** phase 4, exit-gate item 2 -- instrumenting D86's second open defect

D86 records the defect as `frames=483 flips=20` after a switch back, with the screen stale
until something modesets. Those two numbers say a compositor prepared frames nobody saw; they
cannot say *why*, and the two possible whys want opposite fixes:

1. the compositor had nothing to show -- damage empty, so it flipped nothing, which is correct
   behaviour on an idle screen; or
2. a client was never told to draw again -- its frame callback was not fired, so it holds its
   buffer and damages nothing, forever. `FDS`, `FRAMES` and `FLIPS` then look exactly as
   they do for an idle desktop, and the screen shows the last frame that was presented.

`RENDER-FRAME` fires callbacks for every surface in `DRAWN`, and `SCENE-RENDER-ITEMS` returns
a surface whether or not its clip survived the damage ("an item with an empty clip is not
drawn at all -- but its surface is still returned", D25/D48). So case 2 should not be
possible, which is exactly why the walk needs to be able to say it did not happen rather than
assume it: the only reason the last two switch-path defects were found is that a number was
counted twice (D84's `lost=`, D86's `seat=`), and a defect nobody counted is a defect the
soak calls a plateau.

**The counter.** `COMPOSITOR-PRESENTED-COUNT` counts frame callbacks handed to clients, on the
compositor and cumulative, and the statistics line carries it:

    tinywl: stats ... frames=483 partial=... cb=483 flips=20 sequence=483 ...

omitted when the compositor has never presented a surface, the way `flips` is. A walk reads
it against the other two: `cb` climbing with `frames` and a stalled `flips` means the
compositor did its part and the pixels were the same -- case 1, and the stale screen is
somebody else's problem; `cb` stalled beside `flips` means a client is holding a buffer and
waiting, which is case 2 and points at the callback path.

It is the compositor's count and not a per-client one on purpose: one number that must
advance is enough to tell "the compositor is stuck" from "a client is", and per-client
accounting is what `TINYWL_FRAME_LOG` is for once the class is known.

**Evidence.** One new test (561 total, 0 failed): with one mapped client surface, frame 1
paints full, frame 2 repairs the fresh buffer by a copy and flips, frame 3 has nothing to
show and presents nothing -- and all three fire the client's callback, so the counter reads 3
while `flips` reads 2. That is the property this field is measured against. The statistics
line's shape is tested too: `cb=` appears with a count and is absent, not zero, when the
compositor has presented nothing.

**What this does not do.** It does not fix the stall and does not sign off gate item 2. It
also does not claim a callback is what *causes* the stall: the walk decides between the two
cases above, and the fix follows the evidence. It does not replace the frame log, which is
still the tool for a single frame's detail.

**The lesson.** A statistics line is a set of parties, and a party that has to keep moving
needs its own number. "Nothing changed" is the honest reading of zero damage and the wrong
reading of a stuck client, and no amount of soaking tells them apart.
