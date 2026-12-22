# D281 — Touch input: per-point wl_touch focus, synthetic injection and libinput touch decode

**Context.** `wl_seat.get_touch` created an inert object, no compositor advertised the touch
capability, the framework had no way to inject or route a touch point, and `libinput.lisp` did
not decode touch events 500–504.  The Phase 4 checklist's "touch and switch decoding" item and
the Phase 6/7 `wl_touch` row both noted the gap.  There is no touch device on this machine, but
the user asked for `wl_touch` now and will test it later on another device.

**Decision.** Implement `wl_touch` end to end without requiring hardware.

1. **Server seat state machine** (`cl-wayland-server/src/seat.lisp`, `objects.lisp`,
   `events.lisp`, `surface-teardown.lisp`): a `touch-point` record lives on the seat and on the
   surface its down event named, giving each active id an implicit grab of that surface's
   client.  `srv:send-touch-down`/`-motion`/`-up`/`-frame`/`-cancel` and
   `srv:seat-touch-point`/`seat-touch-points`/`seat-touch-for-client` are the seam.  Down/up
   issue fresh display serials; down carries the surface and point id, motion/up route to the
   grabbed client's live `wl_touch` objects only, and an active id cannot be reused until up or
   cancel.  Each `wl_touch` object records whether it owes a `wl_touch.frame` so a batch
   touching two clients gives each one frame; cancel clears that flag and removes every point
   of the client (no frame follows).  Destroying a surface cancels and forgets its points;
   destroying the client's last touch object drops its points without an event.  The missing
   `wl_touch.frame` event method was added and exported; `get_touch` still refuses a seat
   without the capability.
2. **Framework seam** (`cl-compositor-framework/src/touch.lisp`): the headless seat now
   advertises `pointer|keyboard|touch`, so clients can obtain a `wl_touch` object on a machine
   with no device and tests can inject.  `cf:inject-touch-down` hit-tests layout coordinates
   through the scene (the lock surface while locked) and sends surface-local coordinates;
   motion/up are converted through the grabbed surface's scene transform so they keep going
   to the same surface even outside its bounds; the pointer focus and cursor node are not
   touched.  `cf:inject-touch-frame`/`-cancel` and `cf:handle-touch-input` complete the seam.
3. **Libinput decode** (`cl-compositor-framework/src/libinput.lisp`): event types 500–504 map
   to `:touch-down`/`:touch-up`/`:touch-motion`/`:touch-cancel`/`:touch-frame`; the seat slot is
   the point id (falling back to the device slot when absent), time and transformed x/y are
   copied into `raw-event` (new `touch-id`), the driver counts touch events, and the compositor
   sink routes them to `cf:handle-touch-input`.

**Consequences.** A client binding a touch-capable seat can create `wl_touch`, receive ordered
down/motion/up/frame events with surface-local coordinates and per-point implicit grabs,
receive cancel on surface destruction or explicit cancellation, and hear independent frames
when a multi-touch batch spans clients.  Tests can inject the same path headless through
`cf:inject-touch-*`, and a real touch device's libinput events reach it through
`cf:handle-touch-input`.  Known limits: no real touch hardware or touch toolkit client has
been exercised; the nested backend does not forward a parent's touch stream; there is no
touch-to-output mapping policy beyond the scene hit test and no palm rejection or cross-surface
hand-off; and switch events (libinput type 900) remain undecoded.

**Evidence.** New suite `wayland.test.touch` (9 tests) pins touch capability and `get_touch`
refusal, down/motion/up/frame order and payloads, cancel and surface destruction, per-client
implicit grabs on two connections, the framework hit test and out-of-bounds motion, libinput
payload delivery and every touch CFFI symbol.  `wayland.test.libinput` now classifies touch
types 500–504 instead of calling type 500 ignored.  The full suite reports 57 suites, 1,615
tests, 0 failed, 0 skipped; `./scripts/purity-check.sh` reports `purity: ok`.
