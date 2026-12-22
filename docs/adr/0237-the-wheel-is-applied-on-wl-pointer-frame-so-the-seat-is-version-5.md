# D237 — The wheel is applied on wl_pointer.frame, so the seat is version 5

**What was wrong.**  The wheel did nothing over kitty.  It was not the compositor taking the
event: the live session's key table had no `ScrollDown` binding in force, `on-pointer-axis`
answers NIL for an unbound scroll, and a probe wrapped around the seat's input driver
recorded 39 real events -- `(:axis :vertical :value ±15.0d0 :source :scroll-wheel)` -- with
`kitty` as the pointer focus and no modifier down.  Injecting the same event through
`cf:inject-pointer-axis` also did not move the terminal; the frame difference that first
looked like a scroll was the injected command's own output being printed.  So the events
reached the client and the client ignored them.

The seat advertised `wl_seat` version 4.  Kitty's GLFW accumulates an axis into
`pointer_curr_axis_info` and raises its scroll event in `pointer_handle_frame`
(`glfw/wl_init.c`); `wl_pointer.frame` is a version-5 event, so at v4 libwayland never
delivers the handler's `frame` callback, the accumulated delta is never applied, and the
wheel is silent.  A v4 seat is not malformed -- the protocol says a client may get no
frames -- but a client that only applies a gesture on the frame is a client this server had
never actually served, and the mouse wheel is where that showed.

**The decision.**  Move the seat to version 5 and implement all of it, because the ceiling
rule is that the advertised version's every event and request is honoured.

1. **Frames.**  `send-pointer-motion`, `-button` and `-axis` end their group with
   `wl_pointer.frame`, and so do the enter and leave in `set-pointer-focus` and the enter a
   fresh pointer gets on `get_pointer`.  `SEND-EVENT`'s version gate skips the event on a v4
   resource, so an older client sees exactly the events it saw before -- the existing
   server tests that count motion/button/axis and bind v4 are unchanged.
2. **The axis group has the rest of v5.**  `axis_source` (wheel, finger or continuous),
   `axis_discrete` for a wheel -- one click is 15 degrees, so the count is `value / 15`
   rounded, and the event is omitted when that is zero: a high-resolution wheel's
   fraction of a click must not make a client prefer a discrete zero over the continuous
   value it was given -- and `axis_stop` when a finger or continuous event arrives with
   value zero, which is libinput's end-of-sequence rather than a scroll of nothing.  The
   wheel test is on both spellings the source travels under (`:WHEEL` in the protocol,
   `:SCROLL-WHEEL` from libinput), because a check for only the first sent a real wheel's
   axis with no discrete pair.  The source is the device's
   own: `cf.backend.libinput` passes its event kind through `cf:inject-pointer-axis`'s new
   `:source`, and the seat names it in the protocol's enum.  A caller that does not know
   says `:continuous`, which is what the nested backend says today: its parent's
   `axis_source` event is not decoded yet, and a scroll of the right size from the right
   direction does not need the label to work.
3. **`wl_seat.release`.**  The request is version 5, so it had never been reachable; it
   now destroys the binding.  The resource's destroy-function is `DESTROY-SEAT-RESOURCE`,
   which existed for this and had never been installed, so a released seat also leaves the
   seat's binding list instead of being skipped-over forever.

**What this supersedes.**  D27's version-4 ceiling and the roadmap item "`wl_pointer.frame`
and `wl_seat.release` (a version bump, not a rewrite)", which it turned out to be.  The
protocol-layer table's `wl_pointer.frame` row -- "one frame per input event batch, always
last" -- was a statement of intent until now; it is a fact.  High-resolution scroll
(`axis_value120`, v8) and the `repeated` key state (v10) are still unimplemented and the
ceiling stays below them.

**Evidence.**  Two new tests in `wayland.test.server`: a v5 pointer hears enter followed by
its frame, motion followed by its frame, and a wheel as `axis_source(wheel)`, `axis(15)`,
`axis_discrete(1)`, `frame`; a finger event with value zero is `axis_source(finger)`,
`axis_stop`, `frame`; and releasing the seat destroys the resource and clears the binding.
The v4 tests still pass with the same event counts, which is the compatibility claim.

The end-to-end check is the real client, because the failure was the real client's: a
headless session on the GPU renderer, `kitty sh -c "seq 1 300; sleep 60"` mapped, the pointer
moved onto it, and one wheel notch injected at `:source :scroll-wheel`.  The frame before
showed lines 272--300; the frame after showed 267--296.  Kitty had accumulated the axis and
applied it on the frame -- the thing it could not do at v4.  Suite: 43 suites / 1301 tests
green.
