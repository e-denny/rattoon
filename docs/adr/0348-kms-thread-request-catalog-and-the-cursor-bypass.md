# D348 — The per-card KMS worker, request catalog and cursor bypass

**Date:** 2027-01-01
**Status:** accepted; slice 2 of `docs/threading-plan.md` landed.  Unit and client
suites pass; the KMS worker, proxy protocol, asynchronous presentation, buffer
references, cursor serialisation, pause/resume, fallback and the direct-ioctl guard
are covered by `wayland.test.kms-thread` (17 tests) and the existing DRM/VT/VT-frame
suites.  No real VT `--threads` run was possible on this machine (no free seat/VT);
the recording backend covers every transition at the seam.
**Slice:** `cl-compositor-framework/src/drm.lisp`,
`cl-compositor-framework/src/kms-thread.lisp` (new),
`cl-compositor-framework/src/compositor.lisp`,
`cl-compositor-framework/src/input-thread.lisp`,
`cl-compositor-framework/src/vt.lisp`,
`cl-compositor-framework/src/package.lisp`,
`cl-compositor-framework/cl-compositor-framework.asd`,
`rattoon/src/session.lisp`, `tests/unit/kms-thread.lisp` (new),
`tests/cl-wayland-tests.asd`, `tests/runner.lisp`, `docs/threading.md`,
`docs/threading-plan.md`, `docs/architecture.md` §5, `docs/framework.md`,
`docs/memory-and-rendering.md` §11, `docs/config-and-control.md`,
`docs/testing.md`.

**Context.** Slice 1 (D347) moved libinput onto `rattoon-input` and left every DRM
call on the main thread.  Slice 2 moves one card's DRM descriptor and every ioctl
against it onto a named `rattoon-kms-<card>` worker: framebuffer and dumb-buffer
bookkeeping, page flips and atomic commits, modesets/DPMS/adaptive-sync, connector
inventory and hotplug, leases, syncobjs and the hardware cursor plane.  Main keeps
policy, the scene, renderers, buffer mappings, `libseat` and all client-visible
state.  The slice must preserve the single-thread fallback, the three-buffer
presentation invariants (D283/D284), tearing control (D260), direct scanout and
modeset repair.

**Decision.**

1. **One worker owns the whole descriptor.**  A card's DRM descriptor is
   adopted on the `rattoon-kms-<card>` thread.  `kms-card` is main's facade:
   bounded inbox/outbox mailboxes, request/completion bookkeeping, buffer
   references, latest cursor snapshots and statistics.  `kms-proxy-device` is a
   `drm-device` subclass on main whose kernel-call methods send immutable
   `kms-request` values and wait bounded for a `kms-completion`.  No CLOS graph,
   foreign pointer, property cache or DRM descriptor is shared mutably.  The real
   `drm-device` records its owner thread; a direct kernel method called from
   another thread is refused with `drm-error`, and a source test checks that
   `vt.lisp`, `compositor.lisp`, `output-management.lisp`, `tearing.lisp`,
   `syncobj.lisp`, `drm-lease.lisp` and rattoon's connector code contain no raw
   `%drm-` ioctl calls.  Read-only card probes used by `choose-cards` remain in
   `drm-driver-at`/`card-has-a-screen-p` before a worker exists.
2. **Request/reply catalog.**  `kms-card-send`/`kms-card-request` copy all
   payloads and use `wayland.thread` mailboxes.  Control operations (inventory,
   dumb/framebuffer create/import/release, client capability, property/blob reads,
   plane formats, atomic commit triples, master, program-crtc, syncobj and lease
   calls) execute on the worker and reply with status/value/errno/operation.  An
   atomic commit is sent as the recorded `(object-id object-type property-name
   value)` trail and rebuilt against the worker's property table, so no libdrm
   request pointer crosses the boundary.  No request makes the worker wait on main.
