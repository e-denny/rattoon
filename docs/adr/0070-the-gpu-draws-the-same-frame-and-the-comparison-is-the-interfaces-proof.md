# D70 — The GPU draws the same frame, and the comparison is the interface's proof

**Date:** 2026-11-28
**Status:** accepted
**Slice:** phase 5b — the GLES2 renderer's drawing half

5a gave the renderer interface a second implementation that could be opened and asked
questions.  This slice makes it draw: a target is a framebuffer object with an RGBA8
texture, a client's `wl_shm` buffer becomes a texture, a solid rectangle is a quad or
a scissored clear, the cursor's bitmap is a texture with alpha, and the eight buffer
transforms are the seam's own matrix table turned into texture coordinates.  Nothing
above the interface changed except that a compositor now has a renderer.

**Decision.**

1. **A compositor has a renderer, and every target it makes comes from it.** The
   headless backend's compositor gained a `renderer` slot, defaulting to the
   reference renderer, so a phase-4 session is unchanged and a GPU session passes its
   own.  There is one place that answers `which renderer is this session's`, and it is
   the same place that makes the target -- a session cannot end up with a target from
   one renderer and a frame drawn by another.
2. **The comparison is the acceptance test, and it is exact.** A client's buffer at
   five different geometries and a scene with an opaque stack, a translucent veil and
   the software cursor are drawn twice, by both renderers, and the bytes compared with
   no tolerance: six cases, six identical frames.  A tolerance is a decision for
   whoever finds the first case that needs one -- `differs by one LSB on a blended
   edge` should be argued from evidence, not granted in advance -- so the gate prints
   the first differing byte, that pixel's two words and the neighbourhood when it
   fails.
3. **The GLES2 entry points come from libGLESv2, the EGL extensions from
   `eglGetProcAddress`.**  Both work with Mesa, and 40 hand-fetched pointers through
   `foreign-funcall-pointer` would be 40 chances to get a signature wrong.  The EGL
   extensions are not exported by any library, which is why those still go through
   `eglGetProcAddress`; the GL functions are what the ES library exists for.
4. **XRGB8888 is uploaded as RGBA and its alpha is forced in the shader** (a uniform
   flag), because GLES2 has no `UNPACK_ROW_LENGTH`: the stride is four bytes whatever
   the format byte says, so the fourth channel is read and then discarded rather than
   trusted.  ARGB8888 keeps its premultiplied alpha, and blending is
   `ONE, ONE-MINUS-SRC-ALPHA` on both paths, which is what premultiplied means.
5. **The clip is copied, and drawing is one quad per scissor rectangle.**  pixman
   copies a clip region into the image and the seam promises that a renderer copies;
   GL's scissor is one rectangle, so a clip that is not one rectangle becomes one draw
   per rectangle -- which a compositor wants anyway, because those rectangles are
   damage boxes.

**Evidence.**  `scripts/render-equivalence.sh` and `scripts/render-equivalence.lisp`
are gate clause 27, and they pass here: a real libwayland client's 64x32 buffer drawn
by the GPU equals pixman's frame byte for byte at 1:1 (160,000 bytes), magnified on a
scale-2 output (640,000), at buffer scale 2 on a scale-2 output (640,000), through
transform 90 (160,000) and transform 180 (160,000); and the scene -- an opaque stack,
a translucent veil, and the software cursor at (33,22) -- is 43,200 bytes, all equal.
A before/after of one of them: the same four-quadrant buffer's device pixels came out
`#xFFFF0000`/`#xFF00FF00`/`#xFF0000FF`/`#xFFFFFFFF` in both, and the veil case (a 50%
grey over green, then a premultiplied blend) matched with **zero** differing bytes
where rounding was most likely to show.  The unit suite grows from 506 to **510 tests
in nineteen suites** (`./scripts/run-tests.sh`, PASSED): four pure-geometry tests that
need no GPU -- clip-space corners with y up, texture coordinates through the seam's
transform table for four of the eight transforms, a clip region into bottom-up scissor
rectangles with the outside ones dropped, and a readback that must be reversed and
byte-swapped to mean what a pixman target's octets mean (the one place where a wrong
answer silently mirrors an image).  The gate is **25 passed, 0 failed, 2 skipped** (clause 22 has no
vkms; clause 25's seat belongs to another compositor); parity is unchanged at headless
**53** and nested **62** with descriptors `4 -> 4`; `check-loads.sh` still reports the
image pure, because libEGL and libGLESv2 are loaded on demand and nothing in the build
maps libwayland.

Recompiling the whole tree for this slice also found three docstrings split by an
unescaped quote -- `client-reported-damage` and `drm-await-flip` (both from the
frame-log slices) and a helper in the modeset suite -- where the prose after the
quote was being read as code: harmless
at runtime on SBCL, but it truncates `documentation` and fills the build with
`undefined variable` warnings whose names are English words.  Fixed with the
project's own substitute (`` `…' ``), and the whole tree now compiles without a single
such warning.

What this does not do: it does not put GL on the screen.  The target is a framebuffer
object with its own texture, not a target over a dma-buf, so the scanout path is still
pixman's; `linux-dmabuf` does not exist yet, so a GPU client still falls back to
`wl_shm`; and the texture is uploaded per draw rather than cached per buffer, which is
the next slice's obvious optimisation (a frame with ten windows uploads ten times).
It measures no frame time, so nothing here says the GPU is faster -- only that it is
the same picture.

The lesson: **an interface is proven by a comparison, not by a second implementation
compiling.**  Every cheap-looking difference between the two renderers that had to be
made explicit -- y up versus y down, row order in a readback, R and B swapped in a
premultiplied word, the clip copied rather than referenced, an undefined X byte
discarded by a shader instead of trusted -- was a place where a mirror image, a blue
face or a stale corner would have shipped silently.  Six byte-identical frames are
worth more than six days of review.
