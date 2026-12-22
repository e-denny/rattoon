# D271 — Tablets: tablet-v2, the framework tablet seam and libinput decode

**Context.**  The next Phase 7 item was tablets: `tablet-v2` describes physical
tablets, tools in the user's hand, and pads with groups of buttons, rings, strips
and dials.  The protocol XML was vendored but not compiled, there was no server
state machine for any of its nine interfaces, the framework had no way to inject
a virtual tablet or to turn libinput's tablet tool/pad events into protocol
events, and `cursor-shape-v1`'s tablet-tool half was explicitly refused because no
tablet object could exist.  While adding the device capabilities it also turned
out libinput's `LIBINPUT_DEVICE_CAP_GESTURE` was decoded as 3 (which is actually
`TABLET_TOOL`, not gesture) instead of 5.

**Decision.**  Implement `tablet-v2` at version 2 across the server, framework
and libinput backend, and serve cursor-shape devices for tablet tools.

1. **Server state machine in `cl-wayland-server/src/tablet.lisp`.**  The manager,
   `zwp_tablet_manager_v2`, creates one `zwp_tablet_seat_v2` per client per
   `wl_seat`, validating the seat belongs to the same connection.  Physical
   device records live on the seat (`tablet-device`, `tablet-tool-device`,
   `tablet-pad-device`) so a client that asks for a tablet seat after a device
   appeared receives the same `tablet_added`, `tool_added` and `pad_added`
   announcements as one already listening.  `announce-tablet-to-seat` sends the
   static description in order -- name, id, path(s), bustype at version 2, done
   -- and `announce-tablet-tool-to-seat` sends type, hardware serial and Wacom
   hardware id split hi/lo, one capability event per capability, done.  A pad's
   description creates one `zwp_tablet_pad_group_v2` per group, sends the
   little-endian u32 buttons array, allocates ring/strip objects (and dial
   objects at version 2), sends `modes` when more than one, group done, then pad
   path/buttons/done.  `send-tablet-tool-proximity-in` sends a fresh serial,
   updates proximity state and emits `proximity_out` first for a different
   surface/client; `send-tablet-tool-proximity-out`, `-motion`, `-pressure`,
   `-distance`, `-tilt`, `-rotation`, `-slider`, `-wheel`, `-down`, `-up`,
   `-button` and `-frame` deliver only to live tool resources with a proximity
   surface (and repeat the down/up/button fresh serial).  `zwp_tablet_tool_v2.set_cursor`
   requires the current proximity serial, takes the table tool cursor surface
   role (refusing a surface with another role with the protocol's `role` error),
   and records the hotspot; a named cursor shape replaces the surface and releases
   its role.  Pad focus is entered with `send-tablet-pad-enter` (which also sends
   `mode_switch` for each group and returns the focus serial), left with
   `send-tablet-pad-leave`, and `send-tablet-pad-button`, `-ring`, `-ring-stop`,
   `-strip`, `-strip-stop`, `-dial` and `-mode-switch` deliver only to focused
   pads.  `zwp-tablet-pad-v2.set-feedback` and the ring/strip/dial variants record
   feedback only when the serial matches the group's latest `mode_switch`.
   Removing a device sends `removed` (after `proximity_out` for a tool in
   proximity and `leave` for a focused pad) while leaving the client's objects
   destroyable; destroying the manager or the tablet seat leaves the objects below
   them working, and destroying a surface clears proximity/focus links before its
   id is recycled.
2. **Tablet cursor shapes in `cl-wayland-server/src/cursor-shape.lisp`.**  The
   `get_tablet_tool_v2` request now creates a cursor-shape device for a
   `zwp_tablet_tool_v2` from the same connection (refusing any other object), and
   `set_shape` on a tool device gates on the tool's proximity serial and surface
   rather than the pointer's enter serial.  A tool's `set_cursor` and named shape
   replace each other, and `tablet-tool-cursor-shape-changed` is the hook.
3. **Framework seam in `cl-compositor-framework/src/tablet.lisp`.**  The headless
   compositor advertises `zwp_tablet_manager_v2` and keeps the libinput device
   and tool maps; `cf:inject-tablet-add`, `-remove`, `-tool-add`, `-tool-remove`,
   `-pad-add`, `-pad-remove`, `-tool-proximity-in`/`-out`, `-motion`, `-pressure`,
   `-distance`, `-tilt`, `-rotation`, `-slider`, `-wheel`, `-down`, `-up`,
   `-button`, `-frame`, `-pad-enter`/`-leave`/`-button`/`-ring`/`-ring-stop`/
   `-strip`/`-strip-stop`/`-dial`/`-mode-switch` are the virtual injection calls.
   `cf:handle-tablet-input` is the sink path: libinput device-added/removed
   creates and removes tablet and pad records (pad groups read from libinput's
   mode groups), a tool's first event creates and announces its tool record, and
   tool/pad events are translated and routed to the current pointer-focused
   surface (falling back to keyboard focus).  Normalized double axes are scaled
   to the protocol's integer ranges and ring/strip positions to 0..65535.
4. **libinput decode in `cl-compositor-framework/src/libinput.lisp`.**  Event
   types 600-603 (tool axis, proximity, tip, button) and 700-704 (pad button,
   ring, strip, key, dial) are classified and decoded into `raw-event` fields,
   including changed-axis tracking so unchanged axes are not sent as zero.  Tool
   events copy out the tool's static type, serial, tool id, uniqueness and
   capability flags; pad device info gains buttons/rings/strips/dials and the
   mode-group partition, and `device-info` gains `:bustype` and the
   `:tablet-tool`/`:tablet-pad` capability flags.  The capability enum is
   corrected to libinput's ABI: `TABLET_TOOL` is 3, `TABLET_PAD` is 4 and
   `GESTURE` is 5 (the old constant treated 3 as gesture, which both mislabelled
   tablets as touchpads and would have missed a real touchpad's gesture bit).
   The driver counts tablet tool and pad events separately, and the compositor
   sink routes `:device-added`, `:device-removed`, `:tablet-tool` and
   `:tablet-pad` to `cf:handle-tablet-input`.
5. **Tests and docs record the contract.**  `tests/unit/tablet.lisp` (23 tests)
   pins the global and manager validation, existing-device announcement to a late
   client, version-1 gating of bustype and dial, the tool description burst,
   proximity gating and multi-client move, every tool axis/tip/button event,
   surface destruction clearing proximity, tool cursor role/serial and role
   refusal, cursor-shape device creation and serial gating, pad description
   (groups, rings, strips, dials, modes), pad focus/events, mode-serial feedback,
   device removal/manager/seat lifetimes, the libinput event/caps/payload decode
   and every CFFI tablet symbol.  `tests/unit/cursor-shape.lisp`'s refusal test
   now asserts the wrong-object error for `get_tablet_tool_v2`.

**Consequences.**  A client binding `zwp_tablet_manager_v2` can create a tablet
seat, learn about tablets, tools and pads, receive tool proximity/axis/tip/button
events gated by proximity, set a tool cursor surface or named cursor shape, focus
a pad and receive its button/ring/strip/dial events, and use pad feedback with
the protocol's mode serial.  The headless compositor advertises the manager and
accepts virtual tablet devices and events; libinput's tablet events decode into
the same seam.  Known limits: no real tablet hardware has been exercised and no
toolkit tablet client has been tested; the framework routes tool proximity to
the pointer- or keyboard-focused surface rather than hit-testing a tool position
against surfaces, so there is no tablet-to-output coordinate mapping or compositor
grab policy, and a standalone pad focuses lazily on that same surface when the
seat has no attached tablet; libinput's pad-key events have no tablet-v2 event
and are dropped at the sink; a totem tool has no protocol type and is announced
as `:pen`; the framework does not draw tablet tool cursor surfaces or shapes yet;
mode changes are sent from libinput events but no compositor binding switches pad
modes.

**Evidence.**  `wayland.test.tablet` (23 tests) passes; the targeted `tablet
libinput cursor-shape` run reports 3 suites, 60 tests, 0 failed, 0 skipped; the
full suite reports 52 suites, 1541 tests, 0 failed, 0 skipped.  `./scripts/purity-check.sh`
reports `purity: ok`.