3. **Presentation is asynchronous.**  The worker serialises flips per CRTC and
   keeps one flip in flight; `kms-submit-present` sends a `:present` request with
   CRTC, plane/atomic choice, framebuffer, buffer index, async/tearing flag, tag
   and timeout.  Present requests beyond the in-flight flip wait in a bounded
   per-CRTC queue (depth two, refusing with `:queue-full`).  A DRM event retires
   the flip and posts a completion with status, the kernel event/vblank timestamp,
   retired buffer index and tag; a deadline expiration posts `:timeout`, a refused
   queue posts `:error`, and pause/fallback posts `:cancelled`.  Main's
   `drm-scanout` bookkeeping, presentation callbacks, deferred callbacks, retired
   direct-scanout framebuffer release and screen-recovery path consume those
   completions.  The compatibility `drm-scanout-await-flip` on a proxy consumes
   `:flip-event` completions so single-thread callers of the DRM module still work
   over a proxy.
4. **Screen control and hotplug.**  Adapter control requests cover inventory,
   modeset/SETCRTC, DPMS (`drm-set-crtc-active` through the atomic trail),
   adaptive-sync, lease create/revoke, syncobj create/export/import/wait/signal/
   destroy and recovery modesets.  Rattoon keeps its connector-poll timer and
   policy; an inventory is an immutable snapshot returned by the worker, and a
   kernel hotplug event additionally produces a `:hotplug` completion carrying a
   fresh non-probing inventory snapshot for watchers.
5. **Buffer memory stays on main; requests hold references.**  Dumb-buffer
   mappings for a real card are mmapped on main from the offset the worker's
   `MAP_DUMB` ioctl returned; the worker owns the ioctl and the descriptor.
   Main retains a reference for every buffer named by an outstanding KMS request
   and releases it on completion, cancellation or fallback.  `drm-destroy-dumb` on
   a proxy defers its teardown until the last reference is gone, so a flip never
   scans unmapped memory.  A recording device's own mapping method runs on the
   worker for the test seam.
6. **Cursor bypass with immutable snapshots and authority.**  Main publishes a
   `kms-cursor-snapshot` (output id, CRTC/plane, handle/framebuffer, picture and
   output geometry, pointer position, hotspot, scale, visibility, image tag) plus
   `:input` or `:main` authority.  The snapshot is published when the VT cursor
   sync runs; a cursor-image change, geometry/scale change, grab, pointer
   constraint, session lock or non-`:plane` answer forces `:main`, otherwise
   `:input`.  With `:input`, `rattoon-input` posts clamped `kms-cursor-position`
   values straight to the owning card's coalescing inbox through a
   `kms-cursor-route`; the worker clamps again, moves the plane and counts
   coalesced/deferred moves without waking main.  With `:main` the worker ignores
   input-thread positions and applies the absolute position in the snapshot or
   `:cursor-position` request.  Main still receives and applies every motion batch
   for hit testing, focus and damage.
7. **Cursor commits serialise with flips on the worker.**  All requests run in
   one worker loop, and a cursor move or image change arriving while a flip for
   its CRTC is in flight is stored as deferred state, not committed mid-flip.
   The flip completion flushes the latest deferred snapshot before the next queued
   present is issued, so the plane never shows a picture from an unretired frame;
   a pause clears deferred state so a lost move is not applied after resume.
8. **VT park/resume/stop lifecycle.**  `cf.backend.vt` installs a KMS pre-disable
   hook; rattoon orders it after the input park hook.  On disable, input parks
   first, then the KMS worker is told `:pause` (stop accepting frames, cancel
   queued presents, acknowledge while still answering control requests) and
   libseat then revokes the descriptor.  On enable the seat's new descriptor is
   adopted by the existing worker (`:resume`) and the scanout is re-opened and
   repainted; `stop`/`close-vt-output` closes the scanout, joins the worker
   bounded and closes its mailboxes.  `close-vt-device` keeps a parked worker on a
   VT switch and only stops it when the seat is still enabled.
