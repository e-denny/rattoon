# D331 — Window-rule `:touchpad-scroll-factor` multiplies touchpad scroll for a window

**Date:** 2026-12-29
**Status:** accepted; headless and unit checks only, no hardware or VT gate.
**Slice:** Phase 4.4 of the Umbriel configuration plan
(`cl-compositor-framework/src/compositor.lisp`,
`cl-compositor-framework/src/package.lisp`, `rattoon/src/config-support.lisp`,
`rattoon/src/compositor.lisp`, `rattoon/config/init.lisp`,
`tests/unit/config.lisp`, `tests/unit/rattoon.lisp`, `docs/`)

**Context.** Umbriel's Phase 4.4 behaviour table includes
`touchpad_scroll_factor`, a per-window multiplier (0.1 to 10.0) on touchpad
scroll speed; mouse wheels are unaffected.  Rattoon has no session-level
`input.touchpad.scroll_factor` setter yet (Phase 5.2), so the window rule's factor
is the whole multiplier for now and can later compose with a session factor.  The
framework delivers `wl_pointer.axis` values to the pointer-focused client, and the
source (`wheel`, `finger`, `continuous`, with libinput's `:scroll-wheel` /
`:scroll-finger` / `:scroll-continuous` spellings) is already in the event.

**Decision.**

1. **`:touchpad-scroll-factor` is a top-level window-rule number.**  It joins
   `+window-rule-placement-keys+`; `ADD-WINDOW-RULE` accepts a real from 0.1 to 10
   inclusive, stores it as a double-float and refuses other values or `NIL` with a
   message naming the key.  An omitted key means one, preserving the device amount
   (D331).
2. **The framework gains a per-surface factor generic.**
   `cf:window-surface-touchpad-scroll-factor` returns the multiplier for the
   pointer-focused surface and defaults to `1.0d0`.  `cf:inject-pointer-axis`
   asks it only when the event is delivered to a client from a touchpad source
   (`:finger` or `:scroll-finger`) and the compositor did not consume the event
   through `ON-POINTER-AXIS`; the multiplier is applied to the signed value on
   both axes, and a zero finger end remains an `axis_stop`.  Wheel and continuous
   sources are not scaled, and a locked session's direct delivery is unchanged.
   The policy is asked per event, so a selector change or reload affects the next
   touchpad scroll.
3. **Rattoon resolves the rule live through the window chain.**
   `cf:window-surface-touchpad-scroll-factor` on `rattoon-compositor` finds the
   first matching rule for the window behind the surface, resolving popups and
   subsurfaces through `rule-window-for-surface`.  A window with no matching rule
   or no key answers one; the rule applies while the window is the pointer-focused
   surface, not by keyboard focus.
4. **No session touchpad setter is added here.**  The framework/libinput
   `scroll_factor` property remains Phase 5.2 work; this slice does not invent a
   session setting, and a future setter can multiply the same delivered value.

**Consequences.**  A configuration can speed up document scrolling over a matching
window (`:touchpad-scroll-factor 2`) or slow it down (`0.5`) without changing mouse
wheels, other windows or the session's pointer settings.  A popup inherits its
toplevel's factor, and a reload without the rule restores factor one.  libinput
touchpads report `:scroll-finger` and so take the multiplier; the nested backend's
axis injection defaults to `:continuous` and therefore does not.  The remaining
Phase 4.4 key `:hdr` stays refused until rattoon has an HDR output policy/colour
subsystem.

**Evidence.**  `wayland.test.config` adds
`window-rule-touchpad-scroll-factor-validates` (2.0 and the 0.1 bound stored,
omitted key absent, 0.05/10.5/nil refused with the key named).  `wayland.test.rattoon`
adds `window-rule-touchpad-scroll-factor-multiplies-touchpad-axis` (the policy
answers 2.0 for the matching window, 1.0 for another and the matching value for a
popup; a finger scroll of 30 reaches the client as 60, horizontal -20 as -40, a
wheel of 15 and a continuous scroll of 30 are unchanged, another window keeps 30,
and a reload without the rule restores 30).  Targeted suites `config rattoon`
report 2 suites, 497 tests, 0 failed, 0 skipped; the full suite reports 59 suites,
1833 tests, 0 failed, 0 skipped.  `./scripts/check-loads.sh` loads
all six systems and reports `purity: no libwayland or libwlroots in the image`;
`./scripts/purity-check.sh` reports `purity: ok`;
`./scripts/rattoon.sh --check-config` reports `loaded` for both
`rattoon/config/init.lisp` and the user's `~/.config/rattoon/init.lisp`;
`git diff --check` is clean.  No live VT/DRM/nested/hardware session was run; the
axis test uses the recording pointer fixture.
