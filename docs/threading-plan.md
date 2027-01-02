# Multi-threaded input and KMS — plan

**Status:** slices 0–4 landed as D346, D347, D348, D350 and D351.  The hardware gate `scripts/threading-gate.sh` passes on a real VT (D352: **24 checks, 0 failed** on TTY2/card1/HDMI-A-1, including the main-stall cursor bypass, diagnostics and a VT switch away to VT3 and back).  The §3 physical hotplug and real-VT soak walk is closed by D353: 75 cycles, 3 VT switch round trips, 75 config reloads, 1 physical HDMI unplug/replug, fd count 53 → 52, 14 threads constant, all 76 samples `:input` authority, no error or stall-guard line; the walk also found and fixed six defects on the way.  D351 records the deviation that VT sessions were switched to the threaded default by explicit user decision before that hardware walk, with `--no-threads` as the diagnostic fallback; D353 is the hardware soak walk record.
**Scope:** the framework's input and DRM/KMS paths, the reactor seams they need, and
rattoon's session wiring and configuration.  The model is mutter's split: the main
thread keeps the Wayland protocol, policy, scene and renderer; a dedicated input
thread takes libinput; a dedicated KMS thread takes DRM transactions, page flips and
the hardware cursor plane.  Nothing here moves protocol handling, policy or GL off
the main thread.

Each numbered section is meant to fit one session and leave the tree green.  Every
slice that lands a behaviour writes its ADR (`D346` onward) and updates the docs it
touches; this file stays the checklist until the last box is ticked.

## Constraints and settled decisions

1. **Three roles, not three of everything.**  The main thread owns the Wayland
   display and every protocol object, the scene, layout and policy (rattoon and the
   framework), the renderers (pixman and EGL/GLES2), `libseat`, and all client-visible
   state.  The input thread owns the libinput context, its descriptor, device
   discovery and raw event decoding.  A KMS thread owns one card's DRM descriptor and
   every ioctl against it.  There is no render thread and no second reactor thread:
   each worker is a small loop with a bounded mailbox, not a second compositor.
2. **Single ownership, immutable snapshots.**  No mutable Lisp object crosses a
   thread boundary.  A worker sends plain structs and simple vectors fixed before
   publication through a mutex-protected queue; the consumer owns them afterwards.
   Shared CLOS graphs, hash tables, foreign pointers and protocol objects stay on the
   thread that made them.  Queues and wakeups are the only synchronisation on the hot
   path; there is no global compositor lock.
3. **The reactor already has the wake primitive.**  `wayland.reactor:post` (a locked
   command list plus the eventfd) is safe from another thread and runs at the top of
   the next cycle.  The kms/input mailboxes are separate, bounded, coalescing queues
   with their own wake source, drained by the main cycle before timers and idles; the
   reactor is not asked to carry per-event traffic.
4. **Ordering is part of the protocol.**  Input batches are drained in sequence order
   before the cycle paints.  Motion may be coalesced only into the latest position of
   the same device between two non-motion events; keys, buttons, device add/remove,
   touch/tablet events and errors are never dropped or reordered.  A batch carries
   kernel/monotonic timestamps and a per-device sequence, and main assigns Wayland
   serials at application time as it does now.
5. **Worker errors never reach the debugger.**  A worker catches every condition,
   records it with a backtrace snapshot and posts a fatal notice; the main thread
   logs it and either falls back to the single-thread path or stops the session
   cleanly.  Worker logging goes through a non-blocking line queue drained on main:
   `srv:log-message` writes a shared stream and is not for other threads.
6. **`libseat` stays on main.**  Its open/close callbacks and VT enable/disable hooks
   are `cf.session`'s, so libinput's `open_restricted`/`close_restricted` on the input
   thread are brokered as request/reply to main.  The main thread never synchronously
   waits on a worker during normal operation; the only waits are the bounded
   park/ack and join handshakes at VT switch and shutdown, and the broker keeps
   servicing requests while a join is pending so the two cannot deadlock.
