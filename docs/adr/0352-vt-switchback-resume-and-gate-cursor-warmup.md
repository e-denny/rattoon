# D352 — VT switch-back resume, lease hook capture and gate cursor warm-up

**Date:** 2027-01-01
**Status:** accepted; fixed the failures from the first three real-hardware runs of
`scripts/threading-gate.sh` on TTY2 with `CL_THREADING_GATE_SWITCH_VT=3`
(`/tmp/threading-gate.1.out`: 23 checks, 3 failed; then 24 checks, 3 failed; then
24 checks, 1 failed).  The fourth run, `/tmp/threading-gate.3.out`, passed **24
checks, 0 failed** on `card1`/`HDMI-A-1`, including cursor moves and latency while
main was blocked, diagnostics, the VT switch away to VT3 and back, and clean
thread teardown.  The physical hotplug and real-VT soak walk in
`docs/threading-plan.md` §3 remain open.
**Slice:** `cl-compositor-framework/src/kms-thread.lisp`,
`rattoon/src/session.lisp`, `scripts/threading-gate.lisp`,
`tests/unit/kms-thread.lisp`.

**Context.** The first hardware gate run started the threaded VT session and
passed the input/KMS worker, diagnostics and clean-stop checks, but failed:
cursor moves while main was stalled, the motion-to-plane latency check, and
"the outputs took the screen again" after the VT switch back.  Two hook errors
were logged on the switch: a lease disable hook called
`session-drm-lease-devices` on the `cf.session` seat argument instead of the
rattoon session (`no applicable method`), and the enable path raised `The value
NIL is not of type (SIGNED-BYTE 32)` when binding a CFFI value.  The cursor
check also raced the first-frame cursor authority: the gate stalled main before
any frame had published an `:input` cursor snapshot, so the input worker's
direct positions were ignored under `:main` authority.  The KMS worker also
logged an alarming error for the expected `TAKE-MASTER` EACCES on an
unprivileged VT descriptor.

**Decision.**

1. **Resume returns the device description.**  `kms-worker-handle-request`'s
   `:resume` branch returned `T`; `kms-card-resume` only refreshes the proxy
   device's fd and metadata when the reply is a plist with `:fd`.  After a VT
   switch back the proxy fd stayed `NIL`, so the first DRM call in
   `enable-vt-output` failed while binding a CFFI argument and the output never
   re-enabled.  `:resume` now returns
   `(kms-worker-device-description (kms-worker-device worker))`, and
   `kms-pause-cancels-queued-presents-and-resume-accepts-new-ones` clears the
   proxy fd before resume and asserts it is restored.
2. **Lease disable hook captures the rattoon session.**  The hook installed in
   `session.lisp` shadowed the outer rattoon `session` with its seat-session
   argument and declared it ignored, so `(session-drm-lease-devices session)`
   ran on a `cf.session:session`.  Renaming the parameter to `seat-session`
   leaves the outer binding in scope and revokes leases correctly on VT disable.
3. **The gate settles cursor authority before stalling.**  The first published
   cursor snapshot is always `:main` because the image tag changed; a later
   frame with the same image publishes `:input` when no grab/constraint/lock is
   active.  `scripts/threading-gate.lisp` now requests frames and advances until
   the card has a snapshot with `:input` authority before sending the eval form
   that sleeps, and checks that the worker's `:cursor-applied` list is non-empty
   rather than merely a list.  This is the real startup sequence the desktop
   performs; it is not a forced authority switch.
4. **Cursor snapshot lookup compares output ids by content.**  The second gate
   run showed authority was still `:main` after warm-up frames because
   `vt-output-publish-kms-cursor` used `EQL` on the freshly formatted
   `vt-output-cursor-output-id` string, so `previous` was always `NIL` and
   `changed-p` was always true.  Changed to `EQUAL`; a unit test publishes the
   same snapshot twice and asserts `:main` then `:input`.  This bug meant the
   cursor bypass never engaged on a real VT session, not merely in the gate.
5. **Deferred cursor commits record their latency.**  The third hardware run
   passed everything except the motion-to-plane latency check: the cursor move
   had been deferred behind the flip in flight and applied when that flip
   retired, and only the non-deferred branch recorded a timestamp.  The worker
   now keeps the latest input timestamp per output in `cursor-times`,
   `kms-worker-apply-cursor` records motion-to-plane latency when the plane
   actually moves (direct or after a defer), and a unit test submits a position
   during a flip and asserts the metric appears only after the completion.
6. **Expected master refusal is quiet.**  `kms-worker-drain-inbox` no longer
   logs `:master-request` EACCES/EBUSY as a worker error; master is best effort
   on a VT and the CRTC programming remains the authoritative answer (D59).

**Consequences.**  A threaded VT session can survive switch away/back: the KMS
worker adopts the seat's new descriptor, `kms-card-resume` refreshes the proxy,
and `enable-vt-output` programs the screen again.  The gate's stall check sees
the cursor bypass only after authority has genuinely become `:input`, and the
lease disable hook runs.  No protocol, policy or single-thread path changes.

**Evidence.**  `wayland.test.kms-thread`: **23 tests, 0 failed** (including the
resume/proxy-fd, cursor-authority and deferred-latency regressions); targeted
suites (`kms-thread rattoon`) passed before the final fixes (476 tests), and the
full suite after them: **62 suites, 1,961 tests, 0 failed, 0 skipped — PASSED**
(log `/tmp/slice4-full4.log`).  `scripts/threading-gate.sh` on hardware (TTY2,
`CL_DRM_MODESET_CARD=/dev/dri/card1`, `CL_DRM_MODESET_ALLOW=1`,
`CL_THREADING_GATE_SWITCH_VT=3`): **24 checks, 0 failed** (`/tmp/threading-gate.3.out`).
It still skips 77 on a machine whose seat is held by another compositor.  The
physical hotplug and real-VT soak walk remain the open §3 box.
