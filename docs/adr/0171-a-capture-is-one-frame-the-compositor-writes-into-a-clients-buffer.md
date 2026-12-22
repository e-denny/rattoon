# D171 — A capture is one frame the compositor writes into a client's buffer

**Date:** 2026-12-05
**Status:** implemented (phase 6).
**Slice:** `wlr-screencopy` v3 and a screenshot client

Every protocol in this phase so far moved geometry *into* the compositor: where a surface
is, how large an output is, what density to draw at.  `wlr_screencopy_manager_v1` is the
one that moves pixels *out*, and it is the consumer half of the frame work: a screenshot
tool, a recorder or a portal asks for an output's frame and gets exactly what the screen
shows.

**A capture is one object and one copy.**  The manager makes a frame object for an output
or a region of it; the frame announces the `wl_shm` buffer shape it needs, ending with
`buffer_done` at version 3; the client allocates that buffer and sends `copy`; the frame
answers `flags` and `ready` (or `failed`) and is then spent.  There is no persistent
capture state on the manager and no second frame from one object, so the manager's
destruction correctly leaves its frames usable: a frame's answers come from the output it
named and the compositor's pixels, not from the manager.  A second `copy` on one frame is
`already_used`; a buffer whose size or format does not match the announcement is
`invalid_buffer`.  Both are protocol errors on the frame and disconnect the client, because
a buffer that does not fit would either read past the frame or write past the client's
mapping, and no later request can repair that.

**The compositor answers two questions.**  `screencopy-output-geometry` says how large an
output's frame is in layout coordinates and at what scale, so the announced buffer is the
target's own device size; `screencopy-frame-octets` returns the pixels.  The framework's
answers are the target it renders into, which makes the capture honest for a headless
session and for a nested one alike: a nested session captures the parent's buffer it is
drawing into, which is what the parent is showing.  A frame that is due is rendered before
the pixels are taken, so a capture between a client's commit and the next idle render
reports the committed pixels rather than the older ones.  The timestamp is the presentation
clock `presentation-time` already announces -- CLOCK_MONOTONIC -- sampled at the copy,
because a headless target has no vertical retrace to wait for.

**Writing into a client's pixels needs a second mapping.**  A `wl_shm` pool is mapped
read-only in this server, which is the whole of the render path's need and the safe default
for a client's memory.  A capture is the one request that must write into a client's pool,
so `shm-pool-writable-mapping` maps the same file read-write the first time a copy needs it
and drops the mapping when the pool is resized or released: a stale mapping shorter than a
grown pool would let a buffer created after the resize point past its end.  The copy itself
is one `memcpy` per row through both strides, and a file that refuses a writable mapping --
sealed, or opened read-only -- is the frame's `failed` event rather than an error in this
image.

**Three things the protocol asks for that this slice does not deliver, and says so.**
`overlay_cursor` is recorded and not honoured in the exclusion direction: the captured
frame is the composited frame, so a compositor that draws its pointer always includes it,
and one that uses a hardware cursor plane cannot.  `copy_with_damage` answers at once with
the whole captured rectangle as damage: the compositor keeps no per-manager damage log, so
"everything changed" is true and costs the client a full copy rather than a partial one.
Only `wl_shm` buffers are offered, so no `linux_dmabuf` event is sent and a client cannot
ask for a dma-buf copy -- version 3 is still advertised, because `buffer_done` is what
tells a client the buffer list ended.  A region is in layout coordinates and is clipped to
the output; a region that clips to nothing is `failed` before any buffer shape is sent.

**The consumer is a client, and a separate process.**  `scripts/screenshot.lisp` is an
ordinary `wayland.client` program: it binds the manager, `wl_shm` and the first advertised
`wl_output`, allocates the announced buffer, copies one frame and writes the pixels as a
PNG.  `scripts/screenshot.sh` runs it, and `scripts/screenshot-gate.sh` runs the real tool
as a child process against a headless compositor with a window in it, decoding both PNGs
and checking their pixels.  `wayland.client` gained the six request methods the tool needs
and nothing else; choosing among several outputs, naming an output, and the portal's
screencopy path remain product decisions with their own consumers.

**What this slice does not claim.**  One output is rendered, so a capture of the announced
second output answers `failed` rather than a copy of the first output's contents; that is
the honest answer and it is tested.  A region capture with a scaled output multiplies by
the output's integer scale, and there is no transform support to convert through.  No live
third-party client (grim, a recorder) was driven; the evidence is the client library's own
tool as a separate process, raw-wire tests, and pixel comparisons.

**Landed.**  `cl-wayland-protocols` generates `wlr-screencopy-unstable-v1`.  The server's
`wlr-screencopy.lisp` holds the manager and frame state machines, the clipping, the copy and
the two compositor generics; `objects.lisp` holds the classes and the output's scale;
`shm.lisp` holds the writable mapping; `events.lisp` sends the six events.  The framework
sets the output's scale, defines `cf-output` so a resource knows its compositor, advertises
the global, answers both generics from its target and renders a due frame first.
`cl-wayland-client/src/screencopy.lisp` sends the requests.  Eleven tests cover the buffer
events at v3 and v1, a whole-output copy with pixel checks, a clipped region, a region that
clips away, `copy_with_damage`, both protocol errors, manager destruction, a second output
that cannot be captured, and the client library's own capture.  The full suite is 31 suites
and 1018 tests, all passing.
