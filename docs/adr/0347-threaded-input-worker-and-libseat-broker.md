# D347 — The rattoon-input worker, immutable input batches and the libseat broker

**Date:** 2026-12-31
**Status:** accepted; slice 1 of `docs/threading-plan.md` landed.  Unit and client
suites, the nested session gate, the input gate's non-seat path, load/purity checks and
configuration load pass.  Real VT `--threads` verification was not possible on this
machine (no free seat/free VT); the seat portion of the input gate skipped with errno
38 because a running compositor owns the session.
**Slice:** `cl-compositor-framework/src/libinput.lisp`,
`cl-compositor-framework/src/input-thread.lisp` (new),
`cl-compositor-framework/src/session.lisp`, `cl-compositor-framework/src/package.lisp`,
`cl-compositor-framework/cl-compositor-framework.asd`, `rattoon/src/session.lisp`,
`rattoon/src/config.lisp`, `rattoon/src/init.lisp`, `tests/unit/input-thread.lisp`
(new), `tests/cl-wayland-tests.asd`, `tests/runner.lisp`, `docs/threading.md`,
`docs/threading-plan.md`, `docs/architecture.md` §5, `docs/framework.md`,
`docs/config-and-control.md`, `docs/testing.md`.

**Context.** Slice 0 (D346) left the single-threaded libinput driver on the main
thread.  Slice 1 moves libinput context ownership, polling, raw decoding and pointer
delta accumulation to a named `rattoon-input` thread while main keeps Wayland
protocol, policy, scene/rendering, the sink seam, authoritative pointer policy and
`libseat`.  The slice must preserve the single-thread fallback, keep headless/nested
sessions single-threaded, copy every libinput event field before destroy, and keep
motion publication allocation-free once its preallocated batch is warm.

**Decision.**

1. **Immutable input snapshots and batches.**  `input-device-snapshot` is a
   read-only structure copied out of libinput while the device pointer is alive;
   `input-event-snapshot` (the historical `raw-event` type) carries the decoded
   event fields, per-stream sequence, monotonic timestamp, coalesced count,
   resolved pointer position and device-configured flag, with no libinput pointer or
   device pointer retained.  `input-event-batch` is the batch envelope sent to main:
   a fixed vector of preallocated event slots with sequence, timestamp, live count,
   ignored delta and coalesced count.  Device and simple lists are freshly copied or
   converted from the structure before publication; the main thread converts the
   device snapshot to a fresh plist at application time so policy sees the existing
   shape.
