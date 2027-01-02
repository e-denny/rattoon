# D353 — The threaded VT soak walk, and the six defects it found

**Date:** 2027-01-01
**Status:** accepted; closed the §3 real-VT soak/hotplug box in
`docs/threading-plan.md`.  The soak ran on a real VT (`TTY2`, `card1`,
`HDMI-A-1`, 3840x2160) with the default threaded session (no `--threads`
flag): **75 cycles, 3 VT switch round trips, 75 config reloads, 1 physical
unplug/replug, fd count 53 → 52 (range 51..55), 14 threads constant, 76/76
samples with `:input` cursor authority, no error or stall-guard line**, clean
SIGTERM stop.  The walk also found and fixed six defects before that run; the
four earlier attempts (`/tmp/threading-soak-run1.log` through `run4`) are
preserved as evidence of the failures and fixes.
**Slice:** `cl-wayland-core/src/thread.lisp`, `cl-wayland-core/src/ffi-util.lisp`,
`cl-compositor-framework/src/kms-thread.lisp`,
`cl-compositor-framework/src/vt.lisp`, `cl-compositor-framework/src/drm.lisp`,
`tests/unit/thread.lisp`, `tests/unit/kms-thread.lisp`.

**Context.**  The hardware threading gate in D352 passed 24 checks on TTY2,
but it only stalled main, switched VT and stopped; the longer walk in
`docs/threading-plan.md` §3—animating clients, synthetic motion bursts, config
reloads, VT switches, client churn and a physical cable pull—was still owed.
Running it exposed defects that the unit suites and the short gate could not:
one process-killing SBCL runtime invariant, three KMS presentation/completion
faults, a VT-switch screen regression, and a descriptor leak.

**Decision.**

1. **SBCL workers do not block the runtime's deferrable signals.**  `start-thread`
   blocked `SIGINT`, `SIGTERM`, `SIGHUP`, `SIGCHLD` and `SIGUSR1` with
   `pthread_sigmask`.  SBCL's own stop-for-GC signal (`SIGURG`) handler calls
   `lose("deferrable signals partially blocked")` when it runs while only a
   subset of SBCL's deferrable signal set is blocked, which is what a KMS
   worker inside a CFFI call looked like when a full GC landed.  The process
   aborted with `deferrable signals partially blocked: {{1,2,10,15,17}}`, taking
   the session with it (reproduced in isolation with a thread that blocks those
   five signals and calls `clock_gettime` during GC).  On SBCL
   `+worker-signals+` now contains only `SIGUSR1`, which is outside the
   deferrable set; SBCL's signal handlers are process-wide and the reactor's
   handler only posts a command, so termination and reload signals are safe on
   any thread.  Other implementations still block all five for the signalfd
   path.  `wayland.ffi:block-signals`'s docstring records the rule, and
   `wayland.test.thread` checks the mask and that a worker in a foreign call
   survives full GC.
2. **A stale KMS present completion is ignored after its scanout closes.**
   When a cable was unplugged while a present was in flight,
   `blank-vt-output` closed the scanout and cleared its pending flip, then the
   worker's `:ok` completion ran `vt-output-kms-present-completion` and called
   `drm-scanout-complete-pending` on the cleared slot: `The value NIL is not of
   type CF.BACKEND.DRM::DRM-PENDING-FLIP`.  The completion callback now returns
   immediately when SCANOUT is no longer the output's live scanout or is closed,
   and `blank-vt-output`/`disable-vt-output` clear
   `vt-output-kms-pending-request` with the scanout so a later settle cannot
   wait on an abandoned id.  Regression: stale completion after blank is
   ignored without a callback failure.