7. **One DRM owner per card.**  A session with several cards gets one KMS thread per
   card (named after the card node), so a slow ioctl on one card cannot stall another
   card's flip or cursor.  Main keeps no direct DRM calls on the live path: framebuffer
   creation/import, modeset, DPMS, hotplug inventory, syncobj and lease ioctls become
   requests with matching replies.  Buffer memory and the renderer stay on main; a
   buffer handed to the KMS thread stays referenced until the completion or cancel
   returns it.
8. **The hardware cursor is the one bypass.**  Main remains the authority for the
   logical pointer, grabs, pointer constraints and focus.  It publishes an immutable
   pointer/cursor snapshot (output geometry, cursor image/framebuffer, hotspot, scale,
   visibility) and an authority flag.  With `:input` authority the input thread sends
   clamped positions straight to the KMS thread, which moves the plane without a main
   cycle; with `:main` authority (any grab, lock, constraint, lock screen, image change
   or pointer warp) main sends the position and the input thread's direct path is off.
   The KMS thread serialises a cursor commit with flips and atomic commits so the plane
   never shows a picture from a frame that has not been presented.
9. **Priority is ordinary.**  No `SCHED_FIFO` or `SCHED_RR` by default: mutter's
   watchdog kills under RT throttling are the reason GNOME 47/48 dropped them.  Keep
   normal scheduling with explicit thread names, measure latency first, and treat any
   priority tuning as a separate measured change with a documented escape hatch.
10. **Single-thread remains the fallback.**  Headless and nested sessions stay on the
    existing single-thread path (they have no libinput or DRM).  VT sessions gain a
    `--no-threads` switch and a config setter; during implementation the threaded path
    is opt-in, and it becomes the VT default only after the slice 4 gates pass.  The
    fallback stays as the diagnostic escape hatch, not as dead code.
11. **GC and foreign memory rules do not change.**  SBCL's GC stops all Lisp threads,
    so the hot paths (libinput decode at 1000 Hz, cursor commits) must allocate as
    little as possible and must not hold GC-sensitive bindings across a foreign call
    or a thread hop; `with-pointer-to-vector-data` stays inside one call, as
    `docs/memory-and-rendering.md` §11 requires.  Every foreign allocation keeps one
    owner thread and an explicit release; finalizers remain leak detectors only.

## 0. Decisions, primitives and guardrails

- [x] Write the ADR for the threading model: the three roles, ownership table,
      message-passing rule, libseat broker, per-card KMS thread, cursor authority and
      fallback.  It also records that `docs/architecture.md` §5's
      "only the main thread touches backends" rule is narrowed to "main owns policy
      and renderer; input and KMS workers own their backends", and why the render
      thread stays out of scope.
