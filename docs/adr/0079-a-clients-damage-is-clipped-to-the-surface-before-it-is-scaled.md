# D79 — A client's damage is clipped to the surface, before it is scaled

**Date:** 2026-11-28
**Status:** accepted, measured with a real client headless; the VT has not been re-run
**Slice:** phase 5d — GPU clients

Nautilus under `cl-tinywl --drm --gl` on VT 2 looked right, and the log said something was
wrong anyway: every frame carried

```
*** BUG ***
In pixman_region32_union_rect: Invalid rectangle passed
```

pixman's regions are 32-bit signed rectangles, and it logs exactly that when `x1 > x2`.
A wrapper around `region-add` (the one function that feeds `pixman_region32_union_rect`)
reproduced it headless at scale 2 and printed the rectangle: `x=0 y=0 width=4294967294
height=4294967294`, from `client-reported-damage` ← `frame-damage` ← `render-frame`.
4294967294 is `2 * (2^31 - 1)`: the client had damaged the whole surface with
`(0, 0, INT_MAX, INT_MAX)` — a legal way to say "all of it" — and the compositor scaled
it by the output's 2 without clipping it to the surface first.  In 32 bits that lands on
-2, so pixman saw a rectangle whose far edge was *behind* its near edge.

**Decision.**

1. **Clip before scaling.**  `surface-local-rect-to-device` takes the surface's layout
   size and intersects the client's rectangle with it before the scale is applied; every
   caller that has the size passes it (a buffer item's damage, a cursor image's damage,
   an opaque region's rectangles).  A client may name more pixels than it has — damage
   outside the surface means nothing — and this is the only place that knows both the
   rectangle and the surface it belongs to.
2. **A rectangle pixman cannot hold never reaches it.**  `region-add` and
   `region-intersect-rect` refuse a rectangle whose coordinates or far edges fall outside
   `[-2^31, 2^31 - 1]`, so no call path can put the library into the state this one did.
   The clipping in (1) is the fix; the guard is the promise that a future caller cannot
   re-open it.

**Evidence.**  Before: the wrapper caught `(0 0 4294967294 4294967294)` and pixman logged
its BUG line on the frames that damaged the window.  After: the same headless nautilus
session (scale 2, 1024x768 output) logs **no bad rectangle and no pixman message**, and
the window still maps and draws.  The same probe answers the question this slice's exit
gate asks about toolkits: nautilus's surface buffer is a **`DMABUF-BUFFER`** at buffer
scale 2, with **598,010 non-black pixels** in the captured frame — GTK 4's preferred
path (Mesa EGL, `zwp_linux_dmabuf_v1` at v3, its own GBM allocation) is served, not
`wl_shm`.  Two unit tests pin the arithmetic: client damage `(0, 0, INT_MAX, INT_MAX)` at
scale 2 becomes the surface's own rectangle and damage that starts outside keeps only the
part inside (`wayland.test.scene`), and a rectangle whose far edge overflows 32 bits adds
nothing while one that just fits is kept (`wayland.test.render`).  Suite **528 -> 530
tests in twenty suites**; gate **27 passed, 0 failed, 2 skipped**; parity headless **53**,
nested **62**, descriptors `4 -> 4`; `loaded cl-rattoon`; purity clean.

What this does not do: the protocol layer still records a client's damage rectangle as it
arrived, unvalidated; the clipping happens where the damage is used, which is the only
place that knows the surface's size and the output's scale.  A damage rectangle with a
negative width is clipped to nothing (and was skipped before, by the same `plusp`).  The
VT-2 session that produced the log has not been re-run, since the defect was in the
compositor's arithmetic and not on the screen; the headless reproduction is the check.

The lesson: **damage is a hint about which pixels changed, not a promise about
coordinates.**  "Damage the whole thing" is a rectangle the protocol allows and a 32-bit
region cannot hold once it has been scaled, and the place to reconcile the two is where
the rectangle meets the surface it describes.
