# D82 — A cache with a bound: what it gives back, and what coming back costs

**Date:** 2026-11-29
**Status:** accepted, gated headless
**Slice:** phase 5e — the texture cache's second half

D81 ended with a sentence that named its own successor: "it does not evict — a texture
lives until its buffer dies, so a client that allocates a buffer per frame grows the cache
per frame."  That is not a theoretical client.  A toolkit that allocates a fresh pool per
resize, a video player rotating half a dozen large buffers, anything with more than double
buffering: each buffer gets a texture the first time it is drawn and keeps it until the
client destroys it, and the client has no reason to destroy it.  The cost is per *buffer
ever drawn*, which is a number the client chooses, so a cache with no bound is an
allocation with a client-writable size (D82).

**Decision.**

1. **The bound is bytes, per context.**  `*SHM-CACHE-BUDGET*` is 64 MiB —
   two 3840x2160 buffers — and `MAKE-GLES2-RENDERER :SHM-CACHE-BUDGET` sets it per
   context.  Bytes rather than entries because bytes are what the machine runs out of,
   and because two clients' buffers are not comparable in count.
2. **Age is a pass of drawing, and the seam says when one starts.**
   `RENDERER-BEGIN-PASS` is a new generic on `cf.render`, called once per
   `SCENE-RENDER-ITEMS` — the funnel every backend's frame goes through, so no backend
   can forget it and no renderer is asked to guess at frame boundaries.  A cache records
   the pass it was last drawn in; the renderer counts its passes.
3. **Eviction is least-recently-drawn, oldest first, until the cache fits.**  The policy
   is the pure function `SHM-CACHE-VICTIMS` — entries, budget, pass in; victims and the
   remaining cost out — so the arithmetic is testable with no GPU.  The pass that is
   starting and the one before it are never candidates: a buffer drawn last frame is on
   screen, and re-reading visible buffers every frame is exactly the cost the cache
   exists to remove.  The honest consequence is stated in the code and here: the budget
   bounds what is kept for buffers *not* being drawn, and a visible set larger than the
   budget holds more than the budget.
4. **Giving a texture back is `RELEASE-BUFFER-TEXTURE`, the same call a destroyed buffer
   gets.**  There is one way for a texture to die, not two.  What makes eviction safe is
   not a new invariant but D81's: a buffer with no texture uploads whole.  An evicted
   buffer is in exactly that state, so it comes back at the price of one full read and is
   then tracked by damage again.
5. **It is countable.**  `GLES2-RENDERER-SHM-CACHE-BYTES` (computed from the list, not a
   counter that can drift), `-COUNT`, and `-EVICTIONS`.  The eviction count is the
   evidence that the bound was *reached* rather than not exercised.

Two defects were found while building it, both invisible in a passing frame.  D81's
docstring in `cf.scene` contained a quoted phrase inside the string (`"last time's"`), so
SBCL read the rest of the paragraph as code and had been warning about undefined variables
`COMMON-LISP:GO` and `COMMON-LISP:LAST` since that commit — a warning nobody had read.
And `RENDERER-BEGIN-PASS` was not in `cf.render.gles2`'s `:import-from` list, so the
`defmethod` in that file interned a *second* generic function and nothing was ever told a
pass had begun: the gate reported `0 evictions` and 98,304 bytes in its first run, which
is what "the bound was reached" is for.

**Evidence.**  Clause 27's ninth case: a new `--buffers N` option on
`tests/c-client/wayland-damage-client.c` keeps N buffers alive in one pool and cycles
them, and the gate runs it with **eight buffers under a three-buffer budget** (36,864
bytes), the client painting each change into the buffer it damages, sampling the cache
after every frame the compositor draws.  **Measured**: the cache never held more than
**49,152 bytes** — the budget plus the one buffer the pass that just ran allocated — and
never more than **4 entries**, against 98,304 bytes for the eight buffers it was cycling;
**8 evictions**; and the forced **full repaint** of the last buffer read **0 calls, 0
octets** and equalled the reference renderer's frame **byte for byte (160,000 bytes)**, the
last changed rectangle counted in it (yellow 81 px, magenta 0, cyan 0 — the last change
went into the last buffer attached).  Clause 27 is **30 checks, 0 failed**, up from 24.
The case was then shown to fail, three times, on purpose: with the sweep removed the
bound checks failed (98,304 bytes, 8 entries, 0 evictions) while every pixel check still
passed, which is why the bound is checked separately from the frame; with a freshly
allocated texture left un-uploaded — the D81 invariant broken — 12 checks failed and the
eviction case's frame differed in 9,022 of 160,000 bytes (first at byte 4:
`pixman #xFF040002, gl #xFF000000`); and with the sweep giving back *everything*, the
last check failed on cost (1 call, 12,288 octets for the forced repaint) with every pixel
still right — the working-set rule is load-bearing for speed and nothing else.  Suite
**531 -> 532 tests** in twenty suites (eleven assertions in `wayland.test.render` pin the
policy: inside the budget, oldest-first order, the total after eviction, the working set
exempt even over budget, an entry two passes old as the newest candidate, a zero budget,
and an empty cache); gate **27 passed, 0 failed, 2 skipped**; clauses 26/27/28/29 =
**13/30/12/33**; parity headless **53**, nested **62**; purity clean.

What this does not do: it does not bound the **dma-buf imports** — an import is a page
table over the client's own memory, not a copy of its pixels, so there is nothing to
give back and the buffer's lifetime is still the bound, which is D81's arrangement and a
different question; it does not evict **on memory pressure** (no `malloc`-failure hook, no
`MADV_*` probing), because a bound that reacts to the machine is a policy to argue about
with evidence from the machine; it does not make the budget adaptive per output or scale;
it does not make the upload asynchronous, so a cache miss on a 4K buffer still blocks the
frame; and it does not add a padded-stride gate.

The lesson: a cache's cost is the number its owner chose, so a cache that cannot be given
back is an allocation with a client-writable size.  And the second half: the interesting
check is not "the bound held" but "the bound was reached" — every one of the three
deliberate breakages passed some of the other checks, and the first one passed *all* the
pixel checks.
