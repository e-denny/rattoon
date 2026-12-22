# D81 — A client's buffer keeps its texture, and only what it damaged is re-read

**Date:** 2026-11-29
**Status:** accepted, gated headless
**Slice:** phase 5e — the GPU renderer's upload path

D77's last paragraph said the next slice was "a texture per buffer, invalidated by the
buffer's own damage", and the dma-buf half of the renderer already worked that way: an
import is made once per buffer per renderer and drawn many times.  The `wl_shm` half did
not.  Every draw called `upload-scratch`, which re-uploaded the client's whole mapping
into one texture the renderer reused for everything.  That was correct and it was the
wrong shape for a window: the same buffer is drawn many times — a full repaint, a repair
after a missed frame, every frame of a drag in which *other* windows did not change — and
a client that animates one small rectangle was re-reading every pixel of its buffer at the
frame rate.

**Decision.**

1. **A `wl_shm` buffer gets a texture of its own, per renderer, kept between frames.**  The
   scratch texture stays for what is genuinely transient — the cursor bitmap, a switcher
   thumbnail — which is drawn from octets we built and never see again.
2. **The upload is the damage the client named, in buffer pixels.**  The damage is recorded
   at commit (`NOTE-BUFFER-DAMAGE`, called from `SURFACE-COMMITTED`), converted from surface
   to buffer coordinates by `SURFACE-RECT-TO-BUFFER-RECT` — the seam's `TRANSFORM-MATRIX`
   read in the same direction both renderers already draw through, so the copy and the draw
   cannot disagree about which pixel is which.  Rectangles are unioned into one region with
   a generation count; a renderer whose copy is at the buffer's generation reads nothing at
   all, and a renderer that is behind reads the region.  A buffer with no cached texture
   uploads whole, whatever the damage says.
3. **The region is cleared only when every renderer's copy has caught up.**  It lives on the
   buffer, because that is where the client's statement was recorded; a second context (the
   gate opens two, and a compositor could swap renderers) must not find it empty and draw
   the pixels from before.
4. **Rows are uploaded one at a time unless they are already adjacent.**  GLES2 has no
   `GL_UNPACK_ROW_LENGTH`, so a rectangle that is not the buffer's full width, or a buffer
   whose stride is padded, is handed over a row per call.  This also removes a defect that
   was on the phase-5 list: a padded-stride client buffer would have drawn wrong under the
   old whole-buffer upload, and is read correctly now — untested, because no client here
   pads, so that stays an open item with a gate to write rather than a claim.
5. **The cache is countable.**  The renderer keeps `upload-count` and `upload-bytes` (calls
   and octets read from client memory), because a cache is a claim about *not* reading and
   the claim has to be measurable.
6. **A destroyed buffer's texture is freed, on both sides of the list.**  `BUFFER-DESTROYED`
   is the server's one hook for it — the framework frees the renderer's copy and the damage
   region — and closing a context frees every copy it still holds.  The server keeps the
   list opaque, the same arrangement `dmabuf-buffer-imports` has.

**Evidence.**  Clause 27 has a new case built from a new real client,
`tests/c-client/wayland-damage-client.c`: a 64x48 ARGB8888 buffer painted with a 2D ramp
(red rises with x, green with y, blue with x+y, so a misplaced or shifted row is visibly
wrong), then three small rectangles changed one at a time, each commit damaging only that
rectangle, then a commit that changes nothing.  Drawn by the reference renderer and by the
GPU, against the compositor's own frame clock.  **Measured**: the run read **13,188 octets**
— 12,288 for the whole buffer once, plus 900 for the three rectangles (10x6, 12x7, 9x9) —
in **23 calls** (1 + 6 + 7 + 9, one per damaged row); a **full repaint** forced after the
no-change commit read **0 calls, 0 octets** and painted every pixel of the window, and its
frame equalled the reference renderer's **byte for byte (160,000 bytes, all equal)**, with
the three rectangles counted in it (magenta 60 px, cyan 84, yellow 81).  Clause 27 is
**24 checks, 0 failed**, up from 14 — the whole sequence runs a second time with
`--transform 1`, the client damaging the same *buffer* rectangles while stating them in the
turned surface's coordinates, which is the surface-to-buffer conversion end to end with the
same 13,188 octets and 23 calls expected.  The case was then shown to *fail*, three times, on
purpose: with `NOTE-BUFFER-DAMAGE` removed the final frame differed from pixman's (a stale
ramp where the magenta rectangle should be) and the counters read 12,288 octets in one call;
with the "nothing changed" branch re-uploading, the final repaint read 1 call / 12,288
octets; and with the conversion ignoring the buffer transform, the *turned* case failed on
pixels (567 of 160,000 bytes differ) and on counters (13,360 octets, 27 calls) while the
untransformed one passed.  Suite **530 -> 531 tests** in twenty suites (seven assertions
in `wayland.test.render` pin the surface-to-buffer mapping: 1:1, buffer scale 2, a
90-degree turn, 180 degrees, a rectangle hanging off the surface, one entirely outside it,
and GTK's `(0 0 INT_MAX INT_MAX)` damage clipped to the buffer); gate **27 passed, 0
failed, 2 skipped**; clauses 26/27/28/29 = **13/24/12/33**;
parity headless **53**, nested **62**, descriptors `4 -> 4`; `loaded cl-rattoon`, purity
clean.

One defect was found in the gate itself while running it: clause 29's "the next frame
differs" photographed the frame one pump iteration (~1 ms) after the previous capture, which
for a client rendering at 60 Hz is a coin toss — a run under this slice caught two captures
with 12,305 non-black pixels each while weston's cube was turning.  The check now waits for
a commit that named damage (a `:after` method counts them) and only then takes the picture;
four consecutive runs since, in both third-party cases.

What this does not do: it does not evict — a texture lives until its buffer dies, so a client
that allocates a buffer per frame grows the cache per frame (bounded by the client's buffers,
and `wl_buffer` ids are the client's to reuse; eviction is the next question); it does not
cache what a *dma-buf* client's buffer contains (the import is a page table, not a copy, so
there is nothing to cache); it does not add `GL_UNPACK_ROW_LENGTH` or a padded-stride gate;
it does not make the upload asynchronous (a full 4K upload still blocks the frame, which is
what `draw=` in the frame log would show); and it does not touch direct scanout, atomic KMS
or the linux-dmabuf feedback objects.

The lesson: the same sentence can describe two implementations that differ by an order of
magnitude in work.  "Upload the client's pixels" was true of the whole-buffer path and is
true of this one; what changed is that the second version reads the four facts the protocol
already handed us — the buffer's identity, its pixels, the damage, and which renderer wants
it — instead of throwing three of them away at the draw call.
