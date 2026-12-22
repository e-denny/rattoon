# D269 — Pointer gestures: swipe, pinch and hold from touchpad to client

**Context.**  The next Phase 7 item was pointer gestures: a touchpad reports semantic
swipe, pinch and hold gestures through libinput, and applications ask for them over
`zwp_pointer_gestures_v1`.  The protocol XML was vendored but not compiled, libinput's
gesture event types were counted as ignored, and no compositor seam existed to deliver
them.

**Decision.**  Implement `pointer-gestures-unstable-v1` at version 3, the newest version
whose every request and event this server honours (version 2's manager `release` and
version 3's hold gesture included).

1. **Server state machine in `cl-wayland-server/src/pointer-gestures.lisp`.**  The manager
   makes one object per gesture kind (`zwp_pointer_gesture_swipe_v1`,
   `zwp_pointer_gesture_pinch_v1`, `zwp_pointer_gesture_hold_v1`) for a client's
   `wl_pointer`; a request naming anything else is `invalid_object`.  Each object records
   the serial of its begin so an end pairs with it and an update or end without a begin is
   dropped.  `send-pointer-gesture-begin`, `-update` and `-end` deliver events to the
   gesture objects of the client whose `wl_pointer` has pointer focus and return how many
   objects heard them; begin carries the focused surface, fingers, a fresh display serial
   and time, and update carries fixed-point deltas (pinch also an absolute scale and
   clockwise degrees).  A second begin on an object still in a gesture sends a cancelled
   end first.  `set-pointer-focus` cancels every gesture in flight with an end whose
   `cancelled` is 1, so a focus change cannot leave a client waiting for an end.
   Releasing the manager leaves its objects working, destroying the pointer makes them
   inert, and destroying an object stops its events.
2. **Framework decode and seam.**  `cf.backend.libinput` now decodes gesture event types
   800-807 (`LIBINPUT_EVENT_GESTURE_*`): time, finger count, swipe/pinch dx and dy, pinch
   scale and angle delta, and the end's cancelled flag, read only on the event variants
   that carry them.  `cf:inject-pointer-gesture` is the seam libinput's `compositor-sink`
   and a test or nested backend call; it accepts `:swipe`, `:pinch` or `:hold` and
   `:begin`, `:update` or `:end` (a hold has no update).  `make-headless-compositor`
   advertises `zwp_pointer_gestures_v1`.
3. **Tests and docs record the contract.**  `tests/unit/pointer-gestures.lisp` (16 tests)
   pins the global and version, the three objects and their manager/pointer links,
   wrong-object refusal, version-2 refusal of `get_hold_gesture`, manager release,
   begin/update/end fields for all three kinds, holderless update/end dropping, focus
   gating between clients and gesture kinds, focus-change cancellation, begin-on-active
   cancellation, and the inert/destroyable lifetimes.  `tests/unit/libinput.lisp` adds
   five tests for classification, the three gesture payload shapes and the library
   symbols.

**Consequences.**  Clients binding `zwp_pointer_gestures_v1` receive swipe, pinch and hold
gestures on the pointer that has focus, with the protocol's serial, time, surface and
finger count and the begin/end pairing.  `docs/framework.md`, `docs/roadmap.md` and
`PLAN.md` describe the module and the tests.  Known limits: the gesture deltas are
libinput's normalized device values passed through as fixed-point, not scaled into output
layout pixels; there are no rattoon compositor commands or bindings over gestures, so
gestures always go to the focused client; and no real touchpad hardware has been exercised
yet.

**Evidence.**  `wayland.test.pointer-gestures` (16 tests) and `wayland.test.libinput` (25
tests) pass as a 2-suite run of 41 tests, and the full suite reports 49 suites, 1485
tests, 0 failed, 0 skipped.
