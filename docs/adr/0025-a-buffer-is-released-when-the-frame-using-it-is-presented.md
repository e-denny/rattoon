# D25 — A buffer is released when the frame using it is presented

**Status:** accepted (corrects D24's release rule)

**Context.** D24 released a *replaced* buffer at the next commit. The phase-2a gate client
attaches one buffer, commits once and exits, so nothing noticed. The first double-buffered
client — `weston-simple-shm`, in phase 3 — printed `Both buffers busy at redraw(). Server bug?`
after two frames and then hung, because it waits for `wl_buffer.release` before redrawing into a
buffer it already committed, and we never sent one.

The root cause was subtler than the timing rule: `released-p` started true ("the client has
it") and was never cleared, because nothing claimed a buffer on attach. Every `release` call
was therefore a no-op, including the one D24 believed it was making.

**Decision.** `wl_surface.attach` with a non-nil buffer *claims* it (`claim-shm-buffer`: the
client no longer owns it). The compositor releases the buffer it drew **after compositing that
frame into the target**, before the frame callback fires. A buffer replaced by a later commit
before it was presented is still released at that commit, so a burst of commits in one batch
cannot strand one.

**Evidence.** `./scripts/xdg-shell-gate.sh`: `weston-simple-shm` now runs for as long as the
gate pumps it, drawing 570 distinct colours, and exits only when signalled. The phase-2a pixel
gate (`./scripts/headless-frame.sh`) still passes unchanged.

**Consequences.**

- Release is no longer tied to "the next commit", which was a claim about *our* scheduling; it
  is tied to presentation, which is the protocol's own rule and survives a real output clock.
- Because rendering copies into our own target synchronously, releasing immediately after the
  copy is correct; a GPU renderer with queued frames must keep the buffer until the fence
  signals. That is written down here so the change is deliberate when the renderer changes.
- `shm-buffer-released-p` now means what its name says at every moment, and the double-release
  guard still holds (a released buffer's second release is a no-op).
