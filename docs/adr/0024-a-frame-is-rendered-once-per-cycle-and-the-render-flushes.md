# D24 — A frame is rendered once per cycle, and the render flushes

**Status:** accepted

**Context.** Phase 2a has to answer three questions that the protocol deliberately leaves
open: when a commit becomes pixels, when a frame callback fires, and who writes the events the
renderer produces.

**Decision.** A commit marks the output dirty and registers one reactor *idle*; the idle
renders if dirty and then flushes every client. Frame callbacks fire at the end of that render,
with a millisecond timestamp, never at commit time. The target is cleared and every mapped
surface is drawn back to front; damage is accepted and ignored until 2b, and the whole target
is repainted.

**Consequences.**

- One render per cycle however many commits arrive, so a client that bursts commits costs one
  frame — the same coalescing a real output's clock gives, without a clock.
- The flush is load-bearing: the read loop flushes before the idle runs, so a `done` queued by
  the render would otherwise sit in the buffer while the client waited forever. Found by the
  gate client hanging; fixed by flushing after presenting.
- Releasing a replaced buffer at the next commit was safe *because* rendering happens before
  the next cycle's commits, but it is not enough for a real client: see D25, which moved the
  release to presentation after `weston-simple-shm` deadlocked on it.
- A real output clock (timer for headless, page flip for DRM) replaces the idle without
  touching the renderer or the surface objects, which is why the renderer never learned about
  time.
