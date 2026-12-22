# D95 — A dma-buf becomes a framebuffer, and the card is asked first

**Date:** 2026-11-29
**Status:** accepted and measured on `card1`: **53 checks, 0 failed** in the no-master gate,
and this card will name a linear XRGB dma-buf as a framebuffer.
**Slice:** phase 5, step 5g -- direct scanout, starting with the question that decides its shape

Phase 5's exit gate asks for "direct scanout for a fullscreen 1080p client, disengaging on
popup". Nothing in D83's slice could do it, and the reason is two ioctls deep: this code could
*export* a GEM handle as a dma-buf (`DRM_IOCTL_PRIME_HANDLE_TO_FD`, for the GL renderer's import)
but could neither take the other direction nor name a framebuffer with a format. A client's
buffer is only scannable if it can become a `drmModeAddFB2` framebuffer, and `ADDFB2` is a
different call from `ADDFB`: it takes a fourcc and per-plane handles/pitches/offsets, and with
`WithModifiers` a layout, where `ADDFB` takes a depth and a bits-per-pixel.

**What landed.** `DRM-IMPORT-DMABUF` (`PRIME_FD_TO_HANDLE`), `DRM-RELEASE-DMABUF-IMPORT`
(`GEM_CLOSE`), and `DRM-ADD-FRAMEBUFFER2` (both ADDFB2 forms, with an optional `MODIFIER` and an
`OFFSET` for a plane inside a larger allocation) -- generics over a device, so a recording device
answers them instead of the kernel (D85's rule). Plus `DRM_FORMAT_MOD_LINEAR`, because a linear
buffer may still have to say so.

**What the card said.** The gate's new clause exports the connector's own dumb buffer and imports
it straight back, then names it both ways:

| | |
|---|---|
| export | descriptor **6** for a 3840x2160 XRGB buffer, pitch 15360 |
| import | GEM handle **1** -- and that is `DRM-EXPORT-DMABUF`'s own handle: **the same GEM object** |
| ADDFB2 | fourcc `0x34325258` (XR24) names framebuffer **163** |
| ADDFB2 + explicit `LINEAR` modifier | framebuffer **163** again |

So this driver will scan a dma-buf that arrived as a descriptor, which is the whole architectural
question: direct scanout is a plumbing slice here, not a redesign. Nothing was set on a CRTC, the
connector's state in `/sys` is identical before and after, and the descriptor count is flat.

**The fact worth keeping.** Importing a buffer *this device exported* hands back the same handle
number, because it is the same GEM object and the kernel has one reference count for it. "Close
what you opened" is therefore wrong for PRIME on a single device: closing that handle would
empty the scanout buffer still being flipped. The probe compares the two handles and only closes
one it created, and that rule belongs to the caller that will import a *client's* descriptor --
where the handle is genuinely new, because the memory came from another process.

**What this does not do.** It does not assign a plane, does not touch a client's buffer, and does
not make direct scanout happen: it answers the question that decides how the rest is written.
A GPU client's buffer is the real subject and it is not linear -- `IN_FORMATS` and
`IN_FORMATS_MODIFIERS` say which layouts the plane accepts, and reading those blobs is the next
step, because "ADDFB2 accepted LINEAR" says nothing about a tiled or compressed buffer and a
toolkit will hand us one. Other formats (ARGB, and the YUV formats a video client exports) are
the same question asked again, and `vkcube`'s modifier is the one that will actually arrive.

**The lesson.** Ask the card before building the machinery around it. This cost one gate clause
and answered in seconds what a plane-assignment slice would have discovered after the plane code
was written: the import path works, the modifier path works, and the trap is a handle that is
shared rather than new.
