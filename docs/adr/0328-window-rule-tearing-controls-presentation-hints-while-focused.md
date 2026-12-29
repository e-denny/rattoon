# D328 — Window-rule `:tearing` controls presentation hints while focused

**Date:** 2026-12-29
**Status:** accepted; headless and unit checks only, no hardware or VT gate.
**Slice:** Phase 4.4 of the Umbriel configuration plan
(`cl-compositor-framework/src/compositor.lisp`,
`cl-compositor-framework/src/package.lisp`, `rattoon/src/config-support.lisp`,
`rattoon/src/compositor.lisp`, `rattoon/config/init.lisp`,
`tests/unit/tearing-control.lisp`, `tests/unit/config.lisp`,
`tests/unit/rattoon.lisp`, `docs/`)

**Context.** D323, D325, D326 and D327 gave window rules their first behaviour
keys.  The next small Phase 4.4 key, `:tearing`, already had a decision point:
the framework decides `output-frame-tearing-p` from the output's
`output-tearing-allowed-p` gate and each drawn surface's committed
`wp_tearing_control_v1` presentation hint.  What was missing was a per-window
policy: a focused game should be able to request asynchronous presentation even
when its client did not set the hint, and a focused video window should be able
to veto its own async request, without editing protocol state on the surface.

**Decision.**

1. **`:tearing` is a top-level window-rule boolean.**  `ADD-WINDOW-RULE` accepts
   `:tearing` in the same vocabulary as `:block-capture`,
   `:allow-shortcuts-inhibit`, `:confine-pointer` and `:focus-on-activate`; it
   joins `+window-rule-placement-keys+` so it is not treated as a layout option,
   and both `t` and an explicit `nil` are stored as booleans.  The rule is
   resolved live through `MATCHING-RULE`, so a selector change, focus change or
   configuration reload affects the next frame (D319, D323, D325, D326, D327).
2. **The framework gains a presentation-hint policy generic.**
   `cf:window-surface-presentation-hint` returns the effective
   `wp_tearing_control_v1` hint for a surface.  The default reads
   `srv:surface-presentation-hint`, the client's committed hint, preserving the
   protocol's per-surface opt-in.  `render-output-frame` consults the generic
   for every drawn surface when computing `output-frame-tearing-p` instead of
   calling the server accessor directly.
3. **Rattoon resolves the rule for the focused window.**
   `cf:window-surface-presentation-hint` on `rattoon-compositor` returns
   `:async` when the first matching rule for the focused window has `:tearing t`
   and `:vsync` when it has `:tearing nil`; a window whose rule omits the key, is
   not focused or is not a toplevel keeps its client hint.  A drawn surface
   resolves through its popup or subsurface parent chain to the toplevel, so a
   rule covers the focused window's popups and subsurfaces too.
4. **The output gate and the all-surfaces rule stay authoritative.**  Even when
   the focused window's rule asks for async presentation, tearing still requires
   the output's `:tearing` gate to allow it and every surface drawn on that
   output to resolve to `:async`.  A visible panel or another synchronised
   window therefore keeps the frame synchronous.  The client's committed hint on
   the surface is never rewritten; reloading without the rule restores it.

**Consequences.**  A configuration can mark a game client `:tearing t` so its
focused frames may take the asynchronous flip path without requiring the client
to use `wp_tearing_control_v1`, or mark a window `:tearing nil` to veto an async
request while it has keyboard focus.  The policy is reversible and live, and
does not alter the output gate, the client's protocol state or the VT
presenter's capability check.  The remaining Phase 4.4 behaviour keys
(`:background-render`, `:windowed-fullscreen`, `:touchpad-scroll-factor`, `:vrr`
and `:hdr`) remain unimplemented; the shader-effect keys and layer-rule
`:corner-radius` remain deferred to the effects subsystem.

**Evidence.**  `wayland.test.config` adds `window-rule-tearing-validates`
(explicit `nil` kept and distinguishable from absent, `t` stored as a boolean).
`wayland.test.rattoon` adds
`window-rule-tearing-controls-presentation-hint` (a focused `:tearing t` rule
requests async, a focused `:tearing nil` rule vetoes the client's async hint,
the override only applies while focused, and a reload without the rule restores
the client hint).  `wayland.test.tearing-control` adds
`a-compositor-policy-can-request-or-veto-tearing-for-a-window` (a compositor
subclass whose presentation-hint policy returns `:async` makes a vsync client
tearable, a `:vsync` policy vetoes an async client, the output's tearing gate
still wins, and no override returns the client hint).  Targeted suites
`tearing-control config rattoon` report 3 suites, 495 tests, 0 failed, 0 skipped;
the full suite reports 59 suites, 1822 tests, 0 failed, 0 skipped.
`./scripts/check-loads.sh` loads all six systems and reports `purity: no
libwayland or libwlroots in the image`; `./scripts/purity-check.sh` reports
`purity: ok`; `./scripts/rattoon.sh --check-config` reports `loaded` for both
`rattoon/config/init.lisp` and the user's `~/.config/rattoon/init.lisp`;
`git diff --check` is clean.  No live VT/DRM/nested/hardware session was run;
the policy was not exercised against a real tearing client beyond the
raw-connection fixture.
