# D111 — The cursor plane's decisions are tested, and the gap found a stuck pointer

**Date:** 2026-11-29
**Status:** changed and tested (584 tests, 0 failed); one defect fixed, the path now covered.
**Slice:** the D83/D99 test gap -- the cursor plane had never been executed by a test

`DRM-SCANOUT-COMMIT-CURSOR` makes raw atomic ioctls, so no recording device could answer
it: D83 wrote the cursor plane and D99 extended it to client dma-bufs, and neither path had
ever run outside a real card.  D102's `cursorerr=` and D105-D110's probes were the only
evidence the plane existed at all.

**What landed.** The five calls that touch the cursor plane are generic functions --
`drm-scanout-upload-cursor-rows`, `drm-scanout-upload-cursor`, `drm-scanout-commit-cursor`,
`drm-scanout-commit-cursor-framebuffer`, `drm-scanout-hide-cursor` -- with their real
methods specialized on `drm-scanout`.  `drm-scanout` is already a class, so a test says
what it wants a plane to do by subclassing it, exactly as the recording *device* has said
what it wants a card to do since D85.  Five tests put a recording scanout in a real VT
output's place, with the real one restored before the output is closed:

| test | what it fixes in place |
|---|---|
| the built-in arrow reaches the plane | `:plane`, one upload at the image's size, one commit at the pointer less a 0,0 hotspot |
| a pointer larger than the screen is composited | `:scene` with *nothing* recorded -- not an upload that is then contradicted |
| a hidden pointer is the plane's answer | shown, then hidden: one `:hide`, `shown-p` NIL, and hiding twice is not two commits |
| a dma-buf pointer is named, not copied | no upload, the client's framebuffer id, `SRC 24x24 -> CRTC 12x12` for a buffer-scale 2 image |
| a refused commit costs a counter | `:scene`, `cursorerr` +1, plane left off, one commit attempt per frame |

**The defect the tests found.** Hiding respected visibility only for the built-in arrow:
`VT-CURSOR-IMAGE` checked `COMPOSITOR-CURSOR-VISIBLE-P` in the arrow branch and not in the
client-buffer branch, so a client's pointer image went to the plane even when the
compositor had said no pointer should be seen -- the "stuck pointer" shape the mover was
written to avoid.  One `and` in the first clause, and the fourth test case now asserts it.

**Evidence.** Five new tests (584 total, 0 failed); `check-loads` clean; `drm-gate` 55
checks, 0 failed.  Two mistakes of mine are worth recording because the tests caught them
and nothing else would have: `(count :commit calls)` counts *keywords in a list of lists*
and quietly answers 0, and a hide is a bare keyword rather than a list, so a helper that
took `(first call)` could never see one.  Both are now one accessor, `CURSOR-PLANE-CALL-KIND`.

**What this does not do.** It does not test the atomic request itself: whether the card
accepts the rectangle this framework writes is still D106-D110's probing, and the sizes
the plane takes are still the card's answer.  It also does not change the per-frame commit
D85 noted as an optimization: the plane is moved once per frame, which these tests now make
visible (`one commit: the plane is moved, not restated`).

**The lesson.** A gap in test coverage is not a gap in evidence, it is a gap in *possibility*:
while the plane's calls were functions, no test could ask what the plane was told, so the
visibility bug was unobservable by construction.  The fix for a gap like that is never more
assertions -- it is one seam, and then the existing questions become answerable.
