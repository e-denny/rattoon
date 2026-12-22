# D119 — The descriptor belongs to the buffer; a refused import composites

**Date:** 2026-11-30
**Status:** crash fixed and tested locally; **the card walk is the next run** (the same command as
D118).
**Slice:** the crash in the first run with a covering dma-buf client

`/tmp/console14.log`, the D118 command with `weston-simple-vulkan -f -o`: the client connected,
`surface 3 fullscreen at 3840x2160`, mapped -- and left.  Then the session died:

    tinywl: DRMPRIMEFDTOHANDLE on /dev/dri/card1 failed: Bad file descriptor (errno 9)

Two defects, the second hidden behind the first:

1. **The plane's descriptor was closed before the plane was asked for it.**  `import-buffer`
   closed the buffer's plane descriptors once the renderer had imported them ("EGL holds its
   own reference now; ours goes back"), and set each fd to -1.  Direct scanout then called
   `drm-import-dmabuf` on -1.  Latent since D97 built the scanout path and unreachable until a
   client's buffer actually covered the output, which D118 made happen.
2. **A refused import ended the session.**  `ensure-vt-direct-framebuffer`'s import was outside
   any handler, so the `drm-error` propagated out of the presenter, out of the frame loop, and
   into `main`'s error path: a client's unnameable memory could kill the compositor.  (The
   framebuffer path below it *did* have a handler, whose comment already said "the import goes
   back and the frame composites" -- and then re-signalled.)

**The fix.**  A descriptor is the buffer's, for the wl_buffer's whole life: EGL is finished with
it after the import (the driver's object holds the memory), the scanout is not (naming that
memory to a plane is `drmPrimeFDToHandle` on the same descriptor), and `destroy-dmabuf-buffer`
closes it.  Failure paths still close immediately.  Below that, a refused import answers NIL
and keeps the card's own words; `vt-output-present-frame` turns it into one logged refusal of
its own kind -- `vt: no direct scanout (import): ...` -- and a composited frame.

**Measured (in-process, no card):** 596 -> 598 tests, 0 failed.  A buffer that was imported
keeps its descriptor open and closes it at its death (the crash, as a regression test), and a
card that refuses the import composites, names `:import`, and keeps
`IMPORT-DMABUF on ... failed: Bad file descriptor (errno 9)` for the log instead of ending the
session.  The rehearsal that measures the client side now prints what it could not before:

    client buffer: #x34325258 modifier #x200000440517901 at (0, 0) 3840x2160
    plane descriptor still open: 19 (the scanout imports this one)
    plane says it will scan it: T

`check-loads`, purity and `drm-gate` (55 checks) unchanged.

**What this does not do.**  It has not run on card1: whether the card accepts the framebuffer
and the atomic commit is still unmeasured, and it is the next run.  It does not remember a
refused import -- the attempt is made again on the next frame (one line, because the refusal is
logged once per kind), which is right for a transient and slightly wasteful for a permanent
one.  It does not address why the client left; the rehearsal at the same 3840x2160 with the
same table kept it running, so the buffer that could not be named is the leading candidate,
and the next run's log will say.

**The lesson.**  An import does not take ownership of a descriptor, and a resource with two
consumers needs one agreed lifetime.  The second consumer found the door closed, and the
failure was not reported as a refusal but as the end of the process.