- [x] Add a small worker/mailbox substrate (in `wayland.reactor` or a new
      `wayland.thread` module, picked by the ADR): named thread start, blocked-signal
      mask set before any work (`SIGINT`/`SIGTERM`/`SIGHUP`/`SIGCHLD`/`SIGUSR1`, so the
      reactor's signalfd remains the single delivery path), bounded FIFO, latest-wins
      coalescing slot keyed by device/stream, drain, close, bounded join, condition
      capture and delivery to main.
- [x] Add a non-blocking log ring for workers, drained by main, with rate limiting so
      a failing worker cannot flood the terminal; replace no existing logging.
- [x] Add a thread registry and names (`rattoon-input`, `rattoon-kms-<card>`,
      `rattoon-main`), with per-thread liveness timestamps usable by the stall guard,
      diagnostics and crash reports.
- [x] Add `--threads` / `--no-threads` to `rattoon/src/main.lisp` (and help text) and a
      `set-threads` / `threads` configuration option in `rattoon/src/config.lisp`
      documenting the default and the fallback.  Default remains single-thread until
      slice 4's default-on step.
- [x] Add `tests/unit/thread.lisp` as a suite in `tests/cl-wayland-tests.asd` and
      `tests/runner.lisp`: ordering, bounded backpressure, coalescing rules, wakeup
      with no other work, signal mask, error capture, stop/join timeout, drain during
      shutdown, no debugger entry.
- [x] Define the deterministic test harness: a fake clock/tick, a scripted worker that
      can pause at a named point, and a main-thread stall hook usable only by tests so
      "main is blocked, worker still progresses" is testable without real hardware.
- [x] Document the ownership table and message catalog in `docs/threading.md` and add
      it to the README reading list; leave `docs/architecture.md` §5 for the slice that
      changes its truth.

## 1. Input thread

- [x] Introduce the immutable input snapshot types in the framework: decoded device
      info, key/button/axis/gesture/touch/tablet events, device add/remove, timestamps
      and sequence, plus a batch envelope.  Copy every field out of the libinput event
      before `libinput_event_destroy`; no libinput pointer escapes the input thread.
- [x] Move libinput context ownership to the input thread (`cf.backend.libinput`):
      open the context on the worker, poll its fd and a wake pipe/eventfd, dispatch and
      decode there, and post batches.  `SUSPEND`/`RESUME` stop polling without freeing
      the context; `CLOSE` frees it on its owner thread after the seat broker has
      released the descriptors.
- [x] Keep main's application path unchanged: drain batches before timers and idles,
      then call the existing `apply-raw-event`/`deliver`/sink seam exactly once per
      event in order.  Add an assertion that these functions are called on the main
      thread, and a differential test comparing the single-thread and threaded event
      traces for the same scripted input.
- [x] Route device configuration from main to the input thread as immutable settings
      commands: pointer settings, acceleration profile, calibration, scroll method,
      drag lock, keymap/repeat/LED updates and config reloads.  Main no longer writes
      libinput device state directly; reloaders get a completion/error result and the
      existing config tests keep passing.
- [x] Implement the libseat broker in `cf.backend.libinput`/`cf.session`: input
      thread's `open_restricted`/`close_restricted` post a request that wakes main and
      waits for a reply; main services the request queue every cycle (including while
      a drain or shutdown is pending), opens/closes through `libseat` on the main
      thread and returns the fd or `-errno`.  Add request timeouts, refusal on session
      disable, and a test that main stalled in a long frame delays device open but
      never deadlocks it.
- [x] Implement the VT park/resume handshake: on seat disable, main tells the input
      thread to suspend, waits for its ack while continuing to answer broker requests,
      then lets libseat take the devices away; on enable, devices reopen through the
      broker and the input thread resumes.  Closing a session is the same handshake
      with a final close, never a join while an open request is outstanding.
- [x] Move pointer-delta accumulation and clamping against an immutable
      output-geometry snapshot into the input thread, while main still owns the
      authoritative pointer and all policy.  Event snapshots carry the accumulated
      position, the raw deltas and the sequence; main's `update-pointer`,
      constraints, grabs and confinement remain the final word.
- [x] Make the 1000 Hz motion path allocation-free after measuring it: a preallocated
      event ring or fixed slots in the input thread, with a measurement test showing
      no consing per motion event once warm.  Keep one batch coalescer for duplicate
      motion within the queue and never coalesce across a button/key/touch event.
- [x] Verify: run `./scripts/run-tests.sh libinput input session touch tablet react`
      plus the new threaded suite; run the nested session gate (stays single-thread);
      on a VT machine, open a real session with `--threads` and confirm device
      hotplug, reload, VT switch away/back and input after resume.  Record skip 77
      honestly when no seat/device is available.

## 2. KMS thread

**Landed as D348.**  Every box below is covered at the seam by
`wayland.test.kms-thread` and the existing DRM/VT suites; a real VT `--threads`
run (hotplug, VT switch, latency measurement on hardware) was not possible on
this machine (no free seat/VT) and is recorded as skipped, as in D347.  KMS
worker opt-in is fixed when a VT output opens; see D348 point 11 for that
deviation from the plan's config wording.

- [x] Write the ADR for KMS ownership and the request/reply catalog, including the
      decision that the KMS thread owns the whole DRM descriptor (not just flips) and
      that framebuffer creation/import returns an immutable handle owned by the card.
- [x] Add the per-card KMS worker in `cf.backend.drm`/`cf.backend.vt`: named thread,
      mailbox of DRM requests, completion queue to main, wake source for completions,
      card pause/resume, and a bounded control-operation path.  Audit `vt.lisp`,
      `drm.lisp`, `output-management.lisp`, `tearing.lisp`, `syncobj.lisp`,
      `drm-lease.lisp`, `compositor.lisp` and rattoon's connector poll for every
      direct DRM call and route it through the worker or a request; add a test/build
      guard that fails when main calls a mutating DRM ioctl directly.
- [x] Move framebuffer and dumb-buffer bookkeeping behind KMS requests: create,
      import dma-buf, destroy, release-retired, and direct-scanout framebuffer
      creation.  Buffer memory stays mapped/owned on main; a request holds a
      reference to the buffer object until the reply or cancel, and tests assert no
      buffer is unmapped while a flip or direct-scanout request still names it.
- [x] Move presentation to the worker: main finishes the frame, sends a present
      request (buffer/fb handle, damage/frame-change record needed for debt repair,
      async/tearing flag, frame/presentation tag), and the KMS thread serialises
      flips and atomic commits.  Completion or cancel comes back with status, vblank
      timestamp and retired buffer; main maps it to frame callbacks, presentation
      feedback, buffer rotation and screen recovery, preserving D283/D284, D260
      tearing, direct scanout, modeset repair and the three-buffer invariants.  Cover
      queueing while a flip is still in flight, timeout/lost flips and refusals.
- [x] Move screen control to the worker: connector inventory and hotplug probes,
      modeset/enable/disable, DPMS blank/unblank, adaptive-sync property, lease
      create/revoke, explicit-sync/syncobj operations, and screen-recovery modesets.
      Rattoon keeps the policy timers and decisions (`poll-connectors`, layout,
      `blank-vt-output` callers) but reads inventory and receives hotplug events as
      snapshots.  No KMS request blocks the worker waiting on main.
- [x] Implement the cursor bypass: main publishes immutable cursor snapshots (accepted
      image/framebuffer, layout box, hotspot, scale, visibility, target output) and
      the authority flag; when authority is `:input`, the input thread posts clamped
      positions directly to the owning card's KMS thread, which coalesces and moves
      the plane without main.  Main still receives motion batches and does hit
      testing, focus and damage asynchronously.  Main switches authority to `:main`
      on any grab, constraint, lock, warp, cursor-image change or output change and
      sends the absolute position; a `:scene` answer from the plane still makes the
      frame paint the pointer, and refusal/hide fallback keep the existing counters
      and one-line explanation.
- [x] Serialise cursor commits against flips and atomic commits inside the KMS thread
      so a cursor move never causes a half-applied atomic state or a plane/frame
      disagreement; test the interleavings (move during flip, image change during
      flip, cursor crossing outputs, VT switch during pending move) with a recording
      fake scanout.
- [x] Implement the VT and session lifecycle gate: on seat disable, park input first
      then KMS (stop accepting frames, cancel queued requests, wait for an in-flight
      commit to finish or be cancelled, ack), then let libseat drop master; on resume,
      re-open/revalidate the card, re-modeset, repaint full frames and restore the
      cursor plane before acknowledging.  `stop` restores modes on the KMS thread,
      releases framebuffers on the owner thread and joins after the broker is idle.
      Test every transition with the recording backend and on a real VT.
- [x] Implement fallback on worker death or a failed pause: main logs the captured
      condition/backtrace, marks queued frames cancelled, takes DRM ownership back on
      the main thread, hides the hardware cursor so the scene paints it, and continues
      on the existing single-thread presenter.  Test failure injected at startup,
      during a flip, during modeset and during disable; the session must stay alive
      or exit with a crash report, never wedge.
- [x] Keep scheduling ordinary: named threads, no real-time policy, no priority
      change that affects correctness.  Record the measured event-to-apply and
      motion-to-plane latencies in the slice notes so a later priority change has a
      baseline.  (The counters and last/max fields are exposed in
      `kms-card-statistics` and the worker test status; no hardware measurement was
      possible on this machine.)

## 3. End-to-end verification and diagnostics

**Landed as D350.**  Diagnostics, the heartbeat stall guard, the recording-backend
responsiveness test and `scripts/threading-gate.sh` are covered by tests; the gate
was walked on hardware and passed (D352, 24 checks, 0 failed), and the physical
hotplug/soak walk was walked on hardware in D353 and closed the last box.

- [x] Extend diagnostics (`cf.compositor` diagnostics, display state dump, crash
      report, eval channel) with per-worker liveness, mailbox depth and high-water
      mark, coalesced/dropped counters, event-to-apply latency, motion-to-cursor-plane
      latency and flip queue latency; a dead or stalled worker must be visible before
      a user notices a frozen pointer.
- [x] Extend the stall guard to watch worker heartbeats as well as the main beat,
      keeping the existing policy that a wedged loop exits with a reason-only crash
      report; a worker that misses its heartbeat degrades through the fallback rather
      than killing the session when main is still healthy.
- [x] Write the responsiveness test on the recording backend: put a test-only stall
      in the main thread, inject a motion burst and keys, and assert cursor commits
      continue at the KMS thread while all keys/buttons are eventually applied in
      order on main and the pointer position converges.  Assert bounded queues under
      a 1000 Hz synthetic stream and stable memory after the burst.
- [x] Add `scripts/threading-gate.sh` (skip 77 with the exact missing prerequisite):
      on a VT machine, start rattoon with the eval socket, block main with an eval
      form that sleeps (a live main stall), drive a synthetic pointer (evemu/uinput or
      an existing test input path) and check the cursor plane moves while main is
      blocked; also check VT switch away/back, hotplug and clean stop.  Document the
      manual walk in `docs/testing.md` for a machine where the synthetic device is
      unavailable.
- [x] Soak a real VT session (hardware gate walked and passed in D352; this walk
      in D353): repeated motion bursts with clients animating, repeated
      config reloads, several VT switches, connector hotplug and client
      connect/disconnect; check fd count, RSS, thread count and queue high-water marks
      stay flat, and the stall guard never fires.  **Walked 2027-01-01** on
      TTY2/card1/HDMI-A-1 with the default threaded session: 303.9 s, 75 cycles,
      3 VT switch round trips, 75 config reloads (38 watcher + 37 SIGHUP), one
      physical HDMI unplug/replug, 75 client churn cycles; fd 53 → 52 (range
      51..55), RSS 451,768 → 460,884 kB (range 307,304–507,072), 14 threads
      constant, mailbox high-water input 1/64 inbox and 3/128 outbox, KMS 2/256
      inbox and 46/256 outbox, all 76 samples `:input` authority, no error or
      stall-guard line, clean stop.  The walk's fixes are D353.
- [x] Run the whole suite with both `--threads` on (where applicable) and off; report
      the exact suite/test counts from the summary line, run `make check`,
      `./scripts/gate.sh`, `./scripts/purity-check.sh` and `./scripts/check-loads.sh`,
      and confirm no new linked/loaded libraries.

## 4. Documents, rollout and closing the plan

- [x] `docs/threading.md`: final ownership table, thread diagram, message catalog,
      ordering guarantees, cursor authority rules, libseat broker, failure/fallback
      paths, scheduling policy and measured latency baseline.
- [x] Update `docs/architecture.md` §5 (diagram and rules), `docs/framework.md`
      (`cf.backend.libinput`, `cf.backend.drm`, `cf.backend.vt`, `cf.session`,
      `cf.compositor` cursor/frame sections), `docs/memory-and-rendering.md` §11
      (per-thread allocation and foreign-memory ownership), `docs/protocol-layer.md`
      §7 if the cycle drain order changed, `docs/config-and-control.md` for the new
      switch/setter, `docs/testing.md` for the new suites and gate, `docs/roadmap.md`
      for the phase/slice record, and `README.md` status/reading list.
- [x] Record any deviation from this plan in the slice's ADR rather than editing the
      settled decisions above silently; keep this checklist honest by ticking steps
      only when their tests/gates pass in the same tree.
- [x] Turn the threaded path on by default for VT sessions once sections 0–3 are
      green on real hardware, with `--no-threads` documented as the diagnostic
      fallback and the single-thread path still covered by the existing gates.
      **Deviation recorded in D351:** enabled by explicit user decision before the
      real-hardware soak was walked; `--no-threads` and `(set-threads :enabled nil)`
      remain the fallbacks.
- [x] Close the plan: re-read it against the implementation, tick the last boxes,
      report what was verified on hardware and what was only headless, and leave the
      tree clean (no scratch logs, PNGs or experiment files in the repo).  D351 is
      the closing record for the plan; D353 records the real-VT soak/hotplug walk
      that closed §3's last box.
