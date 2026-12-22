# D133 — A buffer owes the frames it missed, because two frames are not the limit

**Date:** 2026-12-01
**Status:** changed, tested and **measured on card1**: **619 tests, 0 failed**;
`tinywl-parity` passes (headless and nested, two real clients); `drm-gate` 55 checks;
`gate.sh` 27 passed 2 skipped; `check-loads` and purity clean.  The eighth walk
(`/tmp/cursor-scale2i.log`, 920 frames, pixman, scale 2, 4K) has **7 frames whose buffer was
more than two frames old -- ages 3, 3, 3, 4, 4, 139 and 475 -- and none of them answered
`:full`**, where the seventh walk had 7 and all 7 were whole repaints; `req=full` is now 3
frames, all inside the first four (two first paints and one after a wholesale change).
Painted pixels halved (10.1% of a screen per frame where the seventh walk was 19.8%),
copies went 332 -> 178 with the largest at 106,284 px, no change went unpresented in either
run, and the frame time did not move (`draw` p50 9.9 ms, p95 19.6; `dispmax` 64.5 ms;
`cursorwait=1.2ms`, `cursorplane` 897 of 920).  Why the time did not move is the honest part
of this decision, below.
**Slice:** the cause D132 capped the cost of -- phase 5's damage-accumulation item

D132 left one known waste: a resize step cost a full repaint of 4K, ~16 ms, because the
two-frame damage history had lost the change the other buffer needed.  The seventh walk
(`/tmp/cursor-scale2h.log`, 811 frames, pixman, scale 2) has the shape of it, and it is not
quite what D132 recorded.  Of 811 frames, 10 read `req=full`; six of those ten read
`chg=empty`, and five of those six are a buffer more than two frames from its last paint --
ages 105, 4, 5, 3 and 3 -- so the debt was not a frame that changed everything but a buffer
that stayed away too long.  (The sixth is frame 2, the second buffer's first paint.)  Two
of them, 578 and 582, are consecutive resize steps:

    f=576 seq=576 buf=0 front=1->1 dmg=empty chg=empty req=empty flip=none
    f=577 seq=577 buf=0 front=1->0 dmg=356,180,1612,1126 ... req=empty px=1815112
    f=578 seq=578 buf=1 front=0->1 dmg=full  chg=empty req=full px=full

    f=579 seq=579 buf=0 front=1->1 dmg=empty chg=empty req=empty flip=none
    f=580 seq=580 buf=0 front=1->1 dmg=empty chg=empty req=empty flip=none
    f=581 seq=581 buf=0 front=1->0 dmg=356,180,1630,1126 ... req=empty px=1835380
    f=582 seq=582 buf=1 front=0->1 dmg=full  chg=empty req=full px=full

**A frame that paints nothing does not flip, and a flip is what moves the front buffer**,
so `DRM-SCANOUT-NEXT-BUFFER` hands back the *same* buffer for the empty frames and for the
change that follows them (577, 581).  The other buffer is then three frames from its last
paint while only one of those frames changed anything -- and between frames 474 and 577
that buffer was not drawn at all, so at 578 it was 105 frames old and owed one band.  D61's
history of the last two changes cannot answer a question about a frame three back, let
alone a hundred.  A renderer with nothing to draw is not rare: it is what a pointer moving over
the cursor plane and a client that has not committed looks like, so a drag produces them
between resize steps.

**What changed.**  The history is gone.  Each scanout buffer keeps a *debt*: the union of
the changes of every frame after the one its pixels were brought up to date with.
`RECORD-VT-FRAME-DAMAGE` adds a frame's change to every buffer the frame is newer than, an
empty change adds nothing, and a wholesale change (`:FULL`, recorded as NIL) marks those
buffers' pixels unknown.  `VT-BUFFER-REPAINT-REGION` answers that debt and resets it --
answering is what makes the frame responsible for it -- so the answer no longer depends on
a frame number at all: `NEXT-FRAME` is gone from the argument list, and the "more than two
frames behind" and "the history does not cover it" branches are gone with it.

The answer is a region the buffer owns: `VT-BUFFER-DEBT` holds two, `pending` (what is
owed) and `answered` (what the last answer handed out, which the caller may still be
drawing from), and an answer clears and swaps them.  A pair per buffer is allocated on
first use and never per frame, which is the property D50 and D61 both insisted on.  The
nested backend's arithmetic is the same arithmetic (`BUFFER-DEBT`, `SLOT-REPAINT-REGION`,
`RECORD-FRAME-DAMAGE`), because leaving one backend on a two-frame history would make the
same slice mean two things; its slots are made again on a resize, so the debts go with
them.

