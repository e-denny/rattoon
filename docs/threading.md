# Threading (`cl-wayland-core`, `cl-compositor-framework`, `rattoon`)

The threading model is three roles, not three of everything (D346, and the
slice checklist in [`threading-plan.md`](threading-plan.md)).  This document is
the ownership table, the message contract and the substrate decisions.  The
main thread keeps the Wayland protocol, policy, scene state and rendering; a
dedicated input thread owns libinput; and one KMS thread per card owns that
card's DRM descriptor.  Slice 0 (D346) landed the substrate, slice 1 (D347)
moved libinput onto `rattoon-input`, and slice 2 (D348) moved the KMS path onto
`rattoon-kms-<card>` with asynchronous presentation and the cursor bypass, and
slice 3 (D350) adds worker diagnostics, the heartbeat stall guard, the
recording-backend responsiveness test and the hardware gate, and slice 4 (D351)
makes the threaded input and KMS path the default for VT sessions with
`--no-threads` as the diagnostic fallback.  Headless and nested sessions stay on
the single-thread path, and D353 records the real-VT soak walk that closed the
plan's §3 box together with the six defects it found and fixed.

```
┌──────────────────────────── main thread (rattoon-main) ───────────────────────────┐
│ Wayland protocol · policy / scene · renderers · buffer memory · libseat            │
│ cycle: commands → epoll/dispatch → input/KMS mailboxes → flush → timers → idles    │
│ diagnostics: dump-state (thread registry + workers) · stall guard main beat        │
└──────▲───────────────────────────────▲──────────────────────────────▲─────────────┘
       │ input batches / broker req    │ KMS completions              │ reactor:post
       │ (bounded outbox, eventfd)     │ (bounded outbox, eventfd)    │ (control/eval/guard)
┌──────┴───────────────────────┐ ┌─────┴────────────────────────────┐ ┌──┴──────────────┐
│ rattoon-input (:input)       │ │ rattoon-kms-<card> (:kms)        │ │ rattoon-stall-  │
│ libinput fd · udev · decode  │ │ DRM descriptor · ioctls · flips  │ │ guard (:guard)  │
│ motion clamp · batch pool    │ │ modeset · hotplug · cursor plane │ │ worker heartbeats│
└──────────────────────────────┘ └──────────────────────────────────┘ └─────────────────┘
```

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
| `libseat` session handle and VT enable/disable hooks | main | callbacks stay on the main reactor; threaded open/close requests are brokered here |
| Input raw-event application (`apply-raw-event`, delivery, sinks) and Wayland serials | main | input thread only decodes and posts immutable snapshots; both functions assert the main thread |
| libinput context, device discovery, its fd, raw event decoding, pointer-delta accumulation and device configuration | input thread | named `rattoon-input`; suspends on VT pre-disable without freeing the context; owns device pointers |
| Pointer/cursor authority flag and cursor snapshots | main | main publishes immutable snapshots; flips authority to `:main` for grabs, constraints, locks, warps and image changes |
| DRM/KMS descriptor, ioctls, atomic commits, page flips, modesets, DPMS, hotplug inventory and hardware cursor plane | one KMS thread per card | named `rattoon-kms-<card>`; one card cannot stall another card's flip |
| Framebuffer creation/import/destroy bookkeeping | KMS thread | main keeps buffer memory and holds a reference until the reply or cancel returns it |
| Worker logs and liveness timestamps | workers write, main drains | `wayland.thread` ring and registry |
| Immutable input snapshots, batches and the preallocated batch pool | input thread produces, main consumes | `input-event-snapshot`/`input-event-batch`; main returns consumed batches to the shared fixed pool |
| Threading request and session-mode default | main | `compositor-threads-enabled-p` with `compositor-threads-default-enabled-p`; a VT defaults threaded, headless/nested single-threaded, `--no-threads` disables both workers at start (D351) |
| Stall guard and worker diagnostics | `rattoon-stall-guard` reads the registry and lock-protected counters | main-beat miss writes a reason-only crash report and exits 70; a worker miss posts a KMS fallback to the reactor or asks for a clean input stop; never enters the debugger |

Workers never hold a global compositor lock and never call `wayland.server:log-message`
or touch protocol/scene objects.  The only waits in normal operation are the
bounded park/ack and join handshakes at VT switch and shutdown; the libseat
broker keeps servicing requests while a join is pending.

