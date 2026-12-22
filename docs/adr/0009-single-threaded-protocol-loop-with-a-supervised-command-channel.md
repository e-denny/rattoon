# D9 — Single-threaded protocol loop, with a supervised command channel

**Status:** accepted

**Context.** Wayland state is per-client and order-sensitive. A lock-free multi-threaded
compositor is a research project; also, an SBCL debugger prompt in the main loop freezes
every client, which is a bad first impression.

**Decision.** One thread owns the display, clients, scene and backends. Other threads
(control channel, REPL helpers, child-process reaping) submit work through a command queue
that wakes the loop via `eventfd`. Protocol errors from clients never enter the debugger: they post
`wl_display.error` and disconnect. Internal bugs are logged, and the compositor attempts
to keep running (configurable to abort).

**Consequences.** Input latency and frame timing stay predictable. Hot-reload works
because redefinition happens *between* dispatches, not inside them.
