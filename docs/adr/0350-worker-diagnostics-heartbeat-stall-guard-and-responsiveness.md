# D350 — Worker diagnostics, heartbeat stall guard, responsiveness test and VT gate

**Date:** 2027-01-01
**Status:** accepted; slice 3 of `docs/threading-plan.md` landed.  The full unit suite
and the slice-3 seam tests pass.  The new hardware gate `scripts/threading-gate.sh`
skips 77 on this machine (no allowed card with a connected connector; the running
session owns the seat), so the real VT switch/hotplug/soak walk is still unchecked in
the plan and documented in `docs/testing.md` §11.  `make check` and `./scripts/gate.sh`
stop on pre-existing gate failures untouched by this slice (see Consequences/Evidence).
**Slice:** `cl-wayland-core/src/thread.lisp`, `cl-wayland-core/src/packages.lisp`,
`cl-compositor-framework/src/kms-thread.lisp`,
`cl-compositor-framework/src/input-thread.lisp`,
`cl-compositor-framework/src/libinput.lisp`,
`cl-compositor-framework/src/diagnostics.lisp`,
`cl-compositor-framework/src/package.lisp`,
`cl-compositor-framework/cl-compositor-framework.asd`,
`rattoon/src/session.lisp`, `scripts/threading-gate.sh` (new),
`scripts/threading-gate.lisp` (new), `tests/unit/thread.lisp`,
`tests/unit/input-thread.lisp`, `tests/unit/kms-thread.lisp`,
`tests/unit/rattoon.lisp`, `docs/threading.md`, `docs/threading-plan.md`,
`docs/testing.md`, `docs/framework.md`, `README.md`.

**Context.** Slices 1 (D347) and 2 (D348) moved libinput and DRM onto named
`rattoon-input` and `rattoon-kms-<card>` workers.  The remaining slice before
default-on must make a dead or frozen worker visible before the user notices a frozen
pointer, make the stall guard watch worker heartbeats as well as the main loop, prove
on the recording backend that cursor commits continue while main is blocked and that
keys/buttons still apply in order with bounded memory/queues, and add a hardware VT
gate that exercises the threaded session with a live main stall, the eval socket, VT
switch and clean stop.

**Decision.**

1. **Diagnostics are lock-protected counters, not worker requests.**  `cf:dump-state`
   now writes the `wayland.thread` registry and a `workers:` section after the server
   state dump.  The input driver exposes `input-driver-statistics` (worker liveness
   from the registry, mailbox depth/high-water/coalesced/dropped from
   `wayland.thread:mailbox-statistics`, batch coalesced/dropped counts, event-to-apply
   latency and event counters) and `list-input-drivers-for-compositor`; neither waits
   on a worker request.  `kms-card-statistics` keeps its non-blocking main-side plist
   and adds worker liveness/name/failure, inbox/outbox statistics, event-to-apply,
   flip-queue (`:flip-queue-latency`/`:max-flip-queue-latency`), and worker-side
   motion-to-cursor-plane latency and flip-queue depth via a small lock-protected
   `kms-worker-metrics` box.  `list-kms-cards`/`find-kms-card-by-worker-entry` is a
   lock-protected registry (cards stay registered through fallback so a crash report
   shows the dead worker; stop/kill unregister them).  `wayland.thread` gains
   `mailbox-statistics`.  `cf:dump-state` is what crash reports write and what the
   eval channel returns, so all three surfaces show the same lines.
2. **The stall guard watches main and worker beats.**  `start-stall-guard` takes an
   optional `:worker-seconds` (defaulting to `:seconds`) and `:on-worker-stall`.  The
   main-beat path is unchanged: a missed main beat writes a reason-only crash report
   and exits 70.  While main is healthy the guard scans live registry entries of kind
   `:input` and `:kms` and reports each stalled entry once.  The input worker now
   polls with a finite 100 ms timeout and the KMS worker already polls at 20 ms, so an
   idle worker keeps touching its beat instead of looking stalled.  `:input` workers
   are started with kind `:input`, KMS workers with kind `:kms`; the guard thread
   stays `:guard` and the main entry `:main`.
3. **Worker-stall degradation routes through main.**  `rattoon::handle-worker-stall`
   logs the worker and age.  For a stalled KMS worker whose card is live it posts a
   fallback command to the session's live reactor; main then runs the existing D348
   `kms-card-fallback` (cancel queued frames, take DRM ownership back, hide the
   hardware cursor, continue on the single-thread presenter).  A stalled input worker
   cannot be transparently handed to the single-thread driver while its libinput
   context and device grabs sit on the stuck thread, so main asks the session loop to
   stop cleanly — the same degradation D347 chose for input worker failure, not an
   abrupt process exit.  No worker enters the debugger.