## 2. Threading substrate (`wayland.thread`)

The substrate lives in `cl-wayland-core/src/thread.lisp`, package
`wayland.thread`, and depends on `bordeaux-threads`.

- **Named start and signal mask.** `start-thread` creates a worker with a
  registry name and blocks `+worker-signals+` before any worker code runs.  On
  SBCL `+worker-signals+` is only `SIGUSR1`: the runtime owns its deferrable
  signal set (`SIGHUP`, `SIGINT`, `SIGTERM`, `SIGCHLD`, `SIGURG`, `SIGALRM` and
  the rest), and a worker that blocks a subset of it makes SBCL's stop-for-GC
  `SIGURG` handler abort with `deferrable signals partially blocked` when GC
  lands while the worker is inside a foreign call.  SBCL's interrupt handlers
  are process-wide and the reactor's handler only posts a command, so
  termination and reload signals are safe on any thread; `SIGUSR1` is outside
  the deferrable set and stays blocked for the signalfd path.  Other
  implementations block all five (`SIGINT`, `SIGTERM`, `SIGHUP`, `SIGCHLD`,
  `SIGUSR1`) for their signalfd delivery path.  `start-thread` returns a
  `thread-entry`; the worker function receives its entry so it can call
  `touch-thread` at its own checkpoints.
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
  workers use `rattoon-input` (kind `:input`), `rattoon-kms-<card>` (kind `:kms`)
  and `rattoon-stall-guard`.  Entries carry kind, start time, last beat, stop
  time, liveness age and the failure snapshot, and stay registered until the
  session unregisters them so a dead worker remains visible.
  `dump-thread-registry` prints one line per entry for diagnostics and crash
  reports.  A live duplicate name is refused; an exited entry may be replaced.
  The session calls `note-cycle` to touch the main entry each cycle, and
  `rattoon` registers/unregisters `rattoon-main` for the lifetime of a session.
  The input worker polls with a 100 ms timeout and the KMS worker with 20 ms so
  an idle worker still touches its beat for the stall guard.
- **Mailboxes.** `make-mailbox` builds a locked bounded FIFO with a non-blocking
  eventfd wake source (`mailbox-wake-fd`, close it through `close-mailbox`
  after removing any reactor source).  `mailbox-enqueue` never waits and
  returns `:enqueued`, `:coalesced`, `:full` or `:closed`; a full mailbox
  refuses the value and counts it rather than evicting queued events.
  `mailbox-enqueue-wait` is the bounded-wait form for a producer willing to
  wait for space, `mailbox-drain` removes everything oldest first, and
  `mailbox-receive` waits for one item or close for a worker loop.
  `mailbox-statistics` returns a lock-taken plist of depth, capacity,
  high-water, enqueued/dequeued, coalesced/dropped and closed state for
  diagnostics and tests.  Closing refuses new sends, wakes waiters and leaves
  already-queued items drainable.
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
  `wayland.server:log-message`.  DRM warnings raised by the KMS worker
  (`drm-log-warning`) take this path instead of writing the shared stream.
- **Deterministic test seam.** `wayland.thread::*clock-function*` defaults to
  the monotonic clock; the test harness (`tests/support/thread-harness.lisp`)
  binds a fake clock, provides a scripted worker with named pause/resume points
  and `stall-main` for parking the main thread while a worker progresses.  No
  shipped code calls the stall hook.
