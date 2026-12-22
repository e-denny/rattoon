# D71 — The scanout buffer is the render target, and a target knows which way up it is

**Date:** 2026-11-28
**Status:** accepted
**Slice:** phase 5c — the GPU draws into the buffer the CRTC scans

5b made the GPU draw a frame that equals pixman's, into a texture of its own.  This
slice removes the last copy: the scanout buffer this stack already flips -- a libdrm
dumb buffer -- is exported as a dma-buf and imported as the GL render target, so the
GPU draws straight into the memory the display reads.  `cl-tinywl --drm --gl` is the
same session as before with the compositing moved to the GPU.

**Decision.**

1. **Export once, import once, per buffer.**  `drm-export-dmabuf` asks libdrm for a
   descriptor and the buffer remembers it (`dumb-buffer-dmabuf-fd`); the VT output
   keeps one target per scanout buffer, made the first time that buffer is drawn into
   and destroyed when the output is disabled.  Reopening a descriptor per frame would
   leak one per frame, and rebuilding an EGLImage per frame would be the copy this
   slice exists to remove.
2. **The descriptor is closed where the memory is released.**  `drm-destroy-dumb`
   drops the framebuffer, closes the dma-buf, unmaps and releases the handle, in that
   order: a descriptor left open is a GEM object the driver cannot free, which is the
   kind of leak that only shows up as memory that never comes back.
3. **A target knows whether clip-space +1 is its top or its bottom.**  This is the one
   thing this slice could not have guessed.  A framebuffer object the renderer owns is
   read back with `glReadPixels`, which hands back the *bottom* row first, and the
   readback reverses it -- so clip +1 must be the frame's top.  A target over a dma-buf
   is read by the CRTC as memory, whose first row is the frame's top and which GL calls
   `window y = 0` -- so clip -1 must be its top.  The target records which
   (`target-flip-y`), the quad positions and the scissor rectangles both follow it, and
   the scanout clause is what found it: with the wrong flag every frame was correct and
   upside down.
4. **A GPU frame is finished before it is flipped.**  `cf.render` gained
   `flush-target`: nothing for pixman (the pixels are memory), `glFinish` for the GPU.
   `glFlush` is enough for another GL reader and not enough for a display engine, and
   until phase 7 gives us explicit sync there is no cheaper honest answer.  The VT
   presenter calls it before `PAGE_FLIP`, so "the frame is in memory" is true when the
   flip is queued.
5. **The comparison of a scanout frame is of RGB.**  A dumb buffer is XRGB8888: the
   fourth byte is padding, pixman's ARGB target writes 255 there, the GPU's XRGB import
   leaves it undefined, and the CRTC ignores it.  A gate that compared it would fail
   for a reason no screen can see.

**Evidence.**  Gate **clause 28** (`scripts/render-scanout-gate.sh`,
`scripts/render-scanout-gate.lisp`) passes here: a card is opened without master, two
120x90 dumb buffers are created and mapped, one is exported (`fd 9`, and exporting
twice gives the same descriptor rather than a leak), the descriptor imports as a
`gles2-target`, and the same scene -- background, two rectangles and a 50% veil, drawn
through `cf.render` -- renders **11520 pixels all equal in RGB** to the reference
renderer's frame in the identical buffer, with the geometry checked through the
mapping's own words.  That is the whole scanout claim without a screen.  The suite goes
from 510 to **512 tests in nineteen suites** (`./scripts/run-tests.sh`, PASSED): one for
the two orientations (quad positions and scissor rectangles, both ways up) and one for
the dumb buffer's fourcc, which is a property of the kernel's interface rather than a
guess about a driver.  The gate is **26 passed, 0 failed, 2 skipped**; parity is
unchanged at headless **53** and nested **62** with descriptors `4 -> 4`; `check-loads.sh`
reports the image pure.  A headless tinywl with `--gl` renders and reads back through
`frame-pixel`, which is how the GPU path is exercised with no screen at all.

What this does not do: it has not been seen on a screen.  The console command is
`./scripts/tinywl.sh --drm --card /dev/dri/card1 --gl --launch weston-simple-shm`, and
until somebody runs it on VT 2 this slice has a frame that is provably the right frame
in the buffer the CRTC reads and no evidence that the CRTC shows it.  It also does not
cache textures per buffer (every client draw still uploads), does not add
`linux-dmabuf`, and does not touch KMS: the flip is still a legacy `PAGE_FLIP` with
two dumb buffers, and planes, atomic commits and direct scanout are untouched.  Nor is
it measured: no frame time, no CPU time, no comparison against pixman's cost at 4K.

The lesson: **the buffer a display reads does not agree with the buffer a renderer
reads, and only the display gets the last word.**  Every earlier slice compared frames
that the renderer itself read back, where a vertical flip cancels; the first target
whose pixels went somewhere else made the hidden convention visible, and it did so as a
picture that looked *plausible* -- a veil where a rectangle should be -- which is
exactly the kind of bug a review reads past and a byte comparison does not.
