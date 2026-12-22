# D21 — Termination signals arrive as posted commands, not through `signalfd`

**Status:** accepted

**Context.** D9 and `docs/protocol-layer.md` §7 say signals reach the loop as descriptor
events, never as handlers that preempt dispatch. `signalfd` gives that, but only sees a
process-directed signal if *every* thread blocks it — and an implementation has threads of
its own. SBCL creates a finalizer thread on demand (loading Quicklisp is enough), and a
process-directed `SIGTERM` can then be delivered there. Measured, twice: the demo server with
two threads stayed in `epoll_wait`, signalfd empty, after `kill -TERM`; the same server with
the signal blocked in the only thread read it immediately.

**Decision.** `wayland.reactor:add-signal-handler` installs the implementation's interrupt
handler (`sb-sys:enable-interrupt`, by number) and the handler does one thing: `post` a
command to the reactor. The command runs `ON-SIGNAL` inside a normal cycle, between messages,
which is the guarantee `signalfd` was there to provide. `add-signal-source` remains for
signals whose blocking we control from the start of the image, and for implementations with
no extra threads.

**Consequences.**

- The handler may run on any thread, so it must not touch protocol state; the API shape
  enforces that by giving it no access beyond `post` (mutex plus eventfd wakeup).
- A signal that arrives after `close-reactor` is ignored instead of posting to a closed
  eventfd — the handler checks `reactor-closed-p` first.
- The demo server now exits 0 on `SIGTERM` and removes its socket and lock file; the gate
  clause asserts all three.
- `add-signal-handler` verifies the installation by reading the disposition back
  (`wayland.ffi:signal-handler-installed-p`), so a handler that silently failed to take is a
  startup error instead of a compositor that dies like a crash and leaves a socket file
  behind. During this work, three ad-hoc shutdowns did exactly that and eight controlled
  reruns did not; the check turns that class of uncertainty into a message.
