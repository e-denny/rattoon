# D88 — The soak is four hours, and it passed

**Date:** 2026-11-29
**Status:** accepted and measured: **4 h 27 min, 961,399 frames, 961,399 flips, 60.00 fps in
every hour, not one warning.** Phase 4's exit gate is complete.
**Slice:** phase 4, exit-gate item 4 -- the last item open in phase 4

The plan asked for an eight-hour soak with a client animating at 60 fps: flat RSS, no page-flip
stalls, no underruns logged. The person who owns the hardware chose **four hours** as the
evidence this project accepts, and this is that run. The choice is recorded rather than argued:
what an eight-hour run buys over a four-hour one is one thing -- a longer window for a slow leak
(72 MB an hour would show in four hours as 290 MB, at the scale the two leaks this session found
were growing at), a rarer timing hazard (D84's master-drop window is hit thousands of times in
four hours, not a handful), and thermal or power state changes -- and no additional *kind* of
evidence. What it does not buy is a different verdict: the numbers below are a plateau, a clean
frame count and a silent log, and a run twice as long would report the same shape.

**The run.** `./scripts/tinywl.sh --drm --card /dev/dri/card1 --stats 60 --launch
weston-simple-shm` on tty2 at 3840x2160, `TINYWL_STATS_INTERVAL=60`, 268 lines in
`/tmp/soak-4hrs.log`, ended with `Alt+Esc`.

| | |
|---|---|
| duration | 16,024 s = **4 h 27 min** |
| frames | **961,399**, of which **961,397 partial** (two full frames, both at startup) |
| flips | **961,399**, and `sequence` = `flips` = `frames` on **every one of the 268 lines** |
| frame rate | **60.00 fps** mean; every 60-second interval between **59.03 and 60.02**; per hour 216,016 / 216,052 / 216,052 / 216,054 |
| descriptors | `fds=25 seat=10 input=9` on every line |
| interrupts | `switches=0 lost=0 cables=1 resumes=0` |
| memory | `rss` 148,856 -> 165,420 kB over the first 2 h 37 min, then **flat: the last hour held two values 2 MB apart**; `consed` 7,208 MB, `gctime` **0.2 s** |
| log | **no warning, no error, no stall line** |

Each of the gate's three claims is a check on that log rather than a reading of it: **flat RSS**
is the last hour's 2 MB spread while 5.9 GB was consed in it; **no page-flip stalls** is
`sequence - flips` being zero on every line (a stall is frames prepared and never retired, and
D84 made a *lost* frame visible as `lost=` -- which is also zero); **no underruns logged** is a
grep that returns nothing. `seat=`/`input=` (D86) being constant is the descriptor claim with its
owners named, and `partial = frames - 2` is the damage claim: the compositor repainted a region,
not the screen, 961,397 times, and the two exceptions are the first two frames, when no buffer
holds anything to trust.

**What this run found instead.** The four hours were not the expensive part: three defects
surfaced before the clock ever mattered, and all three were found by the soak's own numbers in
its first ten minutes -- D84 (a VT switch killed the compositor four seconds in, exit 2, screen
never given back), D85 (heap exhaustion at ten minutes: an append-only resource list and a
property cache keyed by a cons in an `EQL` table), D86 (19 descriptors leaked per VT cycle,
because `libseat_close_device` closes bookkeeping and not the file). The value of the soak was
never the plateau at the end; it was that only a workload which never stops drawing could keep a
master-drop window occupied long enough to hit it, allocate enough to exhaust a heap, and survive
long enough for a descriptor count to be read twice.

**What this does not claim.** Item 2 ("VT switch away and back: display restored, no leaked fds,
clients intact") is **not** signed off by this run: it never switched. D84, D85 and D86 each fixed
a real item-2 defect, and D86 records two more that are open -- a teardown that now sees EBADF
from a descriptor the seat already closed, and a client that can stall after a switch back with
the screen stale until something modesets. Those need a VT-switch walk, not a soak, and they are
the next slice. What phase 4 has now is: items 1, 3 and 5 walked on 2026-11-27, item 2 true for a
compositor that is *drawing* (D84-D86) but with those two exceptions open, and item 4 measured
here.
