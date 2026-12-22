# D78 — A compressed buffer has more memory planes than its fourcc has components

**Date:** 2026-11-28
**Status:** accepted, confirmed on hardware (the client draws on the VT)
**Slice:** phase 5d — GPU clients

D77's first third-party test found this within minutes of a real session: `cl-tinywl
--drm --gl` on VT 2 with `weston-simple-dmabuf-egl`, and the screen stayed empty.  The
log said why: `protocol error on object 9 (code 3): format XR24 needs exactly one plane,
index 0; 2 planes were added, indices 1, 0`.  My own client had only ever described a
linear dumb buffer, so it added one plane and the check passed; weston's client adds one
`add` per plane **GBM reports**, and on this driver an XRGB8888 buffer allocated with the
first modifier we advertised has two.

**What the second plane is.**  A probe of the same client against a headless gles2
compositor recorded every `add`: `format XR24`, 256x256, modifier `#x02000044051BA01` (an
AMD GFX11 tiling modifier), plane 0 at offset 0 with stride 1024, plane 1 at offset 262144
with stride 512 and its own descriptor of 65536 bytes.  262144 is exactly 256 colour rows
of 1024 bytes, and 512 bytes across 128 block rows is DCC metadata — second `add` is the
compression metadata that the same allocation carries.  So a fourcc names *components*,
and a modifier names a *layout* that can have more memory planes than that.  The XML's "one
`add` per plane" is per memory plane; reading "required by the drm_fourcc format code" as a
count disconnects a correct client.

**Decision.**

1. **Planes are memory planes.**  The params state machine requires at least one, at most
   four, indices consecutive from zero with no gap, and one modifier for all of them (the
   XML's v5 rule).  It no longer requires the count to equal the fourcc's component count.
   The count is the allocator's statement about its own memory; a gap or a mixed modifier
   is still `incomplete` / `invalid_format`.
2. **Every plane goes to EGL, in order.**  Measured on this driver: plane 0 alone with the
   modifier is `EGL_BAD_MATCH`, plane 0 and plane 1 with the modifier is accepted, and the
   same two planes with no modifier is `EGL_BAD_ATTRIBUTE`.  The metadata plane is part of
   the image, not a formality.
3. **The EGL plane keys are a table, not an arithmetic sequence.**
   `EGL_DMA_BUF_PLANE{0,1,2,3}_FD_EXT` are `0x3272, 0x3275, 0x3278, 0x3440` — plane 3 sits
   after the modifier block — and the modifier keys run `0x3443 + 2n`.  D77's importer
   computed `plane0 + 2n` for the plane keys, which is plane 0's *pitch* for plane 1, and
   that turned a valid two-plane import into `EGL_BAD_PARAMETER` — the same attributes
   written by hand were accepted.  The keys are spelled out now, with the measurement in
   the comment.
4. **A metadata plane's extent cannot be checked like the colour plane's.**  Plane 0 is
   checked exactly (`offset + stride * (height - 1) + width * 4` inside its dma-buf); a
   later plane has a block stride that has nothing to do with the image width (512 here),
   and its row count is not derivable from the fourcc, so the check is that its first row
   is inside the buffer and that the stride is positive.  The driver's import is the check
   that the layout is one it can map.

**Evidence.**  The same weston client, headless against a gles2 compositor: before the
fix, four `create` requests each answered `failed` and the client printed "Error:
zwp_linux_buffer_params.create failed." and exited 1; after it, the client creates its four
buffers, maps a toplevel, and a captured frame holds its colours — **red 874 px, blue 854
px, 12,240 non-black** — with the surface's current buffer answering `DMABUF-BUFFER`.
Clause 29 now runs that client as its fifth case (skipped, not failed, when
`weston-simple-dmabuf-egl` is not installed) and checks the buffer's type, that its window
is on screen, and that the next frame differs: **30 checks, 0 failed**.  (It first counted
saturated red and blue, which was 0 on one run only because the gradient square sat where
the visible 200x150 corner did not include it; the animation is the non-vacuous check that
does not depend on where the square is.)  The gate's own INCOMPLETE case changed from "two planes
for a one-plane format" (now legal) to "plane 2 without plane 1" (a genuine gap).  Suite
unchanged at **528 tests in twenty suites**; gate **27 passed, 0 failed, 2 skipped**;
clauses 26/27/28 unchanged; parity headless **53**, nested **62**, descriptors `4 -> 4`;
`loaded cl-tinywl`, `loaded cl-rattoon`; purity clean.

**Confirmed.**  The user re-ran the same VT-2 session with the fix and reported "I now see
the multi-colored cube going diagonally across the top left corner of the screen -- looks
good": weston's own client, drawing from the dma-buf it allocated with GBM, read by the
CRTC through this compositor's import.

What this does not do: multi-plane *fourccs* (YUV) are still not advertised — the import
could describe them now, but the shader samples one texture and a conversion shader is the
missing half.  A metadata plane's whole extent is still not validated, only its first row.
`flags` (y-invert, interlaced) are still refused with `failed`.  And a client that adds
planes out of order (3, then 0, 1, 2) is accepted — the XML allows any order, and the sort
makes the indices consecutive — but no client has been seen doing it.

The lesson: **a format is not a plane count.**  "Single-plane format" was read as "the
client will send one plane", and the two are different statements about different things —
the fourcc's components and the allocator's memory.  A gate whose only client allocates
linearly cannot tell you the difference; a real client did, in one `add`.