- **Threaded input worker (D347).** `cf.backend.libinput` starts
  `rattoon-input` with `wayland.thread:start-thread`; the worker owns libinput
  (context, udev, interface, device pointers), polls its descriptor and the
  inbox eventfd (`poll(2)`), decodes into preallocated `input-event-snapshot`
  slots, accumulates and clamps pointer motion against an immutable geometry
  snapshot, and publishes `input-event-batch` values to the bounded outbox.
  The shared batch pool is a fixed lock-protected stack; the main-thread
  `input-mailbox` reactor source drains batches before timers and idles and
  returns each consumed batch to the pool.  `rattoon:advance` calls
  `cf:drain-input` before seat/display work so batches stashed during a control
  wait are applied first.  VT sessions use the worker by default (D351);
  `--no-threads`/`(set-threads nil)` select the single-threaded fallback, and
  headless/nested sessions remain single-threaded.
  `cf.backend.drm`/`cf.backend.vt` add the per-card worker on the same substrate:
  `start-kms-card` opens/adopts a descriptor on the worker and returns a
  `kms-card` whose `kms-proxy-device` routes every generic DRM call through
  bounded requests; the worker owns the DRM event loop, property/plane caches,
  per-CRTC flip queue and cursor plane.  `kms-card-statistics` is the baseline
  counter/plist (mailbox depth/high-water, coalesced/dropped, flip counts,
  event-to-apply and flip latencies, buffer references, fallback flag); the
  worker test status carries cursor move/set/coalesced/defer counts and
  motion-to-plane latency.  KMS selection happens when a VT output opens (threaded by default on a VT);
  input selection swaps live as in D347, and disabling threading on a live VT
  session moves the card back to the single-thread presenter through the
  fallback path (D351).

## 3. Message catalog

Slice 1 implements the main ↔ input rows below with concrete structures;
slice 2 introduces the KMS rows.  Every message is fixed before publication
and carries no pointer or CLOS graph owned by another thread.  Input events
are carried in an `input-event-batch` envelope (fixed vector of preallocated
slots, batch sequence, monotonic time, ignored delta and coalesced count); each
`input-event-snapshot` carries its kind and decoded fields, stream key,
per-stream sequence, monotonic time, coalesced count and, for pointer events,
the resolved position plus raw deltas.

| From → to | Message | Queue and ordering |
|---|---|---|
| main → input | `input-command`: start, suspend, resume, close, geometry, add-device, settings (pointer config, acceleration including custom curves, calibration, scroll method/button/lock, tap/drag-lock/click/left-handed/send-events/dwt and config reloads) and script/flush test seams | bounded inbox FIFO, never coalesced; each command with a result gets an `input-result` completion/error back on main |
| input → main | `input-event-batch` of key/button/axis/gesture/touch/tablet events and device add/remove, timestamps and per-stream sequence | bounded outbox FIFO; one coalescing slot per stream inside the current batch epoch for motion between non-motion barriers; keys/buttons/touch/tablet/add/remove/errors are never dropped or reordered; main wakes on the outbox eventfd |
| input → main (broker) | `input-broker-request` for libseat `open_restricted`/`close_restricted` (path/flags or fd, fixed deadline) | posted on the outbox and wakes main; main answers on the reply mailbox with `input-broker-reply` carrying the descriptor or `-errno`, services every cycle and control wait, refuses opens on a disabled session, and checks the deadline before opening |
| main → input (broker reply) | `input-broker-reply` | bounded reply mailbox; the worker waits with the request deadline and returns `-ETIMEDOUT` (`-110`) when main cannot answer in time |
| input → KMS (cursor bypass) | clamped pointer position keyed by output/device | only while main publishes `:input` cursor authority; latest-wins coalescing, serialised with flips inside the KMS worker |
| main → KMS (per card) | framebuffer create/import/destroy, present frame (buffer handle, damage/frame-change record, async/tearing flag, tag), modeset/DPMS/connector inventory, adaptive-sync, lease and syncobj operations, cursor snapshot/position/authority, pause/resume/close | bounded FIFO; present requests may be limited to the in-flight flip window; no KMS request blocks waiting on main |
| KMS → main (per card) | flip completion/cancel (status, vblank timestamp, retired buffer), framebuffer reply handle, connector hotplug/inventory snapshot, cursor status, condition snapshot on death | bounded completion queue with wake source; main maps completions to frame callbacks, presentation feedback, buffer rotation, screen recovery and fallback |
| any worker → main | condition snapshot and log record | failure mailbox / log ring; drained before timers and idles in the main cycle |

Keymap, repeat-rate and LED updates are not libinput device state in this
framework: the keymap and repeat rate are xkb/`wl_seat` state on main and no LED
API is used.  The settings command therefore routes every libinput device
setting the framework has; any future LED control must use the same path
(D347).

### 3.1 Ordering guarantees

