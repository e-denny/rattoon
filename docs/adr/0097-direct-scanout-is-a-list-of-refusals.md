# D97 — Direct scanout is a list of refusals

**Date:** 2026-11-29
**Status:** accepted and tested: **570 tests, 0 failed**. The rule and its inputs exist; the
plane switch that uses them does not yet.
**Slice:** phase 5, step 5g -- "engages for a fullscreen client, disengages on popup"

The gate's sentence is short and its consequence is not: a frame that composites is never
wrong, while a frame that hands a client's buffer to a plane can be wrong in a way pixels do
not recover from (a tiled layout read as packed is a mosaic, not a warning; an uncovered edge
is a hole). So the decision has one shape -- everything is a refusal until it is certainly
true -- and the engaging case is what is left over.

**What landed.** `DRM-PLANE-IN-FORMATS` became a generic so a recording device answers it;
`DRM-OPEN-SCANOUT` now keeps the primary plane's table on the scanout (`DRM-SCANOUT-IN-FORMATS`,
`DRM-SCANOUT-MODIFIERS`), read once at open instead of per frame; and
`VT-DIRECT-SCANOUT-CANDIDATE` answers `(values BUFFER ITEM)` or NIL for one frame.

**The refusals, each one a wrong picture avoided.**

| refusal | what would go wrong |
|---|---|
| more than one thing drawn, popups and the switcher included | the compositor has something to draw over the client |
| the item does not start at (0,0) or does not cover the output | the edge is background only a composite can paint |
| the buffer is not a dma-buf (`render:dmabuf-buffer`) | shared memory has no layout to name to a plane |
| the buffer has alpha | what is behind it is the compositor's to draw |
| the format/modifier pair is not in the plane's `IN_FORMATS` | the scan shows the wrong bytes (D96) |
| the screen is not atomic (no plane) | nothing to point a client's framebuffer at |
| the pointer is visible and the scene has to paint it | the pointer disappears from a direct frame |

**Evidence.** Five new tests, 570 total, 0 failed: the fullscreen opaque case engages and names
that client's own buffer and item; then, one condition at a time, a tiled modifier the table
never listed, a format it never listed, a non-opaque buffer, a legacy screen, a scene-painted
pointer, ten uncovered rows, a window one pixel off the corner, a second window arriving, and a
shared-memory fullscreen client all answer NIL.

**Three fixture errors, one of them worth keeping.** The tests first failed because the scanout
had no format table (the fake card opens on the legacy path, so the fixture has to fill in what
a real atomic open would have read), and because the output's *size* in the fixture was the
fake card's mode (1024x768) while the compositor was 200x150 -- so a client that covered the
compositor covered nothing as far as the rule was concerned. On hardware those two are equal by
construction, which is exactly why the fixture could get it wrong and no run would notice: the
compositor's size is what a client must cover, and the CRTC's mode is only supposed to agree.

**What this does not do.** No frame is presented directly yet: the flip still goes to our own
dumb buffer, so the candidate is asked and nothing acts on it. That is step three and it is the
part that changes what is on screen -- it needs `drm-scanout-present-framebuffer` (a flip naming
*any* framebuffer, not our next buffer), an import that lives as long as the client's buffer is
attached, and the full repaint that must follow every disengage (our buffers hold a frame the
screen has not been showing). It also does not yet run against a real GPU client: `vkcube` is
the one that will bring a tiled modifier, and that is a hardware walk.

**The lesson.** For a path whose failure mode is a wrong picture rather than an error, write the
refusals first and the engaging case as what remains. Every line of the predicate above is a
condition somebody will eventually remove as "too cautious" -- so each one carries the picture
it prevents, which is the only argument that survives contact with a performance number.
