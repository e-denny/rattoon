# D334 — Pointer device settings, touch/tablet mapping and per-device overrides

**Date:** 2026-12-29
**Status:** accepted; unit and headless checks only, no hardware device was exercised.
**Slice:** Phase 5.2 of the Umbriel configuration plan
(`cl-compositor-framework/src/libinput.lisp`,
`cl-compositor-framework/src/device-map.lisp`,
`cl-compositor-framework/src/touch.lisp`,
`cl-compositor-framework/src/tablet.lisp`,
`cl-compositor-framework/src/package.lisp`,
`cl-compositor-framework/cl-compositor-framework.asd`,
`rattoon/src/pointer.lisp`, `rattoon/config/init.lisp`,
`tests/unit/libinput.lisp`, `tests/unit/config.lisp`,
`tests/unit/rattoon.lisp`, `docs/`)

**Context.** Rattoon's `SET-POINTER` named only the shared legacy keys
`:accel-speed`, `:accel-profile` and `:natural-scroll`, which libinput applied to every
pointer device whose capabilities allowed them.  Umbriel's `[input.touchpad]`,
`[input.mouse]`, `[input.tablet]` and `[input.touch]` sections carry the rest of
libinput's device vocabulary -- tap, tap-and-drag, drag-lock, left-handed, scroll
methods and factors, click methods, scroll buttons, disable-while-typing,
disable-on-external-mouse, send-events enablement, calibration matrices and custom
acceleration curves -- and allow flat `[[input.device]]` overrides keyed by the device's
exact libinput name.  The framework had libinput bindings for only acceleration and
natural scrolling, had no coordinate policy for tablets or touchscreens, and did not
pass a device's identity with pointer events, so it could neither scale a device's own
scrolling nor resolve a per-device setting.

**Decision.**

1. **`SET-POINTER` owns device-type sections and per-device overrides.**  The flat
   acceleration keys remain the shared pointer-wide defaults; `:TOUCHPAD`, `:MOUSE`,
   `:TABLET` and `:TOUCH` each take a plist named by that device type, and `:DEVICES`
   takes a list of flat override plists with a required non-empty `:NAME` string.
   Shared keys apply only to pointer devices, then the matching type section, then the
   override whose `:NAME` matches libinput's device name exactly (case included).  Two
   override entries for one name are refused, and unknown keys and invalid values are
   refused by name.  `:SENSITIVITY` is accepted as an alias of `:ACCEL-SPEED`; a custom
   acceleration curve is `(:CUSTOM STEP P0 P1 ...)` or the string
   `"custom STEP P0 P1 ..."`; `:SCROLL-FACTOR` is 0.1..10 or a `:HORIZONTAL`/`:VERTICAL`
   plist; `:SCROLL-BUTTON` accepts rattoon keywords and Umbriel's `"MouseLeft"` strings.
   A later `SET-POINTER` leaves keys it omits alone; `BEGIN-CONFIGURATION` resets every
   pointer setting before a reload.
2. **The libinput backend applies the expanded property set per device.**  `cf.backend.libinput`
   gains the CFFI bindings for send-events mode, tap drag/drag-lock/button-map, click
   methods, scroll methods/button/lock, left-handed, disable-while-typing and
   calibration, plus libinput's custom acceleration configuration object
   (`libinput_config_accel_create`/`set_points`/`apply`/`destroy`).  `effective-device-settings`
   merges the layers, `device-pointer-caps` asks the device what it accepts, and a
   setting the device cannot take is skipped rather than reported.  Disabling a device
   and disabling it while an external mouse is attached combine into one send-events
   mode; naming a scroll button selects on-button-down scrolling unless the file named a
   scroll method.  Taps stay enabled by default for a device that supports them, so an
   omitted `:tap` preserves the previous behaviour.
3. **A device's scroll factor scales its own axis events.**  Decoded axis events now
   carry the libinput device description, and `apply-raw-event` resolves that device's
   effective `:scroll-factor` and multiplies the value before the sink sees it.  A
   window rule's `:touchpad-scroll-factor` (D331) still multiplies touchpad axes above
   that in the framework, so the device factor and the per-window factor compose.
   Device descriptions travel with touch events too, and a cached description from
   `DEVICE_ADDED` is preferred over querying libinput for every event.
4. **Touch and tablet mapping live in a new `device-map.lisp`.**  The effective
   `:ENABLED NIL` drops a device's touch or tablet/pad events.  A touch device's
   `:MAP-TO-OUTPUT` name projects its driver-space point from the primary output's
   rectangle into the named output's layout rectangle before the scene hit test.  A
   tablet resolves its target in Umbriel's precedence order -- focused window, then
   focused output, then `:MAP-TO-OUTPUT` -- projects the point into that rectangle and
   converts the layout point into the proximity surface's own coordinates when the
   target is a surface.  A named output that does not exist leaves the coordinates
   unchanged rather than dropping the event, and an unmapped tablet keeps its previous
   surface-local passthrough.
5. **Per-device keyboard layouts are not part of this slice.**  The seat compiles one
   keymap for all keyboards (D333), so a `:DEVICES` rule carries pointer, tablet and
   touch keys plus the universal `:ENABLED`; `:GESTURES` remains type-wide.  A device
   override that names a keyboard can still disable it through `:ENABLED`, but layout,
   variant, model and repeat keys in a device rule are refused as unknown rather than
   pretending a per-device keymap exists.

**Consequences.**  A configuration can describe a touchpad, mouse, tablet and
touchscreen in their own sections and override one exact device without repeating the
section; the settings reach devices already open and ones plugged in later, and survive
hotplug until a reload resets them.  Libinput's property setters are now bound and
tested for symbol resolution, while the code has no hardware device on which to verify
the physical effects: tap, click, scroll and calibration changes are unexercised on real
hardware.  Device scroll factors compose with the window's touchpad factor, and a
disabled device drops touch/tablet events as well as its pointer events.  Tablet and
touch mapping project into a named output or the focused window, with a touch-to-output
policy replacing the previous "no mapping beyond the scene hit test" limit.  The
set-pointer section remains a plist, not a schema; unknown keys are refused rather than
silently ignored.

**Evidence.**  `wayland.test.libinput` adds
`effective-settings-layer-shared-type-and-device-overrides`,
`scroll-button-and-custom-profile-spellings-normalise`,
`new-device-settings-calls-resolve-in-the-library`,
`a-devices-scroll-factor-scales-its-axis-events` and
`a-disabled-device-setting-is-recognised`.  `wayland.test.config` adds
`set-pointer-accepts-device-sections-and-normalises-them`,
`set-pointer-keeps-absent-keys-on-a-later-call`,
`set-pointer-refuses-unknown-and-invalid-device-options` and
`reload-clears-hot-corners-and-pointer-gestures` (the pointer half).
`wayland.test.rattoon` adds
`device-mapping-projects-touch-and-tablet-coordinates`.  Targeted suites `libinput config rattoon touch tablet
pointer-gestures` report 6 suites, 589 tests, 0 failed, 0 skipped.  The full suite reports 59 suites, 1855 tests, 0 failed, 0 skipped.
`./scripts/check-loads.sh` loads all six systems and reports `purity: no libwayland or
libwlroots in the image`; `./scripts/purity-check.sh` reports `purity: ok`;
`./scripts/rattoon.sh --check-config` reports `loaded` for both
`rattoon/config/init.lisp` and the user's `~/.config/rattoon/init.lisp`; `git diff
--check` is clean.  No real device or VT session was exercised.
