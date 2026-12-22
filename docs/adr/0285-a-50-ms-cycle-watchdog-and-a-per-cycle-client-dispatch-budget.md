# D285 — A 50 ms cycle watchdog and a per-cycle client-dispatch budget

**Date:** 2026-12-20
**Status:** accepted; unit tests only, no hardware needed.
**Slice:** the reactor watchdog log and per-cycle dispatch budget (phase 0 leftover)

**Context.** The roadmap's last phase-0 reactor item was left open after the accept budget
and the per-client receive cap landed.  Those bound how many connections one readable event
accepts and how many `recvmsg` calls one client gets, but a large buffered batch, or a
client flooding requests, could still keep a single cycle dispatching for an unbounded
time; timers, input and other clients waited behind it.  And when a cycle *was* slow, the
only diagnostics were tinywl's `cyclemax=` stats line and rattoon's 10 s stall guard; no
generic line said which client and message caused a 60 ms hitch.  The architecture and
protocol-layer docs already promised both a bounded loop budget and a 50 ms watchdog naming
the offending client and message.

**Decision.** Measure a cycle's non-waiting work in the reactor, enforce a dispatch budget
and log overruns from the server.

1. **Busy-cycle timing belongs to the reactor.** `wayland.reactor:run-once` resets a
   busy-time accumulator at the start of the cycle, accounts commands before the wait,
   pauses across `epoll_wait`, and resumes for source callbacks, timers and idles.  The
   new `CYCLE-SECONDS` answers the current cycle's busy time while it runs and the last
   cycle's between cycles.  Waiting for a caller's timeout is not work: a compositor whose
   `run-once` sleeps 50 ms polling has not had a 50 ms cycle.  `CLEAR-STOP` lets
   `wayland.server:run` drive `RUN-ONCE` directly while keeping `RUN`'s clear-on-entry
   behaviour.
2. **The server owns the budget, because it owns client messages.** A `display` takes
   `:dispatch-budget` (default 16 ms; NIL disables) and `:watchdog-seconds` (default
   50 ms; NIL disables).  `begin-display-cycle` resets the message count and slowest-message
   snapshot; `dispatch-message` times each message while the cycle is active and updates
   that snapshot with client, object id, opcode, interface and request.  The description is
   formatted only when the watchdog logs.  `end-display-cycle` records the reactor's busy
   time and, over the threshold, logs through `client-log` or `log-message`; a cycle slow
   for non-message work still logs with the message count (usually zero).
3. **`wayland.io:pump` can stop cleanly at a message boundary.** It accepts `:stop-p`,
   called before each whole message and before each receive, and returns
   `(values dispatched stopped)`.  A stopped drain leaves the unconsumed message's octets and
   descriptors in the input buffer; `drain-input` keeps the partial tail as before.  Pump
   drains buffered messages before reading more and drains after each receive, so a
   budget stop cannot leave read-ahead growing the input buffer.  The budget asks to stop
   only after at least one message has been dispatched in the cycle, so even a zero budget
   makes progress rather than stalling.
4. **Deferred messages resume with a posted wakeup, after congestion clears.**
   `receive-messages` passes the display's over-budget predicate to `pump` and records
   whether it stopped.  `service-client` still fires pending `wl_display.sync` callbacks and
   flushes output for the messages it did dispatch; `flush-client` calls
   `schedule-client-resume`, which posts a command for the next cycle once output is empty
   and the client is not congested.  A congested client is left alone until its writable
   callback drains the buffer and calls the same scheduler; the continuation then runs at
   the top of a fresh cycle with a fresh budget.
5. **`server:run` goes through `server:run-once`.** The standalone loop now uses the same
   cycle wrapper as compositors, so the budget, watchdog and end-of-cycle flush apply there
   too; it clears a stale stop on entry and keeps `:stopped`/`:timeout` semantics.

**Consequences.** A client with a large buffered batch or a sustained flood yields after
the display's budget, leaving timers, input and other clients able to run; its remaining
messages resume on later cycles without depending on more socket readiness.  A cycle over
50 ms logs one line naming the slowest request and client, turning "the session hitched"
into an attributable warning.  A single slow handler, blocking syscall, render or
stop-the-world GC is still not preempted — the budget only controls how many messages a
cycle dispatches — and the 50 ms line is evidence after the fact; rattoon's D240 stall
guard remains the hard-wedge exit.  Neither threshold is exposed as a rattoon/tinywl
configuration option yet; they are `make-display` initargs.  The watchdog logs every
over-threshold cycle rather than rate-limiting repeats.  `wayland.io:pump`'s second return
value and `:stop-p` are additive; existing callers and tests that ignore them are
unchanged.

**Evidence.** `wayland.test.reactor` grows by one test (busy time counts callback work and
excludes a 50 ms wait); `wayland.test.io` grows by two tests (stopping between messages and
resuming, and yielding before reading the socket); `wayland.test.server` grows by three
tests (zero-budget one-message-per-cycle with continuation delivering all five sync
callbacks, the watchdog line naming client, `wl_display.sync` and object 1, and
`SERVER:RUN` returning `:stopped`).  The targeted
`wayland.test.server client io reactor session presentation-time drm-modeset tinywl rattoon`
run reports 10 suites, 744 tests, 0 failed, 0 skipped; the full suite reports 57 suites,
1,634 tests, 0 failed, 0 skipped; `./scripts/purity-check.sh` reports `purity: ok`.
