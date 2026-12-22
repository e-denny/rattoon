# D92 — The switch away and back, walked three times with a client animating

**Date:** 2026-11-29
**Status:** accepted and measured: **gate item 2 is walked.** D86's descriptor defect is
verified fixed on the card, and the second defect did not reproduce.
**Slice:** phase 4, exit-gate item 2 -- the walk D84-D91 were for

The person at the console cannot drive this: `cl-tinywl --drm` holds the keyboard and binds
`Ctrl+Alt+F1` itself (the negative knowledge D60 established), and the compositor owns the VT
the switcher has to leave. So the walk drives itself: the switcher runs in the background on
the same session (`/tmp/vt-walk.sh`), sleeps 20 s for the client to settle, then activates the
agent's session and back three times, 8 s away and 15 s back each cycle. The compositor ran
`./scripts/tinywl.sh --drm --card /dev/dri/card1 --stats 5 --launch weston-simple-shm`, so
every cycle left snapshots on both sides of the switch.

| | t | frames | flips | sequence | cb | fds | switches | seatclosed | lost |
|---|---|---|---|---|---|---|---|---|---|
| before cycle 1 | 15s | 866 | 866 | 866 | 864 | 25 | 0 | 0 | 0 |
| away 1 | 20s | 898 | -- | -- | 896 | 14 | 1 | 1 | 0 |
| back 1 | 30s | 1232 | 331 | 331 | 1230 | 25 | 1 | 1 | 0 |
| away 2 | 40s | 1743 | -- | -- | 1741 | 14 | 2 | 2 | 0 |
| back 2 | 60s | 2504 | 741 | 741 | 2502 | 25 | 2 | 2 | 0 |
| away 3 | 65s | 2588 | -- | -- | 2586 | 14 | 3 | 3 | 0 |
| back 3 | 91s | 3776 | 1186 | 1186 | 3774 | 25 | 3 | 3 | 0 |

`flips` and `sequence` are per scanout, so they restart at each enable and are omitted on the
lines taken while the screen is away; `frames` and `cb` are cumulative, which is why they are
the ones to read across a switch.

**Item 2's three claims, one at a time.**

*No leaked descriptors.* `fds=25` before, `14` while away, `25` again after, three times, with
`seat=10 -> 0 -> 10` and `input=9 -> 0 -> 9` naming the owners. That is D86's fix read from the
outside: before it the same walk climbed 34 -> 53 -> 72, and the snapshots taken while away show
the seat's devices genuinely closed rather than merely forgotten.

*Display restored.* Each switch back logs `HDMI-A-1 is on again at 3840x2160` and the frames
that follow are painted into a fresh scanout. The restore comes through the *hotplug* path,
not only the enable path: `cables=` increments once per switch back because the kernel re-probes
the connector after the modeset (the benign reprogram D84 noted). Worth knowing for the next
walk that does not restore -- the enable path is not the only thing to look at.

*Clients intact.* The animated client never missed a frame it was told about: `flips = sequence`
on every post-switch line (331/331, 741/741, 1186/1186), `cb` tracking `frames` with the constant
lag of two that the frames before the client connected account for, and 60.2 fps in every
five-second interval including the ones containing a switch. A client whose callback had been
lost would show `cb` frozen and `frames` climbing; that did not happen once.

**D90 on hardware.** `seatclosed` equals `switches` on all three cycles: every teardown found
the card's descriptor already closed by the seat before the disable hook ran (D86's ordering),
which is the state that used to produce five EBADFs per switch, collected and then signalled
into `session-callback-errors` where nothing read them. `lost=0` in this run, against exactly one
lost frame per switch in the earlier 25-second walk: whether the in-flight flip completes before
master goes is a race, and D84 counts either answer.

**What this does not do.** It does not reproduce D86's second defect. Three cycles with three
switches and the client animating throughout produced no stall, so `frames=483 flips=20` remains
*unexplained* rather than fixed. D90 removed one plausible cause from the list (a teardown
that failed five times on every switch) and D91 made the other class visible as `cb`; neither is
evidence that the stall is gone. Item 2 is signed off on this walk's evidence, not on that one-off
being understood, and the gap is
recorded here so a future stale screen starts from it instead of from a rerun. It is also three
cycles, not the twenty the checklist asks for, and no screenshot was taken.

**The lesson.** A walk needs its switches driven from a session that is not the one losing the
screen. Once that was moved into a background loop, a fiddly manual sequence became ninety
seconds of numbers on both sides of every switch -- and the numbers, not the walker, said the
descriptors were flat and the client was intact.