- **Input.** Batches are drained on main before timers and idles and applied in
  batch order through `apply-raw-event`/`deliver`; both assert the main thread.
  Keys, buttons, touch/tablet events, device add/remove, errors and broker
  requests are never dropped or reordered.  Motion coalesces latest-wins only
  within its epoch between non-motion barriers; a per-stream sequence advances
  even when a motion is coalesced, and main assigns Wayland serials at
  application time.  The single-thread and threaded traces are differentially
  tested against the same scripted input.
- **KMS.** Requests and completions travel through bounded FIFOs; control
  operations stop the worker until their reply; per-CRTC present requests keep
  one flip in flight plus a bounded queue of depth two (a third is refused with
  `:queue-full`).  Cursor positions coalesce latest-wins per output inside the
  card inbox, and a move or image change arriving during a flip is deferred and
  flushed after that flip's completion before the next queued present is issued.
  Pause cancels queued and in-flight presents with `:cancelled` and clears
  deferred cursor state so nothing is applied after resume.  No KMS request
  blocks the worker waiting on main.
- **Worker lifecycle.** Stop/close is a bounded request-and-join; already-queued
  values remain drainable and pending input batches are discarded rather than
  applied after stop.  Worker logs are rate-limited into a bounded ring drained
  on main.

### 3.2 Cursor authority and the bypass

Main remains the authority for the logical pointer, grabs, pointer constraints,
focus and the cursor picture.  `publish-kms-cursor-snapshot` publishes an
immutable snapshot (output id, CRTC, handle/picture size, geometry, hotspot,
scale, visibility, pointer position, authority) and wakes the owning card;
`set-kms-cursor-authority` is the explicit `:main`/`:input` switch.  With
`:input` authority the input thread resolves each motion against its immutable
geometry snapshot, clamps to the route box and posts a `kms-cursor-position`
straight to the card inbox; the KMS worker clamps again and moves the plane
without a main cycle, counting moves, sets, coalesces and defers.  Any grab,
constraint, lock, pointer warp, cursor-image change or output/geometry/scale
change switches authority to `:main` and sends the absolute position, which
makes the worker ignore direct input positions.  A `:scene` answer or a card
without a usable plane keeps the fallback: the plane is hidden and the frame
paints the pointer, with the existing counters and one-line explanation.

### 3.3 The libseat broker

`libseat` remains owned by main.  In threaded input mode libinput's
`open_restricted`/`close_restricted` callbacks on `rattoon-input` do not touch
`cf.session`; they post an `input-broker-request` (operation, path/flags or fd,
fixed deadline) on the input outbox and wait on the reply mailbox.  Main
services the request queue every cycle and while a bounded wait/park/join is
pending: it refuses opens on a disabled session, checks the deadline before
opening, opens or closes through `libseat` on main and returns the descriptor or
`-errno` (a timed-out worker returns `-ETIMEDOUT`).  On VT pre-disable the input
worker suspends through the broker while main still services it, then the KMS
worker parks; only then does libseat close and acknowledge the devices.  Enable
resumes input first (devices reopen through the broker) and then republishes
cursor/screen state.

### 3.4 Measured latency baseline

The baseline is the instrumented counters exposed without blocking a worker:
`kms-card-statistics` carries `:event-to-apply-latency`/`:max-event-to-apply-latency`,
`:flip-queue-latency`/`:max-flip-queue-latency`,
`:motion-to-cursor-plane-latency`/`:max-motion-to-cursor-plane-latency`,
flip-queue depth/high-water and mailbox counters; `input-driver-statistics`
carries event-to-apply latency and its maximum plus mailbox coalesced/dropped
counts; `cf:dump-state` prints them beside the thread registry.  No real
hardware numbers have been recorded yet on this machine (no free seat/VT, so
`scripts/threading-gate.sh` skips 77); the first hardware walk should record
these fields for the baseline, and the recording-backend responsiveness test
asserts the counters and bounded queues without claiming a production latency.

## 4. Lifecycle, failure and scheduling

