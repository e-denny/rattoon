# D94 — The stall did not reproduce, and what that leaves behind

**Date:** 2026-11-29
**Status:** closed as *unreproduced*: eleven switch cycles on the card and three staged
scenarios in the suite, none of which stalls. Instrumented for the next one.
**Slice:** phase 4 -- closing the chase that D93 narrowed

D86 recorded the defect as `frames=483 flips=20` with a stale screen. The chase since has
produced no second sighting, and the useful result is what it ruled out.

**What was tested, and passed.**

| scenario | where | result |
|---|---|---|
| a client commits while the screen is away, then the switch back | suite | 2 flips, 3 callbacks, the committed pixels on screen |
| an enable on a live screen (what the card does once per switch back -- `cables=` +1) | suite | the replaced scanout is closed, its framebuffers returned |
| D84's lost flip, then the switch, then a client's commit | suite | flips resume, the committed pixels are on screen |
| three cycles, 8 s away, 60 fps client | card (D92) | `flips = sequence` in every window, `cb` flat |
| eight cycles, 20 s away, 60 fps client, frame log on | card | `seq-flips = 0` in all nine windows, `cb-lag` constant at 2, `fds=26`, `seatclosed = switches = 8` |

Eleven automated cycles, 196 s of time away from the screen, at every phase of the flip clock
the sleeps could land on. The compositor presented every frame it prepared in every one of them.

**The one asymmetry left.** The manual run that first showed `lost=1` per switch has no
counterpart in the automated walks, which lost nothing: a *lost* frame needs the kernel to drop
master in the microseconds between the draw and the queueing of its flip, and a flip already
queued completes even after master goes. A lost frame is also the only state that forgets the
buffer history (D84) at the same moment the screen changes hands, which is why it was worth
staging -- and the staged version recovers.

**What a recurrence now looks like.** The instruments are in place and cost nothing: `cb=` in
the statistics line (D91) and `seatclosed=` (D90), plus `TINYWL_FRAME_LOG` for the frame in
question. For a run that switches, read one *window* at a time -- flips and sequence restart at
every enable, so a window is the only span where `sequence - flips` means anything -- and the
reading is `sequence - flips` at the window's end (0 or 1 is an empty frame; growth is a stall)
beside the `cb - frames` lag (constant is healthy). `/tmp/analyse-walk.py` does exactly that on
a log, and `/tmp/vt-stall.sh` produces one in five minutes; both stay out of the tree because
they are probes, like the rest of `/tmp`.

**What this does not do.** It does not explain `frames=483 flips=20`, and it does not say the
stall cannot happen: it says the two plausible mechanisms and one unlikely one are not it, and
that eleven cycles of the ordinary stress do not produce it. Gate item 2 was signed on D92's
evidence, not on this. If a stale screen comes back, the log from it will say which end to pull
on, and the next decision should start from that log rather than from this entry.

**The lesson.** When a defect will not reproduce, the deliverable is not another run: it is the
instrument that will speak when it happens, the recipe for reading it, and a written record of
what has already been ruled out so the search does not start over at the top.
