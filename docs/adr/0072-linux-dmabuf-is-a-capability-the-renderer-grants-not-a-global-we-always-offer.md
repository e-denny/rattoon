# D72 — linux-dmabuf is a capability the renderer grants, not a global we always offer

**Date:** 2026-11-28
**Status:** accepted (the bindings are in; the server side is the next slice)
**Slice:** phase 5d — GPU clients

Phase 5's remaining exit-gate item is a client that hands us dma-bufs instead of
`wl_shm`: GTK 4.16's GSK defaults to Vulkan on Wayland, Qt 6 renders through QRhi, and
`vkcube` is a Vulkan client -- none of them ever asks a compositor for EGL, and all of
them ask for `zwp_linux_dmabuf_v1`.  Until it exists they fall back to `wl_shm`, which
phase 4 serves, and that fallback is why nothing has broken.

**Decision.**

1. **Advertise the global only when the renderer can import.**  A `zwp_linux_dmabuf_v1`
   global is a promise that `create_params` will produce a buffer the compositor can
   draw; a pixman session cannot import one, so it must not offer the interface at all.
   This is D69's framing made operational: the capability is the renderer's
   (`check-gles2-renderer`, the driver's format/modifier list), and the protocol half
   asks it rather than assuming it.
2. **The format and modifier feedback is the driver's own answer**, not a table we
   curate: `eglQueryDmaBufFormatsEXT` and `eglQueryDmaBufModifiersEXT` (5a) are what
   the client is told, so "we said we could import it" and "we can import it" cannot
   drift.  A format with no importable modifier is offered with none, which is a
   different statement from not offering the format.
3. **The XML's error codes are the validation checklist.**  `zwp_linux_buffer_params_v1`
   declares `already_used`, `plane_idx`, `plane_set`, `incomplete`, `invalid_format`,
   `invalid_dimensions`, `out_of_bounds` and `invalid_wl_buffer`; each is a check the
   server has to make before a texture exists, and each is a condition a malicious
   client can otherwise turn into a read of memory it does not own.
4. **Multi-plane formats wait for a shader.**  A single-plane 32-bit buffer imports as
   one EGLImage and is drawn with the texture program 5b already has; a YUV buffer
   needs one EGLImage per plane and a conversion shader, so those formats are simply
   not advertised yet.  Refusing to offer what we cannot draw is the same rule as (1),
   one level down.

**Evidence.**  The bindings are generated and compile: `cl-wayland-protocols.asd` now
declares `linux-dmabuf-v1` as a `:wayland-protocol` component, and the generated file
exports `zwp-linux-dmabuf-v1.{create-params,format,modifier,...}`,
`zwp-linux-buffer-params-v1.{add,create,create-immed,set-sampling-device,created,failed}`
with the XML's error enums, plus the feedback interfaces.  `cl-wayland-client` already
marshals an `:fd` argument (`wl_shm.create_pool` passes one), so the self-test client
this slice needs can be Lisp rather than C.  `./scripts/run-tests.sh`: 19 suites, 512
tests, 0 failed; no global is added yet, so every client still falls back to `wl_shm`
exactly as before.

What is not built yet, in the order it has to be: a `dmabuf-buffer` type in `cf.render`
(planes, fourcc, modifier, one imported texture per renderer) so a client buffer is
imported once rather than per frame; `cf.dmabuf` (the global, the params state machine,
the `wl_buffer` resources, the feedback objects); the GL `composite-buffer` method for
that buffer type and `buffer-drawable-p` learning the difference; and a self-test client
with gate clause 29 -- a client hands us a linear buffer, we draw it, and the frame
matches what the client wrote.

The lesson: a protocol that transfers GPU memory is a *capability negotiation*, not an
interface version.  The right question was never "which version does the client speak"
but "can this session draw what the client is about to hand over" -- and the answer is
one function the renderer already had to answer for its own scanout.
