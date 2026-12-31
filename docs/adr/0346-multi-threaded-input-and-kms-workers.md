# D346 — Multi-threaded input and KMS workers, built on bordeaux-threads

**Date:** 2026-12-31
**Status:** accepted; slice 0 of `docs/threading-plan.md` landed.  Unit, configuration,
reactor and CLI tests pass; no hardware, VT, GPU or real-client gate is needed for this
slice because no backend moved yet.
**Slice:** `cl-wayland-core/src/thread.lisp`, `cl-wayland-core/src/ffi-util.lisp`,
`cl-wayland-core/src/reactor.lisp`, `cl-wayland-core/src/packages.lisp`,
`cl-wayland-core/cl-wayland-core.asd`, `rattoon/src/session.lisp`,
`rattoon/src/config.lisp`, `rattoon/src/main.lisp`, `rattoon/src/compositor.lisp`,
`rattoon/src/package.lisp`, `rattoon/config/init.lisp`, `tests/support/thread-harness.lisp`,
`tests/unit/thread.lisp`, `tests/unit/reactor.lisp`, `tests/unit/config.lisp`,
`tests/unit/rattoon.lisp`, `tests/cl-wayland-tests.asd`, `tests/runner.lisp`,
`qlfile`, `scripts/lib.sh`, `docs/threading.md`, `docs/threading-plan.md`,
`docs/config-and-control.md`, `docs/architecture.md` §9, `README.md`.

**Context.** The requested model is mutter's split: the main thread keeps the Wayland
protocol, policy, scene and renderer, a dedicated input thread owns libinput and raw event
decoding, and a KMS thread owns DRM transactions, page flips and the hardware cursor.
`docs/threading-plan.md` lays out the slices.  The first slice settles the ownership
rules, the message-passing substrate and the guardrails before either backend moves.
The implementation choice requested for this slice is bordeaux-threads rather than SBCL's
native thread API.

**Decision.**

1. **Three roles and single ownership.**  Main owns the Wayland display, protocol
   objects, policy, scene, renderers, buffer memory and `libseat`.  The input thread owns
   the libinput context and its raw-event decoding; one KMS thread per card owns that
   card's DRM descriptor and every ioctl against it.  No mutable Lisp object crosses a
   thread boundary: workers publish plain structs and simple vectors fixed before
   publication, and consumers own them afterwards.  There is no render thread and no
   global compositor lock.  The ownership table and future message catalog live in
   `docs/threading.md`.
2. **bordeaux-threads is the threading layer.**  `cl-wayland-core` depends on
   `bordeaux-threads`; new workers, locks and the reactor command lock use it instead of
   `sb-thread`, and the existing reactor lock and rattoon stall guard were converted so
   the tree has one thread API.  Signal delivery (`pthread_sigmask`, `signalfd` and the
   SBCL interrupt handler in the reactor) and the best-effort live backtrace remain
   implementation-level pieces, not thread creation.
3. **`wayland.thread` substrate.**  A new `cl-wayland-core` package/file supplies:
   `start-thread` with a named worker and the worker signal mask set before any work
   (`SIGINT`, `SIGTERM`, `SIGHUP`, `SIGCHLD`, `SIGUSR1` blocked so the main path remains
   the single delivery path); `join-thread` with a bounded timeout that leaves a live
   worker joinable and never destroys it; condition capture into an immutable
   `condition-snapshot` (thread, type, message, backtrace, time) delivered through
   `THREAD-ENTRY-FAILURE` and an optional failure mailbox without entering the debugger;
   bounded mailboxes with an eventfd wake source, non-blocking enqueue, bounded wait,
   drain, receive and close; latest-wins coalescing keyed by device/stream with any
   non-coalescing enqueue acting as a barrier; a thread registry with liveness
   timestamps and `dump-thread-registry`; and a bounded non-blocking worker log ring with
   per-source rate limiting drained on main.
4. **Mailbox contract.**  A full mailbox refuses the offered value and counts it rather
   than evicting queued events.  Closing refuses new sends and leaves already-queued
   values drainable.  Coalescing replaces the pending value in its existing slot and
   never reorders or drops key, button, touch, device add/remove or error events.  The
   mailbox wake fd is the mailbox's own source, separate from the reactor command queue.
5. **Registry names and main beat.**  The built-in names are `rattoon-main`,
   `rattoon-input`, `rattoon-kms-<card>` and `rattoon-stall-guard`.  A session registers
   `rattoon-main` on start, `note-cycle` touches its liveness timestamp, and `stop`
   unregisters it; the existing stall guard is a named worker joined with a bounded wait.
   Worker log records are drained in `rattoon:advance` through the existing
   `wayland.server:log-message`; no existing logging was replaced.
6. **Switch and configuration.**  `rattoon --threads` / `--no-threads` set an explicit
   request in the parsed options (the key is present only when a flag was given), and
   `start` applies it after the configuration load so `--no-threads` overrides a file.
   `(set-threads :enabled t)` (or the bare boolean shorthand) records
   `compositor-threads-enabled-p`; a reload that omits the setter resets to nil.
   The default remains the single-threaded path, headless and nested sessions stay
   single-threaded, and the threaded path is not yet wired to input or DRM until slices
   1–2 land.  The shipped `rattoon/config/init.lisp` shows the opt-in commented out.
7. **Deterministic tests.**  `tests/support/thread-harness.lisp` (test system only) gives
   a fake clock, a scripted worker with named pause/resume points and a `stall-main`
   hook; `tests/unit/thread.lisp` is a suite in `tests/cl-wayland-tests.asd` and the
   runner.  It covers FIFO ordering, bounded backpressure, coalescing and barriers,
   reactor wakeup with no other work, shutdown drain, the worker signal mask, error
   capture and delivery to main, no debugger entry, bounded join timeout, the registry,
   the log ring and the harness.  `wayland.test.config` covers `set-threads` validation
   and reload reset; `wayland.test.rattoon` covers the CLI flags and main-thread
   registration.
8. **Architecture §5 narrowed, render thread out of scope.**  The previous rule "only the
   main thread touches backends" is narrowed to "main owns policy and the renderer;
   input and KMS workers own their backends".  `docs/architecture.md` §5 is left for the
   slice that makes the backend move true; its dependency table is updated now.  A
   dedicated render thread remains explicitly out of scope until there is a measured
   reason.

**Consequences.**  `cl-wayland-core` now depends on `bordeaux-threads` (Quicklisp and
`qlfile`), and every thread start, lock and semaphore in the tree goes through it.  The
substrate is usable by slices 1 and 2 without touching the single-thread path: a worker
takes commands from a bounded inbox, sends plain values back, captures failures and logs
through the main drain.  The default remains single-threaded; `--threads` and
`set-threads` only record the opt-in until the input/KMS workers exist, so no live session
behaviour changes in this slice.  The plan's section 0 checkboxes are ticked; the ADR log
continues at D347.

**Evidence.**  `wayland.test.reactor` + `wayland.test.thread`: 2 suites, 32 tests,
0 failed, 0 skipped.  `wayland.test.config` + `wayland.test.rattoon`: 2 suites, 550 tests,
0 failed, 0 skipped.  Full suite: **60 suites, 1917 tests, 0 failed, 0 skipped**.
`./scripts/check-loads.sh` loads all six systems and reports `purity: no libwayland or
libwlroots in the image`; `./scripts/purity-check.sh` reports `purity: ok`;
`./scripts/rattoon.sh --check-config` reports `loaded` for the user config;
`git diff --check` is clean.  No real hardware, VT, GPU, nested-session or live-client
gate was run for this slice.
