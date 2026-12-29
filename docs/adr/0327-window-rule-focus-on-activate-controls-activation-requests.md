# D327 — Window-rule `:focus-on-activate` controls activation requests

**Date:** 2026-12-29
**Status:** accepted; headless and unit checks only, no hardware or VT gate.
**Slice:** Phase 4.4 of the Umbriel configuration plan
(`cl-compositor-framework/src/compositor.lisp`,
`cl-compositor-framework/src/package.lisp`, `rattoon/src/config-support.lisp`,
`rattoon/src/compositor.lisp`, `rattoon/config/init.lisp`,
`tests/unit/activation-toplevels.lisp`, `tests/unit/config.lisp`,
`tests/unit/rattoon.lisp`, `docs/`)

**Context.** D323, D325 and D326 gave window rules their first three Phase 4.4
behaviour keys.  The next remaining key, `:focus-on-activate`, already had an
activation path to build on: `xdg_activation_v1` token redemption and a
taskbar's `wlr-foreign-toplevel` activate both reach `show-and-focus-surface`,
which shows the window's group, raises it with its popups and gives it the
keyboard.  What was missing was the compositor's own per-window policy: an
application's activation request -- a picture-in-picture window, a background
app asking for attention -- should be able to leave the keyboard where it is,
without making the taskbar's `activate` decorative.

**Decision.**

1. **`:focus-on-activate` is a top-level window-rule key.**  `ADD-WINDOW-RULE`
   accepts a boolean `:focus-on-activate` in the same vocabulary as
   `:block-capture`, `:allow-shortcuts-inhibit` and `:confine-pointer`; it joins
   `+window-rule-placement-keys+` so it is not treated as a layout option, and
   both `t` and an explicit `nil` are stored as booleans.  The rule is resolved
   live through `MATCHING-RULE`, so focus-dependent selectors and a configuration
   reload change the next activation request (D319, D323, D325, D326).
2. **The framework gains an activation-policy generic.**
   `cf:window-surface-focus-on-activate-p` takes the compositor and the surface
   a redeemed `xdg_activation_v1` token names and answers whether that request
   may focus and reveal it.  The default answers true, preserving an ordinary
   compositor's activation behaviour.  `srv:activation-requested` consults the
   policy before `show-and-focus-surface`; a false answer leaves the window
   where it is and its group hidden.  A taskbar's
   `foreign-toplevel-activate-requested` is a direct user command and bypasses
   the policy, so a bar's window list stays a working way back to the window.
3. **Rattoon's method resolves the rule for toplevels.**
   `cf:window-surface-focus-on-activate-p` on `rattoon-compositor` returns NIL
   only when the first matching rule sets `:focus-on-activate nil`; a window
   with no matching rule, a rule that omits the key or sets it true, and a
   non-toplevel surface keep the default true.  The activation token itself is
   unchanged: the server spends it before the policy sees the request, so a
   refused request is not replayable and no client state is altered.
4. **Defaults preserve rattoon's previous behaviour.**  Activation has always
   focused and revealed its target in rattoon, so the omitted key answers true
   even though Umbriel's session-wide `focus_on_activate` defaults to false.
   An explicit `:focus-on-activate nil` refuses any redeemed activation token
   for the window, matching Umbriel's rule-level override that also refuses
   trusted requests; there is no session-wide `SET-GENERAL` toggle yet, which
   remains on the Phase 8 list.  A reload clears the rule and restores activation
   honouring exactly as before.

**Consequences.**  A configuration can keep a Picture-in-Picture window, a
background application or a notification dialog from taking the keyboard when
it asks to be activated, using any selector the rule engine supports, without
changing how a taskbar or a keybinding explicitly brings a window forward.  The
rule affects only `xdg_activation_v1` requests; a taskbar's activate and a
click-to-focus press keep their existing behaviour.  The remaining Phase 4.4
behaviour keys (`:background-render`, `:windowed-fullscreen`,
`:touchpad-scroll-factor`, `:vrr`, `:tearing` and `:hdr`) remain
unimplemented; the shader-effect keys and layer-rule `:corner-radius` remain
deferred to the effects subsystem.

**Evidence.**  `wayland.test.config` adds
`window-rule-focus-on-activate-validates` (explicit `nil` kept and
distinguishable from absent, `t` stored as a boolean).  `wayland.test.rattoon`
adds `window-rule-focus-on-activate-controls-activation-policy` (the rule
refuses activation, a window without the key keeps the default, a later `t`
allows it again, and a reload without the rule restores the default).
`wayland.test.activation-toplevels` adds
`a-window-policy-can-refuse-an-activation-request` (a compositor subclass whose
activation policy answers NIL leaves a redeemed token from focusing the window)
and `a-taskbar-activate-is-not-refused-by-the-activation-policy` (the same
compositor still focuses the window when the taskbar asks).  Targeted
`activation config rattoon` reports 3 suites, 494 tests, 0 failed, 0 skipped;
the full suite reports 59 suites, 1819 tests, 0 failed, 0 skipped.  `./scripts/check-loads.sh` loads all
six systems and reports `purity: no libwayland or libwlroots in the image`;
`./scripts/purity-check.sh` reports `purity: ok`; `./scripts/rattoon.sh
--check-config` reports `loaded` for both `rattoon/config/init.lisp` and the
user's `~/.config/rattoon/init.lisp`; `git diff --check` is clean.  No live
VT/DRM/nested/hardware session was run; the policy was not exercised against a
real window client beyond the raw-connection fixtures.
