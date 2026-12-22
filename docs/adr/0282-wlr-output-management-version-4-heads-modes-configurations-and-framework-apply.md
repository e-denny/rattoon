# D282 — wlr-output-management version 4: heads, modes, configurations and framework apply

**Context.** The Phase 6 `wlr-output-management` row had only its XML vendored under
`protocols/wlr-protocols/unstable/`.  A display configuration tool needs a manager that
enumerates outputs including disabled ones, advertises each output's name, description, modes,
enabled state, current mode, position, transform, scale and adaptive sync, and accepts a
serial-checked configuration that can be tested or applied.  The framework already had output
size/scale/adaptive-sync setters and rattoon's output model, but no protocol state machine or
head/apply seam.  The user asked for basic `wlr-output-management`.

**Decision.** Compile the vendored XML and implement version 4 across the server and framework.

1. **Protocol metadata**: `cl-wayland-protocols` now generates
   `wlr-output-management-unstable-v1` (five interfaces); `objects.lisp` gains the manager,
   head, mode, configuration and configuration-head resource classes, and `events.lisp` sends
   their events.
2. **Server state machine** (`cl-wayland-server/src/output-management.lisp`): the manager
   registers on the display, announces every head and its mode objects (server-chosen ids)
   followed by `done` with a serial, and on every output notification diffs each head's
   dynamic state and mode list so only changed properties go out and a fresh serial is sent.
   A server-allocated head tracks its output key, its mode objects and last sent state; a
   finished head/mode stays destroyable and inert.  Configurations record one entry per head
   (`enable_head` creates a configuration head, `disable_head` a disabled marker), refuse
   duplicates (`already_configured_head`), repeated properties (`already_set`), invalid custom
   modes/transforms/scales/adaptive-sync states, foreign modes (`invalid_mode`), omitted heads
   (`unconfigured_head`), reuse after apply/test (`already_used`) and invalid object types.
   Apply/test compare the configuration serial with the manager's current serial, answering
   `cancelled` when outputs changed in between.  The compositor answers three generics:
   `output-management-heads`, `output-management-head-info` and `output-management-apply`
   (default: no heads, no info, refuse).  `notify-output-management-changed` is the hook and
   is suppressed around apply so `succeeded` precedes the head events; `configured` state is
   transferred atomically through the compositor's validation.
3. **Framework answer** (`cl-compositor-framework/src/output-management.lisp` and
   `headless.lisp`): `make-headless-compositor` advertises the manager global.  `headless-output`
   gains enabled, transform, refresh and physical-size slots; its head info derives one mode
   from layout size times scale and the recorded refresh, omits `physical_size` when zero and
   sends optional make/model/serial only if present.  Apply validates all changes first,
   converts a requested mode back to layout coordinates at the requested scale, writes scale,
   mode, refresh, position, transform, adaptive sync and enabled state, and calls
   `update-output-events` for position/transform/enable changes.  Disabled outputs skip
   rendering; `output-at` prefers enabled outputs; `send-output-events` carries the output
   transform in `wl_output.geometry`; output creation, removal, resize, scale and adaptive
   sync notify managers.

**Consequences.** A raw client (or a tool speaking `zwlr_output_manager_v1`) binding the
headless compositor sees its outputs and modes, can test a configuration without changing
anything, can apply custom modes, scale, position, transform, adaptive sync and
enable/disable with the protocol's atomic `done` updates, and receives cancelled for stale
serial state and the protocol's errors for malformed requests.  Rattoon and tinywl inherit
the global through the headless compositor.  Known basic limits: transform is recorded and
reported but does not rotate rendered pixels; each head advertises only its derived current
mode rather than a DRM connector's full mode list; physical size and make/model/serial are
optional and unset for virtual outputs; disabling a head only skips rendering (it does not
remove its `wl_output` or migrate windows); a requested mode's refresh is metadata only; the
VT path does not reprogram a connector from this apply seam; make/model/serial are not read
from hardware; and no external display configuration tool or real output hardware was
exercised.

**Evidence.** New suite `wayland.test.output-management` (13 tests) pins the version-4
global, initial head/mode/done events and properties, custom mode/scale/position/transform/
adaptive-sync apply (both wire and framework output state), test without mutation,
disable/enable with state replay and skipped rendering, stale-serial cancellation, hotplug
head/mode finish, and the protocol errors for duplicate/unconfigured/already-used
configurations, duplicate properties, invalid custom mode/transform/scale/adaptive-sync, and
a mode object belonging to another head.  The full suite reports 57 suites, 1,615 tests,
0 failed, 0 skipped; `./scripts/purity-check.sh` reports `purity: ok`.