2. **The input thread owns libinput.**  `open-input`/`start-input` with `:threads t`
   (rattoon's VT opt-in) starts a `rattoon-input` worker through
   `wayland.thread:start-thread` (bordeaux-threads, blocked worker signals).  The
   worker creates the interface, udev handle and libinput context, polls libinput's
   descriptor plus the inbox eventfd, dispatches and decodes events there, and
   destroys every event in an `unwind-protect`.  `SUSPEND` stops polling and calls
   `libinput_suspend` without freeing the context; `RESUME` calls `libinput_resume`;
   `CLOSE` releases device references, unrefs the context, frees the interface/udev
   and exits on the owner thread.  Main's single-thread path is unchanged.
3. **Main applies batches with the existing seam.**  Main registers the outbox wake
   eventfd as a reactor source; its callback drains batches during the source phase
   before timers and idles.  `apply-raw-event`, `deliver` and the sink run exactly
   once per event in sequence order on main, with a main-thread assertion in both
   functions.  Rattoon's `advance` also calls `cf:drain-input` before its seat and
   display work so batches stashed during a control wait are applied first.  A
   differential test runs one scripted event stream through both paths and gets the
   same sink trace, counters and pointer position.
4. **Pointer arithmetic moved to the worker; main stays authoritative.**  The worker
   holds an immutable `(width, height)` geometry snapshot and computes accumulated,
   clamped pointer positions for relative and absolute motion; snapshots carry the
   resolved position, raw deltas and sequence, and `apply-raw-event` uses the
   resolved position without re-accumulating.  `set-input-geometry` updates the
   snapshot through a command.  Main still owns the compositor pointer, grabs,
   constraints and confinement; `inject-pointer-motion` remains the final word.
5. **Device configuration is a command.**  Main sends the compositor's pointer
   settings plist as an `input-command :settings` with a copied immutable payload.
   The worker stores the snapshot, configures new devices with it and applies it to
   every held device pointer; it returns an `input-result` with the applied count or
   an error message.  `set-pointer-settings` / `refresh-pointer-settings` wait for
   that completion result (logging and recording an error), and main never calls a
   libinput device setter in threaded mode.  Every actual libinput device setting
   this framework uses is covered: acceleration speed/profile including custom
   curves, natural scroll, tap and drag lock/button map, click method, scroll
   method/button/lock, left-handed, send-events, disable-while-typing, calibration
   and per-device overrides.  **Deviation from the plan's wording:** keymap, repeat
   and LED updates are not libinput device state in this framework; the keymap and
   repeat rate are xkb/`wl_seat` state on main and no LED API is used.  No libinput
   keyboard setter exists here to route, so none was invented; any future LED
   control must use the same settings-command path.
6. **libseat broker on main.**  Threaded `open_restricted`/`close_restricted`
   callbacks post an `input-broker-request` (path/flags or fd, plus a fixed
   monotonic deadline) to the outbox and wait on the broker reply mailbox for an
   `input-broker-reply` descriptor or `-errno`.  Main services broker requests in
   both the reactor cycle and every bounded control wait (`wait-for-input-result`),
   opens/closes only on main through `cf.session` (or `open(2)` without a seat),
   records descriptor ownership on main, refuses opens while the session is
   disabled with `-EBUSY`, and checks the deadline before opening so a late reply
   cannot leak a descriptor.  Request timeouts return `-ETIMEDOUT` (`-110`); a main
   stall delays an open until main returns and cannot deadlock it.
7. **VT park/resume and close handshake.**  `cf.session` gains a pre-disable hook
   list that runs after the state becomes `:disabled` and before the seat closes
   and acknowledges its devices.  A threaded driver parks its worker there
   (`libinput_suspend` closes its descriptors through the broker while the seat
   still holds them); the old on-disabled hooks remain after the acknowledgement.
   The enable hook resumes the worker and services its open requests while waiting.
   `close-input` sends `CLOSE`, removes the reactor source and seat hooks, keeps
   servicing broker requests while joining the worker with a bounded timeout, then
   closes mailboxes and releases any descriptors the broker still held.  It never
   joins while an open request is outstanding.
8. **Preallocated batches and one coalescer.**  The worker and main share a
   lock-protected fixed pool of batches whose event slots are preallocated up front.
   Motion and duplicates in the current batch/epoch coalesce latest-wins per stream
   (carrying accumulated position, sequence and coalesced count); any non-motion
   event clears the coalescing slots so keys, buttons, touch/tablet and device events
   are barriers and are never reordered or dropped.  Publication tags the stream and
   sequence, resolves motion against the geometry snapshot and copies into a free
   slot without allocating.  The measurement test drives 1000 warm motion
   publications and asserts zero bytes consed.
9. **Failure and fallback.**  A worker condition is captured by
   `wayland.thread:start-thread` or the per-event handler without entering the
   debugger; a fatal snapshot is delivered on the outbox, logged with its backtrace
   on main, recorded in callback-errors and requests a clean stop of the live
   session loop rather than continuing without input.  The single-thread path remains
   the default and explicit fallback (`--no-threads`, omitted `set-threads`,
   headless/nested sessions); `set-threads` and configuration reloads swap a live
   VT session's driver once when the request changes.
10. **Contract extensions.**  `cf.session` exports `session-on-pre-disable`,
    `add-session-pre-disable-hook` and `remove-session-pre-disable-hook`.
    `cf.backend.libinput` exports the snapshot/batch readers, `input-driver-threaded-p`,
    `drain-input`, `set-input-geometry`, `submit-input-script`,
    `flush-threaded-input` and the threaded settings/result accessors.  `cf` imports
    and exports `drain-input` and `set-input-geometry`.

**Consequences.**  VT sessions started with `--threads` or a configuration's
`(set-threads :enabled t)` run real libinput on `rattoon-input`; the default remains
single-threaded and headless/nested stay single-threaded.  The single-thread code in
`cf.backend.libinput` is still the tested fallback, not dead code.  Main's
application path and policy never changed shape: the same decoded event fields reach
`apply-raw-event`/`deliver`/the sink.  Device state and libinput pointers never live
on main in threaded mode, and libseat device calls stay on main.  The next slice can
build the KMS worker on the same substrate; the hardware cursor bypass remains slice
2 work and is not implemented here.

**Evidence.**  `wayland.test.input-thread` (new): 16 tests, 0 failed, including the
differential trace, motion coalescing/barriers, main-thread assertion, settings
command result, broker open/close/disable refusal/stall/timeout, VT park/resume,
order before timers and the zero-consing measurement.  Targeted regression
(`libinput input session touch tablet react input-thread thread config rattoon`):
**13 suites, 757 tests, 0 failed, 0 skipped**.  Full suite:
**61 suites, 1933 tests, 0 failed, 0 skipped** — PASSED.  `./scripts/nested-gate.sh`: PASSED
(nested session stays single-threaded).  `./scripts/input-gate.sh`: 34 checks,
1 skipped (seat `open-seat` errno 38 because this session already has a seat owner);
the direct `/dev/input` decode path opened 9 of 18 event nodes and passed, with no
descriptor leak.  `./scripts/check-loads.sh` loaded all six systems and reported
`purity: no libwayland or libwlroots in the image`; `./scripts/purity-check.sh`
reported `purity: ok`; `./scripts/rattoon.sh --check-config` reported the user config
`loaded`.  **Not run:** real VT session with `--threads` (device hotplug, live
configuration reload, VT switch away/back and input after resume) — this machine has
no free VT/seat for a session, so the check is skipped honestly; the same transitions
are covered at the seam level by the broker and VT park/resume unit tests.