4. **Responsiveness is tested at the recording seam.**  `wayland.test.kms-thread`
   queues a 1000-event synthetic input script (motions, keys and buttons) on a real
   threaded input worker with a cursor route to a recording KMS card, then parks main
   in the test-only `stall-main` hook.  A helper release thread waits for the KMS
   recording device to reach the clamped final cursor position while main is still
   parked; after main returns, keys/buttons are asserted in order, the pointer
   converges, mailbox high-water is within capacity with zero drops, the batch pool is
   reused, and a full GC/heap measurement after a repeated burst stays bounded.
5. **The hardware gate is one honest script.**  `scripts/threading-gate.sh` loads
   `scripts/threading-gate.lisp`, which applies the DRM gates' two-setting rule
   (virtual card, or `CL_DRM_MODESET_CARD` + `CL_DRM_MODESET_ALLOW=1`), probes for a
   connected connector, and skips 77 with the exact missing prerequisite when the
   seat is owned or no allowed card exists.  On a usable console it starts rattoon in
   `:drm --threads` mode with the eval socket, sends a form over that socket that
   queues synthetic input through the input worker and sleeps on main, and checks that
   the KMS worker's cursor-move count increased and its motion-to-plane latency is
   published while main was blocked.  It then checks the key/button/pointer
   convergence, `cf:dump-state` over the eval channel (`threads:`, `workers:`, `kms `,
   `input ` and the card name), an optional `CL_THREADING_GATE_SWITCH_VT` round trip,
   and clean stop (screen released, workers unregistered, card registry empty).
   Connector hotplug remains a physical action and is documented as the manual walk
   in `docs/testing.md` §11.
6. **Slice-3 scope leaves the soak and default-on for later.**  The real VT soak
   (motion bursts with animating clients, reloads, VT switches, hotplug, fd/RSS/thread
   flatness) is left as the one unchecked slice-3 item until it can be walked on
   hardware; slice 4 (documents, rollout/default-on) is not started.

**Deviations and limits.**  Input-worker heartbeat loss degrades to a clean session
stop rather than a single-thread fallback, because the libinput context and grabs
cannot be taken over from a stuck owner; the plan's "degrades through the fallback"
sentence applies directly to the KMS side.  The KMS fallback request is posted to the
reactor so the guard thread never mutates main-owned state.  The hardware gate and
soak were not runnable here: this machine has one amdgpu card with a live session on
`tty2` and no free seat/VT, so `scripts/threading-gate.sh` exits 77 with the no
allowed card prerequisite, and the plan keeps §3's soak box unchecked.

**Consequences.**  `cf:dump-state`, crash reports and eval-channel queries now expose
thread and worker liveness/mailbox/latency diagnostics without blocking on a worker;
an idle input or KMS worker beats its heartbeat; a stalled worker is reported once
and degrades without taking the session down while main is healthy.  The recording
backend regression pins cursor bypass responsiveness, event ordering, bounded queues
and memory stability under a 1000-event source.  `scripts/threading-gate.sh` is the
hardware check for slice 4's default-on decision.  `make check` and `./scripts/gate.sh`
still fail on pre-existing non-threading gates (seat-gate's exact capabilities
assertion expects pointer|keyboard while D287's compositor also advertises touch;
scene/tinywl-parity/focus-stack hit-test/forwarding failures; vkcube's dmabuf
animation; gate.sh has an unquoted apostrophe in its final printf); none of those
paths are touched by this slice.

**Evidence.**  Targeted slice suites (`./scripts/run-tests.sh thread rattoon`):
**4 suites, 505 tests, 0 failed, 0 skipped — PASSED**, including
`wayland.test.kms-thread` 20 tests (17 slice-2 + 3 slice-3),
`wayland.test.input-thread` with the new statistics test and
`wayland.test.rattoon` with the three new guard/diagnostics tests.  Full suite:
**62 suites, 1,957 tests, 0 failed, 0 skipped — PASSED** (log
`/tmp/slice3-full.log`).  `./scripts/nested-gate.sh`: PASSED (nested session stays
single-threaded).  `./scripts/purity-check.sh`: `purity: ok`.
`./scripts/check-loads.sh`: all six systems loaded and `purity: no libwayland or
libwlroots in the image`.  `./scripts/rattoon.sh --check-config`: user config loaded.
`./scripts/threading-gate.sh`: exit **77** (skip, exact prerequisite: no allowed DRM
card with a connected connector; cards: card1).  `make check` passed the unit suite
(62 suites, 1,957 tests), fuzz, fuzz-client, loads, purity, server, c-probe, frame
and xdg-shell before failing at `seat-gate` on the pre-existing capabilities-7
assertion; the remaining Make targets were run individually and `scene-gate` failed
on a pre-existing hit-test/focus case (scene-gate is unchanged by this slice).
`./scripts/gate.sh`: unit suite 62 suites/1,957 tests passed; overall **23 passed,
5 failed, 2 skipped** on pre-existing non-threading gates (seat, scene, tinywl parity,
focus stack, vkcube dmabuf), plus the pre-existing bash syntax error at line 575.
No new libraries are loaded or linked.
