# D118 — The dmabuf feedback is what the plane will scan

**Date:** 2026-11-30
**Status:** implemented and verified against card1's own table (every advertised pair is
scannable); **the hardware walk that shows `direct=` climbing is the next run**.
**Slice:** the defect D117 measured

D117 found the mismatch: the dmabuf global advertised the *renderer's* format and modifier
list -- what EGL can import -- and a client chose from it.  On card1 the Vulkan client picked
an AMD DCC modifier for XRGB8888 that the primary plane's `IN_FORMATS` does not list, so its
buffer could be composited and never scanned.  A client cannot choose a scannable layout if
nobody tells it one.

**What changed:**

- `dmabuf-feedback-formats (importable scanout)` -- the intersection, format by format and
  modifier by modifier.  Three rules, each because the alternative is a lie:
  - `SCANOUT` NIL (no plane: nested, headless, a legacy screen) offers the importable list:
    nothing is scanned there, and the renderer's list is the only true one;
  - a renderer's format whose modifier list is `MOD_INVALID` (`this format, whatever the
    tiling') gets the plane's modifiers, because a client never picks `MOD_INVALID` and
    dropping the format would take away something both sides can handle;
  - an **empty intersection** falls back to the importable list and logs why, once: a client
    told nothing cannot draw, and a composited frame beats no frame at all.
- `vt-output-scannable-formats (output)` -- the primary plane's table in the renderer's
  `(FOURCC . MODIFIERS)` shape, or NIL when no plane was described (NIL is *not* `scans
  nothing', and the two are treated differently).
- `make-headless-compositor :scanout-formats` passes it to `add-dmabuf-global`; `make-tinywl`
  takes it; `start-vt` is the only caller that fills it in, from the scanout it just opened --
  which is also why the order there matters (the screen, and its mode, come before the
  compositor and its globals).

**Measured against the real thing** (throwaway probe, the gles2 renderer and `card1`'s blob
69 read without master):

    renderer pairs 7, plane pairs 20, advertised 5 (20 format/modifier pairs)
    every advertised pair is scannable: T
    XRGB8888's advertised modifiers: (0 #x...00901 #x...00A01 #x...)

A second probe rehearses the card run without the card, and is the reason to expect it to work:
a headless GL session given *card1's own table* as its feedback, with `weston-simple-vulkan -f
-o` launched into it, allocates `#x34325258` with modifier `#x200000440517901` -- a tiled
modifier the plane does list -- where before the change the same client chose
`#x20000044051BA01`.  `plane says it will scan it: T`.  The feedback is not a hint to a client
that ignores it; the client's choice moved.

So the DCC modifier D117 caught is gone, LINEAR is offered, and the invariant that matters
now holds by construction: **any pair a client picks from our feedback passes
`drm-format-supported-p`**, so `:layout` can no longer be the refusal.  Two tests pin the
rules (the intersection, the `MOD_INVALID` wildcard, the empty fallback with its line) and one
pins the plane's table shape; the suite is 596 tests, 0 failed.  `check-loads`, purity and
`drm-gate` (55 checks) unchanged.

**What this does not do.**  It has not run on card1 yet, so `direct=` is still unmeasured with
a GPU client: what is left is the card accepting the framebuffer and the plane commit
(`ADDFB2` and the atomic flip), which no table can promise.  It does not re-advertise on a mode
change -- the list is fixed when the global is registered, which is honest because a plane's
formats do not depend on the mode, and the one output is programmed before the global exists.
It does not relax the import path: a client that ignores the feedback and sends an unadvertised
layout now meets `INVALID_FORMAT`, which was already the rule for formats and is now the rule
for modifiers too.  Nested and headless sessions are unchanged (no plane, full list).

**The lesson.**  The list a client allocates from is part of the scanout contract, not a
description of the renderer.  Widening it to everything the GPU can import bought nothing and
cost the frame its last chance to be shown straight from the client's memory.
