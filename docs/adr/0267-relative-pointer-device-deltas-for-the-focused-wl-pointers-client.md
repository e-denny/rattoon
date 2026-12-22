# D267 — Relative pointer: device deltas for the focused wl_pointer's client

**Date:** 2026-12-19
**Status:** accepted and tested: 48 suites, 1462 tests, 0 failed. Not yet exercised with a
real relative-motion client.
**Slice:** phase 7, relative pointer (`relative-pointer-unstable-v1`)

**Context.**  `relative-pointer-unstable-v1.xml` was vendored next to
pointer-constraints but not compiled.  A locked pointer emits no `wl_pointer.motion`, and
a client capturing or tracking raw motion has no way to hear the device's deltas; the
server's motion seam only knew absolute surface-local positions, and libinput did not
wrap `libinput_event_pointer_get_dx_unaccelerated`/`_dy_unaccelerated`.

**The decision.**
1. **The protocol state machine and the send seam live in the server.**
   `cl-wayland-protocols` compiles `relative-pointer-unstable-v1`.  A new
   `cl-wayland-server/src/relative-pointer.lisp` implements
   `zwp_relative_pointer_manager_v1` version 1 and `zwp_relative_pointer_v1`:
   `get_relative_pointer` validates that it was handed a wl_pointer of the same
   connection, each pointer keeps the list of objects made for it, destroying an object
   or manager follows the same inert-or-survives rules as the other protocol objects, and
   `send-relative-motion` is the seam a backend or compositor calls with the accelerated
   and unaccelerated deltas.  An event goes only to relative pointers whose own pointer
   has the seat's pointer focus, with a 64-bit microsecond monotonic timestamp split into
   `utime_hi`/`utime_lo`; `relative_motion` is the one event.
2. **The framework computes and passes the device's own deltas.**
   `cl-compositor-framework/src/libinput.lisp` wraps
   `libinput_event_pointer_get_dx_unaccelerated`/`_dy_unaccelerated`, carries them on the
   raw event and in the sink's `:motion` payload beside `:dx`/`:dy`.
   `cf:inject-pointer-motion` takes optional `:dx`, `:dy`, `:dx-unaccel` and `:dy-unaccel`:
   a backend with real deltas passes them, and an absolute injector (a test, a nested
   session's parent motion) gets the difference from the last device position, with the
   unaccelerated pair equal to it.  The deltas are sent to `srv:send-relative-motion`
   after the focus change with the values the device reported, before any screen-edge or
   constraint clamp, so a confined or locked pointer still reports the unclipped motion;
   an active lock freezes the cursor node but still sends relative motion.
3. **Tests and docs record the contract.**  `tests/unit/pointer-constraints.lisp` includes
   eight relative-pointer tests (the manager and object, wrong-object refusal, the event's
   timestamp and deltas including a fractional fixed value, focus gating, one client's
   relative pointer not hearing another's motion, and destruction of the object, pointer
   and manager) and two framework tests for the unclipped deltas under a lock and a
   confinement; `tests/unit/libinput.lisp` adds one test that a raw motion event carries
   its unaccelerated pair to the sink.

**Consequences.**  A client binding `zwp_relative_pointer_manager_v1` hears
`relative_motion` whenever its wl_pointer has focus, including while the pointer is
locked, with the device's accelerated and unaccelerated deltas and a microsecond
timestamp; other clients hear nothing.  `docs/framework.md`, `docs/roadmap.md` and
`PLAN.md` describe the behaviour.  Known limits: for a nested session or injected motion
the unaccelerated pair equals the delta (there is no acceleration stage to undo); no
relative motion is emitted while a compositor grab or a data drag owns the pointer,
because wl_pointer has no focus there; and the protocol's other half, an EGL-native
motion path or input-capture protocol, is a separate phase 7 item.

**Evidence.**  `wayland.test.pointer-constraints` adds eight relative-pointer tests and
two framework tests, `wayland.test.libinput` adds one; the full suite reports 48 suites,
1462 tests, 0 failed, 0 skipped.  `./scripts/purity-check.sh` reports `purity: ok` and
`./scripts/check-loads.sh` prints `loaded rattoon` with
`purity: no libwayland or libwlroots in the image`.
