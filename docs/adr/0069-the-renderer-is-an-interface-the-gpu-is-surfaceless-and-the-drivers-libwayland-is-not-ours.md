# D69 — The renderer is an interface, the GPU is surfaceless, and the driver's libwayland is not ours

**Date:** 2026-11-28
**Status:** accepted
**Slice:** phase 5a — the renderer seam, and an EGL context that draws nothing yet

Phase 4 finished with one exit-gate item open: the 8-hour soak.  It is a measurement
that needs a console for eight hours, and the user chose to open phase 5 instead of
waiting for it, so phase 5 starts with the slice its own plan makes first: the
interface a second renderer plugs into.  Phase 5's build list said "EGL context on
GBM (`EGL_PLATFORM_GBM_KHR`) or surfaceless".  Two measurements in this slice changed
what that sentence can mean, and one of them changed it for good.

**Decision.**

1. **The seam is a renderer object and a target, not a set of free functions.**
   `cf.render` owns `renderer` (a name and a description; a GPU renderer also owns a
   device and a context) and `render-target` (a renderer, a width, a height, a stride
   in device pixels).  Drawing is generic functions on the target --
   `fill-target`, `fill-rect`, `composite-buffer`, `composite-bitmap`,
   `target-set-clip`, `target-clear-clip`, `destroy-target`,
   `target-octets-copy` -- and creation is generic on the renderer:
   `make-render-target` and `make-render-target-over-mapping`.  A renderer that
   keeps device state has somewhere to keep it; a target that borrowed memory still
   knows what it borrowed.
2. **Regions live in the seam.**  A region is pixman's set algebra over rectangles,
   and it is the currency of *where* to draw: the damage a frame owes, the clip an
   item is drawn through, the area an opaque surface hides.  Both renderers consume
   those rectangles, and "the GPU clipped where pixman clipped" is a claim one
   implementation should make possible.  `libpixman` is therefore the seam's
   dependency and its only one: the seam draws nothing.
3. **The reference renderer installs itself.**  The seam cannot instantiate a
   renderer it does not know, so `cf.render.pixman` sets `*reference-renderer*` when
   its file loads, and `make-target` with no renderer named means it.  Every one of
   the four existing target-making sites compiled unchanged, which is how a seam
   should land: the interface is new, the call sites are not.
4. **Surfaceless, and not GBM.**  `make-gles2-renderer` uses
   `EGL_PLATFORM_SURFACELESS_MESA` with `EGL_KHR_no_config_context` and no surface.
   It is not a fallback: it is the measured path, and GBM is not needed at all --
   see the evidence below.  Our scanout buffers are libdrm dumb buffers, and a dumb
   buffer is importable as a dma-buf, so one import mechanism (the one linux-dmabuf
   clients need anyway) serves our buffers and a client's alike.
5. **The purity rule is about our code, and the driver is declared.**  Creating any
   EGL context on this machine makes Mesa dlopen and map `libwayland-client.so`,
   surfaceless included.  D1's rule -- we speak the wire protocol ourselves, no
   libwayland, no libwlroots -- therefore keeps exactly the meaning it was written
   with: *our* code links neither and calls neither.  The checks say so in the only
   way that stays true: `purity-check.sh`'s source scan now skips a line that is
   entirely a comment (prose about libwayland is the point of the rule), the
   binary probe -- what we link -- is the invariant for every image, and the
   live-process probe is a check for the image as built, i.e. before a GPU context
   exists.

**Evidence.**  On this machine (`card1`, amdgpu/renoir, Mesa 26.3.1): a surfaceless
EGL 1.5 display, a GLES 3.2 context, `EGL_EXT_image_dma_buf_import` and
`_modifiers` both advertised, **71 dma-buf formats** with 10 modifiers each for
`XR24` and `AR24`, and a *dumb buffer* -- created on `card1` with no master, exported
with `PRIME_HANDLE_TO_FD` -- imported with `EGL_LINUX_DMA_BUF_EXT` and modifier 0
(linear), attached to a texture and an FBO (complete), cleared green, and read back
**out of the dumb buffer's own mapping** as `0x0000ff00`.  That is the scanout path
phase 5's next slice needs, proven without a screen.  The same probe also settled the
negative: a `GBM_FORMAT_XRGB8888` bo was created and exported too, and the
`EGL_PLATFORM_DEVICE_EXT` route (which names a device) reported **zero** importable
formats where the surfaceless display reported 71, so the simple route is also the
working one here.  Mapping counts: `libwayland` lines in `/proc/self/maps` were **0**
before the first context and **5** after it, with no Wayland call made in between --
the driver's own dependency, not ours.

Gate **clause 26** (`scripts/render-gles2-gate.sh`, `scripts/render-gles2-gate.lisp`)
checks it: the image maps no libwayland before a context, a context opens, it is
GLES, both import extensions are offered, the driver lists formats, `XRGB8888` and
`ARGB8888` are importable (every `wl_shm` buffer we serve, and a fallback's),
`check-gles2-renderer` answers yes, a *second* context can be opened after the first
was closed, closing twice is quiet, and the driver's libwayland appears only once a
context exists -- **12 checks**, passing here.  A machine with no libEGL or no usable
driver answers 77 and the clause skips, because a GPU is what phase 5 adds and not
what the framework requires: libEGL is loaded on demand, which is why
`check-loads.sh` still reports `purity: no libwayland or libwlroots in the image` and
`loaded cl-rattoon`.  The suite goes from 502 to **506 tests in nineteen suites**
(`./scripts/run-tests.sh`, PASSED): four in `wayland.test.render` that make the seam
an interface rather than a rename -- the default target comes from the reference
renderer and knows its own geometry; a **second renderer defined in the test**, with
nothing imported from the pixman one, has every drawing call reach its own method in
order; a target over someone else's memory keeps the stride it was given and says
which renderer made it; and the geometry both renderers share (`buffer-display-size`,
`transform-matrix`) is answered by the seam.  The gate is **24 passed, 0 failed, 2
skipped** (clause 22 has no vkms, clause 25's seat is another compositor's), parity is
unchanged at headless **53** and nested **62** with descriptors `4 -> 4`, and the
pixman path draws exactly what it drew before: the reference renderer's pixels are
the same pixels, which is what "no behaviour change" has to mean for a refactor.

What this does not do: it does not draw anything with the GPU.  There is no GL target
yet, no texture upload from `wl_shm`, no `linux-dmabuf` protocol, no GBM scanout and
no atomic KMS; `make-render-target` on a `gles2-renderer` has no method, and that is
the next slice's first line.  It does not measure frame times, and it does not touch
the 4K compositing cost D68 left unmeasured.  Nor does it prove the two renderers
agree about a pixel: the seam exists so that claim can be made later and be one
comparison rather than a review.

The lesson: **the second implementation decides where the seam is, so give it
somewhere to be wrong.**  Every question this slice had to answer -- is a region the
renderer's or the seam's, does a target own its renderer, is GBM worth a dependency --
was answered by making the GPU renderer's *first five minutes* real and watching what
it needed.  A context that draws nothing is still a measurement, and it was the two
measurements that cost nothing (a dumb buffer through a dma-buf import, and where
libwayland comes from) that decided the architecture.
