# D264 — A dma-buf buffer outlives its wl_buffer resource while a surface shows it

**What was wrong.**  With D263 fixed, xterm mapped and painted its prompt, and then
after a few seconds the frame's active background `#1e1e1e` showed where the terminal
had been.  Clicking the window made it appear again briefly.  The live session on TTY2
answered the question through the eval channel: the focused xterm surface was mapped,
its scene node was visible with opacity 1 and the right rectangle, and its frame
still held the window -- but `SURFACE-CURRENT-BUFFER` was a `DMABUF-BUFFER` whose
resource was destroyed (`RESOURCE-DESTROYED-P` true, id 37), with
`DMABUF-BUFFER-PLANES` empty and `DMABUF-BUFFER-IMPORTS` NIL.  The scene asks
`BUFFER-USABLE-P`, whose default method answers `(not (resource-destroyed-p buffer))`,
so the draw item became unavailable and only the frame background was painted.

**Why it was a dma-buf-only bug.**  Xwayland on the GPU path creates a linux-dmabuf
`wl_buffer` per window update, attaches and commits it, and destroys the `wl_buffer`
resource -- the protocol explicitly allows destroying a buffer before `wl_buffer.release`
as long as the storage is not reused, and says the surface contents stay until the
surface replaces or removes them.  `wl_shm` buffers already had the retention rule from
D183/D232: `RETAIN-BUFFER`/`UNRETAIN-BUFFER` hold the pixels while a surface shows
them, `FAILED-P`/`FINISHED-P` distinguish a failed create from a finished lifetime,
and `BUFFER-USABLE-P` answers from that state rather than from the resource id.
`DMABUF-BUFFER` had none of it: its destroy function released the renderer's EGL
imports and closed the plane descriptors immediately when the resource id went away.

**The decision.**  Give `DMABUF-BUFFER` the same two-step lifetime as `SHM-BUFFER`:
`RETAINED` counts surfaces showing it, `FINISHED-P` makes finishing idempotent,
`DESTROY-DMABUF-BUFFER` only marks the resource gone and `FINISH-DMABUF-BUFFER`
releases the renderer's imports and closes the plane descriptors when the resource is
destroyed and the last surface has moved on.  `BUFFER-USABLE-P` for a dma-buf answers
false once it is finished or failed, and true while retained; `BUFFER-DRAWABLE-P` asks
that server question instead of `(not (resource-destroyed-p buffer))`, so the scene
and the renderer keep agreeing (D232's invariant).  The retention methods are
specialised in `dmabuf.lisp`, which loads after `surface.lisp`, so no load-order
specialisation is introduced.

**Consequences.**  Xwayland's per-update dma-buf buffers stay sampled after their
`wl_buffer` resource is destroyed, for as long as the surface shows them; replacing
the buffer or destroying the surface finishes them and releases the EGL imports and
plane fds.  A destroyed dma-buf buffer is still `BUFFER-DRAWABLE-P` while retained and
not once it is finished.  The fake `importing-renderer` in `wayland.test.dmabuf`
records its import on the buffer like the real GLES2 renderer, so the retention tests
see the same state a live buffer has.

**Evidence.**  `wayland.test.dmabuf` adds
`a-destroyed-dmabuf-buffer-a-surface-still-shows-stays-drawable` and extends the
descriptor-lifetime test to hold the plane fd open across the resource destroy until
`UNRETAIN-BUFFER`; the four affected suites (`wayland.test.syncobj`,
`wayland.test.dmabuf`, `wayland.test.render`, `wayland.test.buffer-lifetime`) report
4 suites, 112 tests, 0 failed.  The live TTY2 state recorded above (`:destroyed t
:planes 0 :imports nil`) is the reproduction the unit tests pin.  The full suite
reports 47 suites, 1427 tests, 0 failed, 0 skipped.  `render-dmabuf-gate.sh` reports
32 checks, 1 failed on `vkcube stopped presenting`, the same failure on the baseline
commit.