**Evidence.**  619 tests, 0 failed -- the three new ones are the arithmetic (`an empty
frame adds nothing to a debt`, `a debt is the union of every frame missed`, `the debt
reuses two regions per buffer`) and one is the log above replayed through a real
compositor: `a-skipped-flip-does-not-make-the-other-buffer-whole` renders two frames, then
a frame with nothing to show (which does not flip), then a change into the same buffer, and
asserts that the next frame -- three frames since it was drawn -- answers the band it
missed and copies it rather than painting whole.  Under D61's arithmetic that frame
answered `:full`; the test was written expecting the log, so it fails on the old code for
the reason the log shows.

**Measured on card1, eighth walk.**  The claim this decision makes is that the debt, not the
age, decides what is repainted, and the run says so exactly: the same kind of frame (a
buffer three, four, 139 or 475 frames from its last paint) went from `req=full px=full` to
`req=158,92,1612,1126 px=1815112` -- the band it missed, painted, 1.8M px instead of 8.3M.
Nothing under-reported: no frame in either run had a non-empty `chg` with `flip=none`, and
`px=`/`cpy=` carry a region in every frame where the change was one.

The frame *time*, though, barely moved: `draw` p50 9.8 -> 9.9 ms, p95 19.4 -> 19.6, and the
band frames cost what the full frames cost (10.7-11.7 ms before, 10.0-11.4 ms after; the one
24.0 ms frame is a resize that had 5.2M px to paint and would have been a full repaint
either way).  The reason is worth recording, because it corrects a sentence in D132: the
expensive part of a full repaint of this scene was never the screen fill.  A 4K clear is
~6.5M px of background at roughly a nanosecond or two a pixel, while compositing the 1.8M px
terminal out of its shm buffer is most of the frame.  Painting the band and painting the
screen around it cost the same because the screen around it was the cheap part.  So D132's
"painting the same region from the scene costs ~16 ms" was a statement about the client
composite, not about the copy's alternative -- the copy stays refused above a megapixel,
and the run confirms the refusal is still the right call: the bands that were painted were
1.8-5.2M px, and a copy of that reads two write-combined mappings.

**What this does not do.**  It does not make a debt cheap, only correct and as small as the
changes: a buffer that missed a 4K repaint still owes 4K, and a debt above a megapixel is
still painted rather than copied (D132).  It does not shorten a frame either, and the
eighth walk says why that is the right expectation: what a full repaint was spending was
the client composite, which any frame showing that window pays, and only the cheap fill went
away.  If a drag at 4K is to get faster it is the composite that has to change -- pixman
compositing a 3228x2252 window is ~10 ms and `--gl` is the documented answer, not a
damage-tracking one.  It does not touch direction, which is still
"paint into the buffer the display is not reading, and flip when the pixels changed"; a
frame that presents nothing still leaves the front buffer where it was, so the *same*
buffer can be drawn twice in a row -- which is now harmless, but the alternation is not
repaired.  It gives no answer for a buffer that missed a frame whose change nobody
recorded, because the debt is accumulated by the one presenter call per frame that is the
only recorder: if a future backend prepared frames without presenting them, the debt would
be silently short.  The nested half is covered by the parity gate and its unit tests, not
by a card run, since the nested backend never touches a card.

**The lesson.**  A history of the last *n* frames is a claim about how far apart a buffer's
paints can be, and that claim is the thing that broke: not the depth, but the premise.
Accumulating the debt removes the premise instead of widening the window, and the question
"what did this buffer miss?" stops needing a frame number.  The second lesson is about
where the bug was visible: two frames of log (`flip=none` then `req=full`) said more than
the statistics line could, because the statistics line had already averaged the frame
away.
