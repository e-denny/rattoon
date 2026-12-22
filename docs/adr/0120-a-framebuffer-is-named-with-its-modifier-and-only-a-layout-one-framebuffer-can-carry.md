# D120 — A framebuffer is named with its modifier, and only a layout one framebuffer can carry

**Date:** 2026-11-30
**Status:** both defects found and fixed; the framebuffer is accepted by card1 in a probe;
**the atomic commit on a real screen is the next run**.
**Slice:** the refusal D119 made audible

`/tmp/console15.log`, same command as D118/D119: the session survived (35 s, client on screen,
`cursor=plane` 1057/1057) and the card named its refusal --

    vt: no direct scanout (import): DRMMODEADDFB2WITHMODIFIERS on /dev/dri/card1 failed:
    Invalid argument (errno 22)

Two causes, and neither was the memory: `drmPrimeFDToHandle` had succeeded.

1. **The client's buffer was a three-plane layout.**  Decoded from `drm_fourcc.h`'s AMD_FMT_MOD
   bits: the modifier the Vulkan client picked, `#x200000440517901`, has `DCC` and `DCC_RETILE`
   set -- main surface, displayable DCC surface, pipe-aligned DCC surface.  Our framebuffer path
   fills one plane.  The card refused a framebuffer that named a third of the memory it was
   asked to scan.
2. **`drmModeAddFB2WithModifiers` was called with `flags = 0`.**  `DRM_MODE_FB_MODIFIERS` is
   what makes the modifier array mean anything; measured on card1, with the same buffer, the
   call is EINVAL without it and accepted with it.  Latent since D96: `drm-gate`'s dma-buf
   check uses LINEAR, which passes either way.

**What changed:**

- `drm-fb2-flags`: `DRM_MODE_FB_MODIFIERS` whenever there is a modifier, nothing when there is
  not.  A modifier without the flag is not a stricter request; it is the request the kernel
  refuses.
- `dmabuf-modifier-planes`: how many planes a layout describes -- one for LINEAR and
  MOD_INVALID, one for an AMD modifier without DCC, two with `DCC`, three with `DCC_RETILE`;
  another vendor's modifier is taken at its word.
- `dmabuf-feedback-formats` now also drops the layouts this scanout cannot *name*: a client is
  offered only modifiers a single framebuffer can carry, so its choice and our framebuffer
  agree.  This is D118's rule completed: not "what the plane lists", but "what the plane lists
  and this path can describe".

**Measured against the real card, in the agent's session** (a throwaway probe: a headless GL
session with the card's own table, `weston-simple-vulkan -f -o` launched into it, then
`drmPrimeFDToHandle` and `drmModeAddFB2WithModifiers` on the client's own buffer):

    client buffer 3840x2160 #x34325258 modifier #x200000000401901 pitch 15360 offset 0 fd 16
    flags 0 (what the compositor used to send): id NIL errno 22
    flags DRM_MODE_FB_MODIFIERS:                id 162 errno NIL

The client now picks `64K_S` -- single-plane, tiled, listed by the plane -- instead of the DCC
layout, and **the card accepts the framebuffer**.  600 tests, 0 failed (two new: the layout's
plane count and the feedback filter; the flag rule); `check-loads`, purity and `drm-gate`
(55 checks) unchanged.

**What this does not do.**  It does not support DCC scanout: a three-plane framebuffer is now
*not offered* rather than mis-named, and naming all four planes is its own decision if a client
ever needs it.  It has not run a real screen yet: the atomic commit that assigns this
framebuffer to the primary plane is the next run, and `refused an atomic commit` (D103) is what
would say so.  It does not verify the pixels -- a tiled buffer named with the wrong stride would
still be accepted some of the time, so the walk has to *look* at the screen as well as read
`direct=`.

**The lesson.**  "The plane's IN_FORMATS lists it" answers a question about formats, not about
framebuffers.  Two more things had to be true and neither was written down anywhere: the kernel
must be told the modifier is a modifier, and the layout must fit in the planes we are prepared
to name.
