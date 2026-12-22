# D77 — linux-dmabuf's server half: the global is a promise, and imports are made once

**Date:** 2026-11-28
**Status:** accepted, on hardware (a real dumb buffer's dma-buf, imported and drawn)
**Slice:** phase 5d — GPU clients

D72 recorded the shape: advertise only when the renderer can import, tell the client the
driver's own format list, treat the XML's error codes as the checklist, and wait for a
conversion shader before offering multi-plane formats.  This is that shape executed.  A
client's `wl_shm` buffer and a client's dma-buf now take the same road after the import:
the scene asks `buffer-pixel-width`, `buffer-pixel-height`, `buffer-opaque-p` and
`buffer-drawable-p`, and each kind of buffer answers for itself (D7's rule, one level
down from the renderer).

**Decision.**

1. **Version 3, not 6.**  `format` and `modifier` events are the whole of versions 1–3;
   `feedback` objects arrive in 4 and replace them, v5 adds an fd-bearing `format_table` and
   v6 the sampling-device request.  A client that binds 3 is told, truthfully, that there is
   nothing more to fetch — it never calls `get_default_feedback` and never waits for a
   `format_table`.  Raising the advertised version is a slice of its own, and this one is
   useful without it: the clients that must work (a fallback path for GTK and Qt, a
   `weston-simple-dmabuf`-shaped test) speak v3.
2. **The advertisement is the intersection of two lists.**  The eight single-plane 32-bit
   RGB formats this stack's texture program can sample (`AR24`, `XR24`, `AB24`, `XB24`,
   `RA24`, `RX24`, `BG24`, `BX24`) crossed with what `eglQueryDmaBufFormatsEXT` and
   `eglQueryDmaBufModifiersEXT` answered at open time.  A format the driver knows but no
   filter matched is dropped; a format that matched with an empty modifier list is offered
   with `DRM_FORMAT_MOD_INVALID`, because "we can import it with the layout the driver
   derives" is a different statement from "we have not heard of it".
3. **One plane, and no flags.**  A YUV or multi-plane format needs one EGLImage per plane
   and a conversion shader, so it is not advertised — the same rule as (2), one level down.
   (D78 corrects one reading of this: a *single-component* format can still have several
   *memory* planes, because a compressed layout keeps its metadata in another one.)
   A buffer whose `flags` say y-inverted or interlaced is answered with `failed`: this
   renderer does not draw that shape yet, and saying so is cheaper than a wrong picture.
4. **Import eagerly, at creation.**  `create` and `create_immed` import the planes into the
   renderer *before* answering, so "can this be drawn" is decided by the request that made
   the buffer.  The import is cached on the buffer, one per renderer (`EGLImage` + texture),
   and freed when the buffer dies or the context closes — never re-created per frame, which
   would throw away the point of the path it exists for.
5. **Failure is a protocol answer, not a disconnect.**  `create` sends `failed` and creates
   no `wl_buffer`; `create_immed` hands back a `wl_buffer` that cannot be drawn
   (`buffer-drawable-p` answers NIL) and sends `failed`, which is the recovery path the XML
   allows and a client can act on.  Only *argument* errors are fatal: the eight codes are
   checked in the XML's order, each naming itself.
6. **The server's own id range must be recycled.**  `create` carries no new id — the
   `created` event does — so the server allocates from `#xFF000000` upwards.  `destroy-resource`
   released only client-chosen ids and left server-chosen ones to run out; one buffer per
   `create` at 60 frames a second would exhaust 16 million ids in about 77 hours.  It now
   releases both, without a `delete_id` for an id that was never the client's.
7. **The release is the buffer's own.**  `claim-buffer`/`release-buffer` are generics in the
   server; the shm method flips a flag and the dma-buf method sends `wl_buffer.release` from
   its own event method.  The surface code no longer says "shm" anywhere, which is what lets
   a buffer kind added later be released correctly without touching it.

**Evidence.**  Clause 29 (`scripts/render-dmabuf-gate.sh` + the Lisp client in
`scripts/dmabuf-client.lisp`) runs the whole path on this machine, in one image but across a
real socket: the client allocates a 64×48 XRGB8888 libdrm dumb buffer (pitch 256), writes
four quadrants — red top-left, blue top-right, white bottom-left, green bottom-right — exports
it with `drmPrimeHandleToFD` and describes plane 0 through the protocol.  **27 checks, 0
failed.**  A pixman compositor offers no `zwp_linux_dmabuf_v1` (and still offers `wl_shm`);
a GPU one offers it at version 3, with 7 formats and `XR24` + `LINEAR` among them; `create_immed`
draws the client's buffer **identical to the reference renderer's frame, 120,000 bytes all
equal**, with the four colours counted (red 768, blue 768, white 768, green 768) and each
quadrant's pixel read where the client put it (`#xFFFF0000` top-left, `#xFF0000FF` to its
right, `#xFFFFFFFF` *below* it) — so neither a channel swap nor a row flip can pass.
`create` does the same on an id from the server's range (**buffer 4278190080**) with the same
frame equal.  The XML's error codes answer themselves, each from a client request that has to
be refused: an unadvertised format (`NV12`) is `INVALID_FORMAT` (4), a gap in the plane indices
is `INCOMPLETE` (3), one plane index twice is `PLANE_SET` (2), plane index 9 is
`PLANE_IDX` (1), a zero width is `INVALID_DIMENSIONS` (5), a stride of 4 for a 64-pixel plane
is `OUT_OF_BOUNDS` (6) and a second `create` on one params object is `ALREADY_USED` (0).
None of them crashes, and the compositor serves the next case normally.  The eighth code,
`INVALID_WL_BUFFER`, is deliberately never sent: `create_immed` answers a refused import with
a failed `wl_buffer` and a `failed` event instead, which is the recovery path the XML allows.  Suite **521 -> 528 tests in twenty suites** (the new
`wayland.test.dmabuf`: the filter, the empty-modifier rule, `MOD_INVALID`, names and the
alpha rule, a renderer with no import path, drawability before and after an import, and the
reference renderer refusing a dma-buf); gate **26 -> 27 passed, 0 failed, 2 skipped**; parity
headless **53**, nested **62**, descriptors `4 -> 4`; `loaded cl-rattoon`, purity clean.

What this does not do: no feedback object (v4+), so a client that insists on `main_device`
and tranches cannot bind higher than 3 — which is most modern toolkits' *preferred* path but
not their only one.  No `set_sampling_device` (v6), no multi-plane or YUV import, no
y-invert/interlaced handling, and no `linux-dmabuf` feedback for direct scanout.  The
per-buffer texture cache is still absent for `wl_shm` buffers, so a client that paints in
place still pays an upload per draw; the dma-buf path does not, because its texture is made
once.  And no third-party client has been put in front of it yet: the gate's client is the
one in this repository.

The lesson: **a global is a promise, and the promise has to be made by the thing that keeps
it.**  The format list is the driver's, the version is the lowest one that says everything
true, and the import is attempted at the request that creates the buffer — so there is no
state in which the compositor has told a client it can draw something it cannot.
