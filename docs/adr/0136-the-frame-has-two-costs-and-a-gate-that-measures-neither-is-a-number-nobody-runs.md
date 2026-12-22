# D136 — The frame has two costs, and a gate that measures neither is a number nobody runs

**Date:** 2026-12-02
**Status:** changed, tested and **measured on card1**: **639 tests, 0 failed** (five new);
`perf-gate` **10 benchmarks, 0 failed** (new, and a `make check` target);
`render-gles2-gate` 15 checks (two new, the timer query); `render-equivalence` 30;
`render-gate` 47.  Measured off-machine: pixman 1080p p95 0.55-0.70 ms, 4K p95 7.30 ms
(reported, not enforced); gles2 1080p p95 0.03-0.07 ms of *submission* time; idle compositor
0.00 % CPU; a `wl_display.sync` roundtrip p95 16 µs.  Measured on card1, at 3840x2160 with a
menu composited over a fullscreen dma-buf client: a **full 4K repaint is 3.1-4.2 ms of card
time** (`gpu=`) against 0.1-3.7 ms of CPU time (`draw=`), a **partial 4K frame is 0.1 ms on
both**, and the two clocks do not agree about which frame was expensive -- see the table
below.  Phase 5's exit gate is now met on all three bullets.
**Slice:** phase 5's exit-gate sentence, "measured: frame time, CPU time, GPU time" -- before
phase 6, so that a new layer does not start on a gate nobody finished

Phase 5's gate has three bullets.  Two were met: dma-buf clients of both kinds render and
fall back (clause 29, D78-D80, D134), and direct scanout engages and disengages (D126, D134,
D135).  The first -- "measured: frame time, CPU time, GPU time" -- was half met in a way that
is easy to miss: the *equivalence* half was met and beaten (clause 27 compares byte for
byte, which is stronger than a tolerance), and the *measurement* half had numbers that look
like measurements and are not.  `draw=0.0ms` on the direct-scanout runs is the plane, not
the renderer: nothing was drawn.  The only 4K frame-time walk was pixman's (D133: `draw` p50
9.9 ms, p95 19.6).  And nothing anywhere measured the *card's* time -- no timer query, no
`perf`, nothing.  `docs/testing.md` §9 has carried a threshold table since phase 2 with no
script behind it, so "a regression fails the build" was a sentence about a build that did
not run it.

**The frame has two costs, and they are different clocks.**  The compositor's is CPU time to
draw and submit -- what `compositor-draw-ms` counts and a frame log's `draw=` reports (D113).
The card's is the microseconds between the first and last command it executes for that frame,
which no number on this side of the driver can infer.  A frame can issue in 20 µs and take
12 ms on the GPU; a gate that only measured the first would call that free.

**`scripts/perf-gate.sh`: the §9 table, enforced.**  It builds each scene itself -- opaque
`wl_shm` windows tiled over a headless output, their pixels in a real memfd, so the GL path
uploads them and the pixman path reads them -- and runs four cases on each renderer: 1080p at
1, 5 and 20 surfaces and 4K at one, each a *whole-screen* repaint (`invalidate-output`, so a
window that happens to be unchanged cannot hide the composite).  p95 and not the mean,
because a threshold about "a frame" is about the frames a person notices.  The two
renderer-independent numbers are measured in the same script: idle CPU over two seconds of a
compositor with nothing to draw, and a `wl_display.sync` roundtrip through the compositor's
own socket (a real client in this process, so the measurement is the protocol's cost and not
a process switch).  The pixman 4K row is printed and not enforced: the 4K thresholds are the
GPU path's promise, and pixman is the fallback that exists so a machine without a GPU still
works.  And §9's first two rows -- message encode/decode, a pointer motion -- are marked
"not built" rather than counted as met, because they are still thresholds without an
instrument.

**`gpu=` in the frame log: the card's own time, and the honesty of a lag.**  A GLES2 context
with `GL_EXT_disjoint_timer_query` gets a ring of three queries: one opened before a frame's
first draw, one closed after its last, and the result read on a later frame -- never waited
for, because waiting for a query stalls the pipeline it is measuring and changes the number.
So a frame line's `gpu=` is the most recently *completed* measurement, one or two frames
behind the frame it describes, and the frame log prints the field only when there is one: a
driver without the extension prints nothing rather than `0.0ms`, and the startup line says
which it is -- `the card's frame time is measured (GL_EXT_disjoint_timer_query)` or `not
measured by this renderer`.  `GL_GPU_DISJOINT_EXT` is respected: a disturbed interval is
discarded and counted, never reported as a rate.  The generics are on `cf.render` and default
to no-ops answering NIL, so the renderer seam keeps one promise for every renderer and a
renderer without a card says so rather than lying.

