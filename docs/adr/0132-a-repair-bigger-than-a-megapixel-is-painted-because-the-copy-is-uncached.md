# D132 — A repair bigger than a megapixel is painted, because the copy is uncached

**Date:** 2026-11-30
**Status:** changed and tested: **616 tests, 0 failed**; `tinywl-parity` passes; `drm-gate`
55 checks; `check-loads` and purity clean; **measured on card1**
(`/tmp/cursor-scale2h.log`, 811 frames, pixman, scale 2): **not one repair copy above 300k
pixels**, `dispmax` **74.1 ms** where it was **352.3**, `draw` p50 **9.8 ms** (p95 19.5),
libinput lag **26-32 ms** where it was **63-297**, `cursorwait=1.3ms`, `cursorplane` 758 of
790 frames.  What is left is a full repaint per resize step (~10-20 ms) plus the first
paint of a freshly allocated 4K client pool, which is the damage-accumulation item below.
**Slice:** the loop's last measured stall, from the seventh walk

The seventh walk (pixman, `/tmp/cursor-scale2g.log`) closed D131 and found the rest:

    cyclemax=352.3ms seatmax=0.1ms hotmax=192.7ms dispmax=352.3ms
    cursorwait=1.3ms

`hotmax` is now *only* the startup re-program (a first inventory, which probes by design),
the poll itself stays under it, and `cursorwait` confirms D129.  What is left is
`dispmax` -- and the frame log says what it is: the 352 ms frames read `draw=0.0ms
cpy=8294400/1`, i.e. they drew nothing and copied the whole screen.

**A scanout buffer's mapping is write-combined.**  D74 made the repair a copy from the
other scanout buffer -- "reads no client, so no window can be sampled mid-paint" -- and
that argument is still right.  What was never measured is what the copy *costs*: both ends
are dumb-buffer mappings, so the pixels come out of uncached memory.  A full 4K repair is
33 MB of uncached reads, and it measured ~300 ms of a cycle; painting the same pixels from
the scene (background fill plus one client composite) is ~16 ms.  A copy that wins for a
status line loses badly for a screen.

**What changed.**  `VT-FRAME-REPAIR-REGION` refuses a debt larger than
`+VT-REPAIR-COPY-CEILING+` (1,048,576 pixels) and answers NIL, which the caller already
handles: "not offered" means the debt is painted, exactly as on a backend with no
repairer at all.  Below the ceiling nothing changes -- D74's and D75's behaviour, and their
tests, are untouched -- so the repair keeps doing what it is good at (small debts, where
both the read and the write are cheap) and stops doing what it is bad at.

**What this does not do.**  It treats the symptom's cost, not its cause.  The debts get
large because an *empty* frame (a pointer-only frame, of which a drag makes many) still
advances the two-frame damage history, so the other scanout buffer drops out of it and owes
`req=full` -- a full repaint of the buffer, which the repair then tries to copy.  The fix
for that is per-buffer accumulated damage instead of a history depth (the debt is a union
of what each buffer missed, and empty frames contribute nothing), which is a change to
D61's mechanism and deserves its own tests.  Until then a resize step costs one full paint
(~16 ms) instead of 300 ms, and the screen is correct either way.

**The lesson.**  "Copy instead of draw" is an argument about *reads*, and reads have a
price that depends on the memory they come from.  The measurement that found this was
`draw=0.0ms` next to a 352 ms cycle: a frame that drew nothing and took a third of a second
is a frame that did something else, and the only other thing it does is copy.