3. **A refused present completion keeps its condition in scope.**  In
   `vt-output-kms-present-completion`'s non-`:ok` branch, the `setf
   vt-output-kms-last-result` that names `condition` sat outside the `let` that
   bound it, so any refused frame (seen on VT switch away with an animating
   client: EACCES because the kernel had already dropped master) raised `The
   variable CONDITION is unbound` inside the completion callback after logging
   the frame loss.  The result is now recorded inside the `let`.  Regression:
   a refused completion records `:status :error`, `:event :lost` and its
   `drm-error` condition.
4. **DRM warnings from a worker go through the worker log ring.**
   `atomic-commit`, cursor-commit and cursor-refusal warnings in `drm.lisp`
   called `wayland.server:log-message` directly.  In threaded mode those paths
   run on the KMS worker, violating the rule that workers queue lines through
   `wayland.thread:log-worker-message` and main drains them.  `drm-log-warning`
   now picks the worker ring when the caller is not the main entry and keeps
   `srv:log-message` on main; the session's existing drain adds the worker
   name.  Regression: a worker's DRM warning lands as one worker-log record.
5. **Resume re-asks the card's atomic capability on the new descriptor.**  The
   proxy remembered `drm-device-atomic-p` as T from the first descriptor, so
   `drm-open-scanout` after a VT switch skipped `drm-client-cap +
   DRM_CLIENT_CAP_ATOMIC+` on the worker's new descriptor.  Without the atomic
   client cap the kernel omits the connector's `CRTC_ID` property, so
   `drm-atomic-set-mode` failed with "object 138 has no property CRTC_ID",
   `drm-open-scanout` fell back to legacy SETCRTC, the new scanout had no
   cursor plane and `:input` cursor authority never returned.  `kms-card-resume`
   now resets the proxy's `drm-device-atomic-p` to `:unknown` beside
   `drm-forget-properties`.  Regression: resume clears the cached capability
   and property table.
6. **A descriptor-closed scanout still releases its userspace resources.**
   The seat closes the DRM descriptor before the disable hook, so
   `drm-close-scanout` deliberately skips the kernel `RMFB`/`DESTROY_DUMB`
   calls.  It also skipped closing the dma-buf descriptors the GPU renderer had
   exported for each scanout buffer and unmapping their mappings: three leaked
   descriptors per VT switch (run 3 drifted 53 → 61 after three switches; run 4
   without the fix would have done the same).  `drm-release-dumb-userspace`
   now closes the exported dma-buf fd, unmaps the mapping and clears the
   framebuffer id when the scanout is closed on a dead descriptor, without
   issuing any kernel call.  Regression: a descriptor-closed close closes the
   buffers' dma-buf fds and leaves no open descriptors.

**Consequences.**  A threaded VT session now survives the full walk: a cable
unplug/replug keeps the session alive and reconnects the output; hover/reload
bursts and client churn keep queues bounded and descriptors flat; VT switch
away/back resumes the atomic path, cursor plane and `:input` authority; worker
crashes at GC no longer exist; and warnings from the KMS worker flow through
the main drain.  The D346 plan's original wording that all five termination
signals are blocked on workers is superseded on SBCL by decision 1; the D346
reason (single delivery path) is met by SBCL's process-wide handler posting to
the reactor, while `SIGUSR1` stays blocked for the signalfd path.  The soak
walk found no remaining defect in the threaded default; `make check`/`gate.sh`
still stop on the pre-existing non-threading gates recorded in D350/D351.

**Evidence.**  Final walk (2027-01-01, TTY2/card1/HDMI-A-1, default threads):
75 cycles over 303.9 s, 3 VT switch round trips, 75 config reloads (38 on-disk
watcher and 37 SIGHUP), 1 physical HDMI unplug/replug (`HDMI-A-1 went away;
its screen is given back` and `HDMI-A-1 is back at 3840x2160`), 75 client
churn cycles with persistent `weston-simple-shm`/`weston-simple-egl` animators;
fd 53 → 52 (range 51..55), RSS 451,768 → 460,884 kB (range 307,304–507,072 kB),
14 threads throughout (4 registry entries: main, input, one KMS, guard);
mailbox high-water input 1/64 inbox and 3/128 outbox, KMS 2/256 inbox and
46/256 outbox with no drops; max latencies input event-to-apply 95.9 ms, KMS
event-to-apply 213.3 ms, motion-to-plane 12.45 ms, flip-queue 131.6 ms; all 76
samples `:input` authority; 0 `[error]` lines, 0 stall-guard lines, 4 expected
VT-switch EACCES warnings (a frame in flight when the kernel took master, D84/
D123); clean `SIGTERM` stop.  Summary:
`/tmp/threading-soak-final-summary.json` (`ok: true`), full log
`/tmp/threading-soak-final.log`; earlier failure logs
`/tmp/threading-soak-run1.log`..`run4` and the isolated signal-mask reproducer
`/tmp/sbcl-deferrable-repro.lisp`.  Targeted suites after the fixes: `kms-thread`,
`drm-modeset` and `wayland.test.thread` — **3 suites, 225 tests, 0 failed**;
the full suite after the fixes: **62 suites, 1,967 tests, 0 failed, 0 skipped
— PASSED** (`/tmp/threading-soak-final-full-suite.log`); `./scripts/purity-check.sh`
`purity: ok` and `./scripts/check-loads.sh` loaded all six systems with no
libwayland or libwlroots.
