# Threading (`cl-wayland-core`, `cl-compositor-framework`, `rattoon`)

The threading model is three roles, not three of everything (D346, and the
slice checklist in [`threading-plan.md`](threading-plan.md)).  This document is
the ownership table, the message contract and the substrate decisions.  The
main thread keeps the Wayland protocol, policy, scene state and rendering; a
dedicated input thread owns libinput; and one KMS thread per card owns that
card's DRM descriptor.  Headless and nested sessions stay on the single-thread
path, which remains the fallback after the threaded VT path becomes the default.

All threads and locks here are created through `bordeaux-threads`, not SBCL's
native threading package.  The only implementation-specific pieces are signals
(`wayland.ffi` uses `pthread_sigmask` and the reactor's SBCL signal handler) and
the live backtrace captured when a worker fails.

## 1. Ownership table

| State or backend | Owner | Notes |
|---|---|---|
| Wayland display, clients, resources and protocol objects | main | unchanged from D9; no protocol object crosses a thread |
| Scene, layouts, focus, grabs, pointer constraints, workspaces, rules and configuration | main | policy stays here |
| Renderers (pixman and EGL/GLES2), scene nodes, textures and buffer memory | main | there is no render thread |
| `libseat` session handle and VT enable/disable hooks | main | callbacks stay on the main reactor |
| Input raw-event application (`apply-raw-event`, delivery, sinks) and Wayland serials | main | input thread only decodes and posts immutable snapshots |
| libinput context, device discovery, its fd, raw event decoding and pointer-delta accumulation | input thread | suspends on VT disable without freeing the context |
| Pointer/cursor authority flag and cursor snapshots | main | main publishes immutable snapshots; flips authority to `:main` for grabs, constraints, locks, warps and image changes |
| DRM/KMS descriptor, ioctls, atomic commits, page flips, modesets, DPMS, hotplug inventory and hardware cursor plane | one KMS thread per card | named `rattoon-kms-<card>`; one card cannot stall another card's flip |
| Framebuffer creation/import/destroy bookkeeping | KMS thread | main keeps buffer memory and holds a reference until the reply or cancel returns it |
| Worker logs and liveness timestamps | workers write, main drains | `wayland.thread` ring and registry |

Workers never hold a global compositor lock and never call `wayland.server:log-message`
or touch protocol/scene objects.  The only waits in normal operation are the
bounded park/ack and join handshakes at VT switch and shutdown; the libseat
broker keeps servicing requests while a join is pending.

## 2. Threading substrate (`wayland.thread`)

The substrate lives in `cl-wayland-core/src/thread.lisp`, package
`wayland.thread`, and depends on `bordeaux-threads`.

- **Named start and signal mask.** `start-thread` creates a worker with a
  registry name and blocks `+worker-signals+` (`SIGINT`, `SIGTERM`, `SIGHUP`,
  `SIGCHLD`, `SIGUSR1`) before any worker code runs.  The main thread's
  signalfd or interrupt handler therefore remains the single delivery path for
  process-directed termination, reload and child signals.  `start-thread`
  returns a `thread-entry`; the worker function receives its entry so it can
  call `touch-thread` at its own checkpoints.
- **Condition capture.** Any condition escaping a worker body is caught while
  the stack is live and stored in `thread-entry-failure` as a
  `condition-snapshot` holding only strings, symbols and numbers (thread name,
  type, message, backtrace, time).  With `:failure-mailbox` the same snapshot
  is also offered to a mailbox as one plain value for delivery to main.  The
  worker exits normally and never enters a debugger.
- **Bounded join.** `join-thread` waits on each entry's finish semaphore for at
  most `:timeout` seconds and returns true only when the native thread was
  joined.  A timed-out worker keeps running and stays joinable; the substrate
  never destroys a thread.
- **Registry.** `register-main-thread` names the main entry `rattoon-main`;
  workers use `rattoon-input`, `rattoon-kms-<card>` and `rattoon-stall-guard`.
  Entries carry kind, start time, last beat, stop time, liveness age and the
  failure snapshot, and stay registered until the session unregisters them so a
  dead worker remains visible.  `dump-thread-registry` prints one line per
  entry for diagnostics and crash reports.  A live duplicate name is refused;
  an exited entry may be replaced.  The session calls `note-cycle` to touch the
  main entry each cycle, and `rattoon` registers/unregisters `rattoon-main` for
  the lifetime of a session.
- **Mailboxes.** `make-mailbox` builds a locked bounded FIFO with a non-blocking
  eventfd wake source (`mailbox-wake-fd`, close it through `close-mailbox`
  after removing any reactor source).  `mailbox-enqueue` never waits and
  returns `:enqueued`, `:coalesced`, `:full` or `:closed`; a full mailbox
  refuses the value and counts it rather than evicting queued events.
  `mailbox-enqueue-wait` is the bounded-wait form for a producer willing to
  wait for space, `mailbox-drain` removes everything oldest first, and
  `mailbox-receive` waits for one item or close for a worker loop.  Closing
  refuses new sends, wakes waiters and leaves already-queued items drainable.
- **Coalescing rule.** A coalescing enqueue names a device or stream key and
  replaces the pending value in its existing slot (latest wins).  A
  non-coalescing enqueue is a barrier that clears all coalescing slots, so
  motion after a key, button, touch or device event never collapses across it.
  Ordering and non-drop guarantees for non-motion events are the same in both
  single- and multi-thread paths.
- **Log ring.** `log-worker-message` formats one line and queues it in a
  bounded ring without I/O or waiting on main; per-source rate limiting
  (`*worker-log-rate-limit*` lines per `*worker-log-rate-window*`) and ring
  capacity (`*worker-log-capacity*`) bound a failing worker's output.
  `drain-worker-log-ring` empties the ring on the main thread (with an optional
  `:emit` callback); `rattoon` drains it in `advance` and writes through
  `wayland.server:log-message`.  Existing logging is unchanged.
- **Deterministic test seam.** `wayland.thread::*clock-function*` defaults to
  the monotonic clock; the test harness (`tests/support/thread-harness.lisp`)
  binds a fake clock, provides a scripted worker with named pause/resume points
  and `stall-main` for parking the main thread while a worker progresses.  No
  shipped code calls the stall hook.

## 3. Message catalog

The substrate in slice 0 carries opaque inbox values; slices 1 and 2 introduce
the immutable message structures below.  Every message is fixed before
publication and carries no pointer or CLOS graph owned by another thread.

| From → to | Message | Queue and ordering |
|---|---|---|
| main → input | start, suspend, resume, close; device settings (pointer config, acceleration, calibration, scroll, drag lock, keymap/repeat/LED, reloads) | bounded inbox FIFO, never coalesced; settings carry a completion or error result back to main |
| input → main | decoded key/button/axis/gesture/touch/tablet events, device add/remove, timestamps and sequence | bounded FIFO with one coalescing slot per pointer device for motion between barriers; keys/buttons/touch/add/remove/errors are never dropped or reordered |
| input → main (broker) | libseat `open_restricted`/`close_restricted` request | request wakes main; reply carries the descriptor or `-errno`; main services the broker every cycle, refuses on session disable, and times requests out |
| input → KMS (cursor bypass) | clamped pointer position keyed by output/device | only while main publishes `:input` cursor authority; latest-wins coalescing, serialised with flips inside the KMS worker |
| main → KMS (per card) | framebuffer create/import/destroy, present frame (buffer handle, damage/frame-change record, async/tearing flag, tag), modeset/DPMS/connector inventory, adaptive-sync, lease and syncobj operations, cursor snapshot/position/authority, pause/resume/close | bounded FIFO; present requests may be limited to the in-flight flip window; no KMS request blocks waiting on main |
| KMS → main (per card) | flip completion/cancel (status, vblank timestamp, retired buffer), framebuffer reply handle, connector hotplug/inventory snapshot, cursor status, condition snapshot on death | bounded completion queue with wake source; main maps completions to frame callbacks, presentation feedback, buffer rotation, screen recovery and fallback |
| any worker → main | condition snapshot and log record | failure mailbox / log ring; drained before timers and idles in the main cycle |

The hardware cursor is the one bypass: main publishes an immutable pointer and
cursor snapshot plus an authority flag.  With `:input` authority the input
thread posts clamped positions directly to the owning card's KMS thread; any
grab, constraint, lock, warp, cursor-image change or output change switches
authority to `:main`, which sends the absolute position and disables the direct
path.  A `:scene` refusal keeps the existing fallback (main paints the pointer).

## 4. Lifecycle, failure and scheduling

- **VT disable.** Main parks input first, then each KMS worker: stop accepting
  frames, cancel queued requests, wait for an in-flight commit to finish or
  cancel, acknowledge while the broker keeps answering open/close requests;
  then libseat drops master.  Resume reopens and revalidates the card,
  re-modesets, repaints full frames and restores the cursor plane before
  acknowledging while responding to enable hooks.
- **Shutdown.** Stop accepting work, drain pending queues, restore modes on the
  KMS owner thread, release framebuffers on the owner thread, close mailboxes
  and join with bounded timeouts after the broker is idle.
- **Worker failure.** Main logs the captured condition and backtrace, marks
  queued frames cancelled, takes DRM ownership back on the main thread, hides
  the hardware cursor so the scene paints it, and continues on the existing
  single-thread presenter.  A worker error never opens the debugger.
- **Scheduling.** Ordinary scheduling with explicit thread names.  No
  `SCHED_FIFO`/`SCHED_RR` by default; any tuning is a separate measured change.
- **GC and foreign memory.** SBCL's GC stops all Lisp threads; hot paths
  allocate as little as possible, `with-pointer-to-vector-data` stays inside
  one call, and every foreign allocation keeps one owner thread and an explicit
  release (D311 and `docs/memory-and-rendering.md` §11).

## 5. Command line and configuration

- `rattoon --threads` requests the threaded path; `rattoon --no-threads` spells
  out the single-threaded path.  The default is single-threaded, and both flags
  are accepted now while slices 1–3 land.  An explicit flag is present in the
  parsed plist only when given; `start` applies it after the configuration load
  so `--no-threads` is an escape hatch.
- `(set-threads :enabled t)` (or `(set-threads t)`) records the same request on
  the compositor; `(set-threads :enabled nil)` is the default.  A reload whose
  file omits `set-threads` resets to the single-threaded path.  The property is
  exposed as `compositor-threads-enabled-p`; it is stored and validated now and
  becomes behavioural with the input and KMS workers.  Headless and nested
  sessions remain single-threaded regardless.

## 6. Tests

`wayland.test.thread` (`tests/unit/thread.lisp`) covers FIFO ordering, bounded
backpressure, coalescing and barriers, reactor wakeup with no other work, drain
during shutdown, the worker signal mask, condition capture and delivery, no
debugger entry, bounded join timeout, registry names/liveness on the fake clock,
the log ring's capacity and rate limit, and the deterministic harness.  The
reactor's posted-command test now uses bordeaux-threads; `wayland.test.config`
covers `set-threads` validation and reload reset; `wayland.test.rattoon` covers
the CLI flags and session main-thread registration.

`docs/architecture.md` §5 still describes the pre-D346 single-thread rule; the
slice that moves the backends onto workers updates it.  D346 records the
narrowing now.