- **VT disable.** `cf.session` runs pre-disable hooks after the state becomes
  `:disabled` and before closing/acknowledging its devices.  A threaded input
  driver parks its worker there: `libinput_suspend` closes its descriptors
  through the broker while main keeps servicing open/close requests; the seat
  then closes any remainder and acknowledges; the old on-disabled hooks still
  run after.  On enable the input hook resumes the worker, whose open requests
  main answers through the enabled seat.  Then each KMS worker parks (slice 2).
  On resume the worker adopts the seat's new descriptor and `kms-card-resume`
  refreshes the proxy's fd and metadata and forgets its cached properties,
  planes and atomic capability, so `drm-open-scanout` asks for
  `DRM_CLIENT_CAP_ATOMIC` on the new descriptor again and the screen returns on
  the atomic path with its cursor plane.  A scanout torn down after the seat
  already closed its descriptor skips the kernel ioctls but still releases the
  process-owned mapping and exported dma-buf descriptors (D353).
- **Shutdown.** Stop seat hooks and the reactor source, send `CLOSE`, keep
  answering broker requests while joining the worker with a bounded timeout,
  drain pending batches without applying after stop, close the mailboxes and
  release any descriptor the broker still held.  The KMS side restores modes and
  releases framebuffers on its owner thread (slice 2).
- **Worker failure and heartbeats.** A condition escaping `rattoon-input` or
  `rattoon-kms-<card>` is captured by `wayland.thread` with a live backtrace and
  delivered on the outbox without entering the debugger; main logs it and takes
  the degradation path.  Per-event decode errors are logged and dropped without
  stopping the input worker.  The stall guard watches the main beat and every
  live `:input`/`:kms` worker beat.  A missed main beat keeps the existing
  policy: log, write a reason-only crash report and exit 70.  A missed worker
  beat while main is healthy is reported once per entry: a KMS card is fallen
  back by a fallback command posted to the live reactor (main takes DRM
  ownership back, hides the hardware cursor and continues on the single-thread
  presenter), and an input worker asks the session loop to stop cleanly because
  its libinput context and grabs cannot be handed over from a stuck thread.  A
  configuration or `SET-THREADS` that asks for the single-threaded path on a
  live VT session also moves every screen on each live card through the same
  fallback hook (logged at `:info`, D351); enabling the threaded KMS path from
  such a session takes effect at the next VT start.  No worker ever enters the
  debugger.
- **Diagnostics.** `cf.backend.drm:kms-card-statistics` returns a non-blocking
  plist (never sends a worker request): worker liveness, mailbox depth/high-water,
  coalesced/dropped counts, event-to-apply, flip-queue and motion-to-cursor-plane
  latencies, worker-side flip queue depth, buffer references and fallback state.
  The worker writes its latency/queue counters under a small lock-protected
  metrics box rather than into main-owned state; `list-kms-cards` is the
  lock-protected card registry `cf:dump-state` prints.  The input driver exposes
  `input-driver-statistics` (liveness, mailbox stats, batch coalescing/drops,
  event-to-apply latency and counters) and `list-input-drivers-for-compositor`.
  `cf:dump-state` writes the thread registry followed by a `workers:` section,
  so crash reports, `--eval-socket` queries and bug reports show a stalled or
  dead worker before the user notices a frozen pointer.
- **Scheduling.** Ordinary scheduling with explicit thread names.  No
  `SCHED_FIFO`/`SCHED_RR` by default; any tuning is a separate measured change.
- **GC and foreign memory.** SBCL's GC stops all Lisp threads; hot paths
  allocate as little as possible, `with-pointer-to-vector-data` stays inside
  one call, and every foreign allocation keeps one owner thread and an explicit
  release (D311 and `docs/memory-and-rendering.md` §11).  The input thread's
  preallocated batch slots and typed local motion arithmetic make warm motion
  publication zero-cons (measured in `wayland.test.input-thread`).

## 5. Command line and configuration

- **Default (D351).**  A VT session uses the threaded input and KMS path by
  default; headless and nested sessions stay single-threaded.  `rattoon
  --no-threads` is the diagnostic fallback that starts a VT session without
  either worker; `rattoon --threads` spells the VT default out.  An explicit flag
  is present in the parsed plist only when given; a bare command line leaves the
  session-mode default and the configuration file in charge.