9. **Fallback on worker death or failed pause.**  A worker condition is captured
   by `wayland.thread` with a live backtrace and delivered on the outbox; main
   logs it, cancels every pending request/callback with `:cancelled`, joins the
   worker bounded, adopts a direct `drm-device` on main from the descriptor the
   worker left open (or reuses the test device), calls the output fallback hook to
   replace the scanout device, hide the hardware cursor and force the scene cursor,
   and continues on the single-thread presenter.  A startup failure leaves the
   descriptor open for main and leaves the card marked `fallback-p`.
10. **Scheduling and measurements.**  Workers are named bordeaux-threads with the
    standard signal mask and ordinary scheduling; no RT priority is set.
    `kms-card-statistics` exposes mailbox depth/high-water, coalesced/dropped
    counts, request and flip counters, last/max event-to-apply and flip latencies,
    buffer references and fallback state; the worker's `:test-status` exposes
    cursor moves/sets/coalesced/defers and last/max motion-to-plane latency.  The
    slice records no measured production latency on real hardware (no VT available
    here); the counters are the baseline for a later real-hardware measurement.
11. **Deviation from the plan's wording.**  KMS worker selection is fixed when a
    VT output opens (`:threads` from `--threads`/`--no-threads` before the seat is
    taken).  A configuration file loads after the VT output already exists, so
    `(set-threads :enabled t)` from a file switches the live input driver as in
    D347 but cannot convert an already-open card's descriptor owner without
    racing libseat's ownership; the KMS worker takes effect on the next VT
    session start.  This is recorded here rather than silently widening the
    slice; the plan's section 4 default-on step will make this the ordinary path.
    Hotplug is delivered as a snapshot from the existing poll plus an optional
    `:hotplug` completion, not as a worker-pushed event queue in rattoon.

**Consequences.**  A VT session started with `--threads` runs both `rattoon-input`
and `rattoon-kms-<card>`; all DRM ioctls on that card happen on its worker, while
main keeps policy, rendering, buffer mappings and `libseat`.  The single-thread
path is unchanged and remains the default and fallback; headless and nested
sessions never start a KMS worker.  `cf.backend.drm` gains proxy-aware generic
calls and the worker/proxy package exports; `cf.backend.vt` gains `:threads` on
`open-vt-output`, KMS presentation/fallback seams and cursor publication;
`cf.compositor` gains `compositor-cursor-authority`; `cf.backend.libinput` gains
`set-input-cursor-routes`.  The next slice (section 3) can surface the statistics,
stall heartbeats and responsiveness test in diagnostics.

**Evidence.**  `wayland.test.kms-thread` (new): **17 tests, 0 failed**,
including the named worker/owner-thread guard, control catalog, proxy scanout and
flip injection, asynchronous present queueing, timeout/refusal, deferred buffer
destruction, cursor authority/clamping/coalescing, cursor-vs-flip serialisation,
VT park hook order, parked move reset, input-route delivery, VT output
present/fallback seams, startup failure and fatal-worker fallback.  Targeted
regression (`drm-modeset session input-thread drm`): **7 suites, 297 tests,
0 failed, 0 skipped**.  Targeted regression (`rattoon config init session
input-thread kms-thread`): **7 suites, 659 tests, 0 failed, 0 skipped**.
Full suite (after the Pango/fontconfig MXCSR fix in D349): **62 suites, 1,950
tests, 0 failed, 0 skipped — PASSED**.  `./scripts/nested-gate.sh`:
PASSED (nested session stays single-threaded).  `./scripts/check-loads.sh` loaded
all six systems and reported `purity: no libwayland or libwlroots in the image`;
`./scripts/purity-check.sh` reported `purity: ok`.  **Not run:** a real VT session
with `--threads` (hotplug, VT switch away/back, resume, live latency measurement)
— this machine has no free VT/seat for a session; the recording backend covers
the transitions at the seam.
