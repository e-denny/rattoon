# D30 — `wl_shm_pool.resize` grows only, and checks the file first

**Status:** accepted

**Context.** `window.c` grows its pool when it needs a bigger buffer, so every real client
calls `resize`. It was listed as phase-2b work; phase 3b needed it.

**Decision.** `resize` accepts only a larger size (the protocol says it can only grow), maps
the new range *before* dropping the old one so a failure changes nothing, and — because the
pool's descriptor is ours — asks `lseek(SEEK_END)` for the file's size first. mmap succeeds
past the end of a file and the failure arrives later as SIGBUS in the renderer; the lseek turns
that into a protocol error at the request that caused it, with the two sizes in the message.

**Consequences.** Growing a pool whose file was not grown is now a clean protocol error rather
than a SIGBUS. The remaining SIGBUS case (a client that *shrinks* its file after mapping) is
still open and still documented in `docs/memory-and-rendering.md` §4; `resize` no longer makes
it worse.