**Two debts a new layer should not inherit, paid in the same slice.**  Three docstrings
carried an unescaped quote, so the string ended there, the rest was read as code (four
undefined-variable warnings on every clean build) and `(documentation ...)` returned half a
sentence in the shipped image: `read-connector`, `drm-cursor-commit-legacy` and
`record-frame-damage`, now escaped.  And `vt-output-direct-refused` kept a reference to a
client's `wl_buffer` after the client destroyed it -- a verdict about memory that was no
longer anyone's -- so `vt-buffer-refused-p` prunes dead entries on the question, the same
shape as `prune-surfaces` (D26), with no registry of outputs and no weak pointers.

**The 4K card run: the two costs, on the machine, on different frames.**  Phase 5's exit
gate asks for the *GL session* measured, and `scripts/dmabuf-popup-run.sh --hold 6` on card1
is that session -- it composites 360 frames at 3840x2160 with a menu up, which is a 4K frame
the renderer actually draws.  `/tmp/cl-wayland-popup-run.0E1nQj/`, startup line:

    tinywl: drawing with gles2; zwp_linux_dmabuf_v1 at version 5; the card's frame time is
    measured (GL_EXT_disjoint_timer_query)

    1082 frames, gpu= on 1081 of them, gap p50 16.7 ms in every phase (~60 fps)
    phase direct   358 frames, 358 direct   draw p50 0.10 p95 0.20   gpu p50 0.10 p95 0.10
    phase popup    361 frames,   1 direct   draw p50 0.10 p95 0.20   gpu p50 0.10 p95 0.20
    phase settle   360 frames, 360 direct   draw p50 0.10 p95 0.20   gpu p50 0.10 p95 0.10

and the whole-screen repaints inside those phases, which are the frames the §9 threshold is
about:

    phase direct   (draw 6.9 ms, gpu 1.3 ms)   (draw 0.1 ms, gpu 3.9 ms)   first paints
    phase popup    (draw 3.7 ms, gpu 0.1 ms)   (0.1, 3.1)   (0.2, 4.2)      menu, colour change
    phase settle   (draw 0.1 ms, gpu 3.0 ms)                              the plane letting go

Read the pairs: **the frame that cost the CPU 3.7 ms cost the card 0.1 ms, and the frame that
cost the CPU 0.1 ms cost the card 3.1 ms.**  That is the argument of this decision in one
table -- one clock calls a frame free that the other says is 4 ms of work -- and it is why
the threshold's "CPU ms/frame" and the frame log's `gpu=` are two fields and not one.  A full
4K repaint on the GL path is ~3-4 ms of card time against pixman's 7.30 ms of CPU p95
(headless, D136's gate); a *partial* 4K frame is 0.1 ms on both clocks, and the direct frames
carry `draw=0.1ms` because the compositor paints the client's damage into its own buffer and
then presents the client's instead -- work the plane makes pointless, which is D132's subject
and not this one's.  The same run is also the third confirmation of D135 (nothing after the
refusal went direct, everything after the menu closed did).

**What this does not do.**  It does not time a message's encode or decode, or a pointer
motion, which §9 still lists.  It does not make `draw=` include the GPU's work: `draw=` stays
CPU time and `gpu=` is the other number, deliberately separate because they answer different
questions.  It does not measure a *copy* frame's GPU time: the repairer runs before the query
is opened (the copy is outside `draw=` too, D74), so a frame repaired by copying prints
`cpy=` and no `gpu=` -- the gap is the same one `draw=` has had since D74.  It does not report
GPU time in the soak's stats line; the frame log has it, and a soak that needs it reads the
log.  And it does not print `gpu=` on a frame that drew nothing: `px=empty` frames open no
query, so the number in hand would belong to a frame several lines back (the frame line passes
it only when the frame painted, which the unit suite pins).

**The lesson.**  A threshold table with no script is a wish, and the number that looks like a
measurement is the one to distrust: `draw=0.0ms` was true, was printed by the frame log, and
said nothing about the renderer because the frame never reached it.  The second half is the
same classification argument as D134's and D135's, one instrument further out: a frame's cost
is a fact about *two* machines, and the compositor can only be honest about the one whose
clock it owns -- so it asks the other for its own number, says when it cannot, and never
prints a zero it did not measure.
