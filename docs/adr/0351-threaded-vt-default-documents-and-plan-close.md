# D351 — Threaded VT default, slice-4 documents and plan close

**Date:** 2027-01-01
**Status:** accepted; slice 4 of `docs/threading-plan.md` landed.  VT sessions now
default to the threaded input/KMS path with `--no-threads` as the diagnostic
fallback; headless and nested sessions stay single-threaded.  The plan's §3
real-hardware soak box remains open (no free seat/VT on this machine), and the
default-on decision was made by explicit user instruction before that hardware
walk; that deviation is recorded below.  `make check` and `./scripts/gate.sh`
still stop on the pre-existing non-threading gate failures reported in D350.
**Slice:** `rattoon/src/compositor.lisp`, `rattoon/src/config.lisp`,
`rattoon/src/session.lisp`, `rattoon/src/main.lisp`, `rattoon/config/init.lisp`,
`cl-compositor-framework/src/kms-thread.lisp`, `tests/unit/config.lisp`,
`tests/unit/rattoon.lisp`, `tests/unit/kms-thread.lisp`, `docs/threading.md`,
`docs/threading-plan.md`, `docs/architecture.md` §5, `docs/framework.md`,
`docs/memory-and-rendering.md` §11, `docs/protocol-layer.md` §7,
`docs/config-and-control.md`, `docs/testing.md`, `docs/roadmap.md`, `README.md`.

**Context.** Slices 0–3 landed the substrate, input worker, KMS worker, cursor
bypass, diagnostics, heartbeat stall guard, responsiveness test and hardware
gate.  Slice 4 is the rollout and closing slice: finish `docs/threading.md` into
the complete threading document, bring the other subsystem docs and README into
line with the threaded reality, turn the VT default on, and close the plan with
an honest account of what was verified on hardware and what was only headless.
The plan made default-on conditional on sections 0–3 being green on real
hardware; this machine has one live amdgpu session and no free seat/VT, so
`scripts/threading-gate.sh` skips 77 and the §3 soak could not be walked.  The
user was asked how to handle that gate and explicitly chose "Enable VT default
now", so the implementation and the recorded deviation go together.

**Decision.**

1. **VT sessions default to threaded.**  `session-default-threads-enabled-p`
   returns true for `:drm` and false otherwise.  A VT session opens its primary
   and extra VT outputs with the KMS worker unless `--no-threads` was passed,
   and starts `rattoon-input` threaded unless the configuration/flag asks for
   the single-threaded path.  Headless and nested sessions remain
   single-threaded.  `--threads` still works as an explicit spelling of the VT
   default; `--no-threads` is the documented diagnostic fallback and disables
   both workers at start.
2. **The session-mode default is separate from the current request.**  A new
   `compositor-threads-default-enabled-p` slot records the mode/flag default.
   `begin-configuration` resets `compositor-threads-enabled-p` to that default,
   so a reload whose file omits `SET-THREADS` returns to threaded on a VT and
   single-threaded on headless/nested; `(set-threads :enabled nil)` explicitly
   selects the single-threaded fallback and `(set-threads :enabled t)` requests
   threaded.  The command-line value remains the initial request and overrides a
   configuration file at startup.
3. **Disabling threading live falls the card back too.**  On a live VT session
   `sync-session-input-threading` swaps the input driver as before and, when the
   request is NIL, moves every live KMS card through `kms-card-fallback` with
   `:log-level :info` (so an intentional fallback is not logged as an error).
   `sync-session-kms-fallback-hooks` installs a card-level hook that calls
   `vt-output-kms-fallback` for every screen in the session whose
   `vt-output-kms-card` is that card, fixing the single-hook overwrite when a
   card drives several outputs.  The hook is refreshed on `sync-session-cursor-routes`
   and when a hotplugged screen is added.  A card that opened single-threaded
   (`--no-threads`, or after a live fallback) is not promoted live without
   reopening the descriptor; `(set-threads t)` after a fallback therefore takes
   effect for KMS at the next VT start, preserving D348 point 11 while the
   default-on path opens threaded for every normal VT start.
4. **Docs are the final record.**  `docs/threading.md` now carries the thread
   diagram, final ownership table, ordering guarantees, cursor authority rules,
   libseat broker, failure/fallback paths, diagnostics, scheduling policy,
   measured-latency baseline statement (counters only; no hardware numbers yet)
   and the slice 1–4 test/gate inventory.  `docs/architecture.md` §5,
   `docs/framework.md` (`cf.backend.drm`, `cf.backend.libinput`, `cf.backend.vt`,
   `cf.session`, cursor/plane sections), `docs/memory-and-rendering.md` §11,
   `docs/protocol-layer.md` §7, `docs/config-and-control.md`,
   `docs/testing.md`, `docs/roadmap.md` and `README.md` are updated to the
   threaded default, diagnostics and worker ownership.  `docs/threading-plan.md`
   is closed with every box ticked except the §3 real-VT soak, which stays open
   and is reported as not walked here.
5. **Deviation from the plan's default-on precondition.**  Sections 0–3 are
   green at the unit/seam level and on the recording backend, but the real
   hardware gate and soak were not green: `scripts/threading-gate.sh` exits 77
   (no allowed card with a connected connector; the live session owns the seat)
   and the §3 soak box is unchecked.  Per the user's explicit choice, the VT
   default was enabled anyway, with `--no-threads` and `(set-threads :enabled
   nil)` as escape hatches and the hardware walk left as the concrete follow-up
   in `docs/testing.md` §11.  The latency baseline is likewise the instrumented
   counter set, not a recorded hardware measurement.

**Consequences.**  Starting `rattoon` on a VT now runs `rattoon-input` and
`rattoon-kms-<card>` by default; a configuration without `SET-THREADS` keeps
that across reloads, and a configuration or `--no-threads` can fall back to the
single-threaded input and presenter live.  Headless and nested sessions and
their gates are unchanged.  The plan has no remaining code or documentation
boxes; the only open item is the physical VT gate/soak walk on hardware.

**Evidence.**  Targeted slice suites (`./scripts/run-tests.sh config rattoon
kms-thread thread`): **5 suites, 605 tests, 0 failed, 0 skipped — PASSED**,
including the new VT-default/reload tests in `wayland.test.config`, the
session-mode default helper assertions in `wayland.test.rattoon`, and the
two-screen live KMS fallback test in `wayland.test.kms-thread`.  Full suite:
**62 suites, 1,959 tests, 0 failed, 0 skipped — PASSED** (log
`/tmp/slice4-full.log`).  `./scripts/nested-gate.sh`: PASSED (nested stays
single-threaded).  `./scripts/check-loads.sh`: all six systems loaded and
`purity: no libwayland or libwlroots in the image`;
`./scripts/purity-check.sh`: `purity: ok`; `./scripts/rattoon.sh --check-config`:
`config: /home/edgar/.config/rattoon/init.lisp: loaded`.  `scripts/threading-gate.sh`:
exit **77** (skip, no allowed DRM card with a connected connector; cards:
card1).  As in D350, `make check` and `./scripts/gate.sh` are not green on this
machine because of pre-existing non-threading gate failures (seat capability
expectation includes touch, scene/tinywl/focus hit-test, vkcube dmabuf and the
gate script's own quoting bug); none of those paths are touched by this slice.
No new libraries are linked or loaded.