- **Configuration.**  The session mode's default is stored separately
  (`compositor-threads-default-enabled-p`): a reload whose file omits
  `set-threads` returns to that default (threaded on a VT, single-threaded for
  headless/nested), while `(set-threads :enabled nil)` selects the
  single-threaded fallback and `(set-threads :enabled t)` / `(set-threads t)`
  requests threaded.  The effective setting is exposed as
  `compositor-threads-enabled-p`.  `sync-session-input-threading` swaps the live
  input driver once at startup and after a load or direct setter when the
  request changes; when the request is NIL on a live VT session it also moves
  every screen on every live KMS card back to the single-thread presenter
  through the fallback path (D351).  KMS worker selection still happens when a
  VT output opens: the default-on path opens it threaded, and a session that
  switched to single-threaded live cannot promote the card back without
  reopening it, so `(set-threads t)` after a fallback takes effect for KMS at
  the next VT start (D348 point 11).

## 6. Tests

`wayland.test.thread` (`tests/unit/thread.lisp`) covers the substrate: FIFO
ordering, bounded backpressure, coalescing and barriers, reactor wakeup with no
other work, drain during shutdown, the worker signal mask, condition capture
and delivery, no debugger entry, bounded join timeout, registry names/liveness
on the fake clock, the log ring's capacity and rate limit, and the deterministic
harness; it also checks that SBCL workers leave the runtime's deferrable
signals unblocked while `SIGUSR1` stays blocked, and that a worker inside a
foreign call survives full GC.  `wayland.test.input-thread` (`tests/unit/input-thread.lisp`) covers
immutable device/event/batch snapshots, the named worker lifecycle, the
single-thread/threaded differential trace, motion coalescing and barriers,
sequence/stream/timestamp tagging, geometry re-clamping, main-thread
assertions, settings-command completion, broker open/close/disabled refusal,
main-stall delay and request timeout without descriptor leak, close with an
outstanding open, VT park/resume ordering, drain before timers/idles, and the
zero-consing motion measurement.  The reactor's posted-command test now uses
bordeaux-threads; `wayland.test.config` covers `set-threads` validation and
reload reset; `wayland.test.rattoon` covers the CLI flags and session
main-thread registration.

`wayland.test.kms-thread` (`tests/unit/kms-thread.lisp`) covers the KMS worker:
named owner thread and direct-ioctl guard, control catalog, proxy scanout and flip
injection, asynchronous present queueing/timeout/refusal, buffer references and
deferred destruction, cursor authority/clamping/coalescing, cursor-vs-flip
serialisation, VT park hook order, input-route delivery, VT output present and
fallback seams, startup failure and fatal-worker fallback.  Slice 3 adds the
worker statistics/diagnostics assertions, the recording-backend responsiveness
test (a 1000-event synthetic stream under a parked main thread: cursor commits
continue on the KMS worker, every key/button is applied in order on main, the
pointer converges, queues stay bounded and the batch pool/heap stay stable) and
the stall-guard entry-to-fallback routing; `wayland.test.rattoon` adds the main
beat/worker beat guards and the diagnostics lines in `cf:dump-state` and crash
reports, and `wayland.test.input-thread` adds `input-driver-statistics`.
Slice 4 adds the session-mode threading default and reload behaviour in
`wayland.test.config`/`wayland.test.rattoon`, the CLI wording, and the
multi-screen card fallback test in `wayland.test.kms-thread`.  D353 adds
regressions for stale and refused present completions, resume forgetting the
proxy's cached atomic capability and properties, descriptor-closed scanout
userspace release of exported dma-buf fds, and DRM warnings routed through the
worker log ring.

`scripts/threading-gate.sh` (`scripts/threading-gate.lisp`) is the hardware VT
gate: it starts rattoon in `:drm --threads` mode with the eval socket, blocks
main in an eval form that sleeps while synthetic input is queued through the
input worker, and checks the KMS worker's cursor moves and latency; it also
checks the state dump, optional VT switch away/back
(`CL_THREADING_GATE_SWITCH_VT`), and clean stop.  It exits 77 with the exact
missing prerequisite (no allowed card with a connected connector, or a seat
another compositor owns).  On this machine it skips 77 (no allowed card / no
free seat); the manual VT switch, hotplug and soak walk is in
`docs/testing.md` §11.

`docs/architecture.md` §5 records the D346/D347 narrowing: main owns policy,
protocol and the renderer; the input worker owns libinput, and one KMS worker per
card owns DRM.  VT sessions use the threaded path by default (D351); headless
and nested sessions and the `--no-threads` escape hatch remain single-threaded.
