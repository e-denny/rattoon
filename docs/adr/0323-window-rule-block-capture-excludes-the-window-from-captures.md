# D323 — Window-rule `:block-capture` excludes the whole window from captures

**Date:** 2026-12-29
**Status:** accepted; headless, unit and render checks only, no hardware or VT gate.
**Slice:** Phase 4.4 of the Umbriel configuration plan
(`cl-compositor-framework/src/layer-shell.lisp`,
`cl-compositor-framework/src/package.lisp`, `rattoon/src/config-support.lisp`,
`rattoon/src/compositor.lisp`, `rattoon/config/init.lisp`,
`tests/unit/config.lisp`, `tests/unit/layer-shell.lisp`, `tests/unit/rattoon.lisp`,
`docs/`)

**Context.** D322 gave layer rules `:block-capture` and built the framework capture
seam: a marked scene node is left out of `wlr_screencopy`'s scratch pass while the
screen still shows it.  The same slice left window rules' `:block-capture` as the one
Phase 4.4 behaviour key with its policy already in place, while `:confine-pointer`,
`:allow-shortcuts-inhibit`, `:background-render`, `:focus-on-activate`,
`:windowed-fullscreen`, `:touchpad-scroll-factor`, `:vrr`, `:tearing` and `:hdr`
still need behaviour work of their own.  A window is not a single scene node in
rattoon: its client surface node sits beside separate background, border, title, tab,
button, shadow, shade and dim-behind nodes.  Marking only the client node would leave
the frame's chrome painted over the hole in a capture, which is exactly what the
first failing pixel assertion caught.

**Decision.**

1. **`:block-capture` is a top-level window-rule key.**  `ADD-WINDOW-RULE` accepts a
   boolean `:block-capture` in the same vocabulary and coercion as `:blur` and
   `:blur-popups`; it is listed in `+window-rule-placement-keys+` so it is not treated
   as a layout option, and an explicit `NIL` is kept and distinguishable from an
   absent key.  The rule resolves live, like the appearance keys, so focus, pinning,
   cast-target, startup and reload changes reach capture exclusion without a
   notification table or `:reapply` (D319, D320).
2. **The framework gains a window capture policy generic.**  `cf:window-surface-block-capture-p`
   answers NIL by default and receives the toplevel's wl_surface; rattoon's method
   asks `MATCHING-RULE` for the rule's `:block-capture` value.  `SURFACE-CAPTURE-EXCLUDED-P`
   checks layer surfaces as before, now checks toplevel surfaces, and propagates a
   window's answer through its sub-surfaces and popups: a layer popup still resolves
   through `XDG-POPUP-LAYER-PARENT`, while a window popup resolves through
   `XDG-POPUP-TOPLEVEL` to the toplevel's surface.  A detached sub-surface whose
   parent is gone (or a NIL surface) answers NIL rather than signalling.
3. **Capture exclusion covers the window's chrome, not just its pixels.**
   `cf:surface-capture-nodes` is the new framework hook that answers which scene
   nodes belong to a surface for capture exclusion; its default is the surface's own
   scene node, preserving layer, popup and sub-surface behaviour.  Rattoon's method
   returns the client surface node plus `FRAME-DECORATION-NODE-LIST` for the window's
   frame, so the background, both border rings, title, tabs, tab fills, cycle glyphs,
   button fills and glyphs, highlight, shadow, unfocused shade and dim shade are all
   skipped by the capture draw list.  `SYNC-CAPTURE-EXCLUSIONS` walks that list and
   sets or clears the flag on every node, so a reload that drops the rule restores
   both the client and its chrome to the capture.
4. **The visible screen and the existing capture pass are untouched.**
   `wlr_screencopy` still renders an ordinary frame when no node is marked and the
   same scratch target with `SCENE-DRAW-LIST :EXCLUDE-CAPTURE T` when one is; the
   window remains visible and hit-testable on screen, and multiple marked windows
   compose normally.  No protocol or new capture producer is added; this is the
   same capture exclusion D322 introduced for layers.

**Consequences.** A configuration can keep a window and its complete frame out of
screenshots and recordings while it stays on screen and usable: for example a
password prompt, a private viewer or an overlay.  Existing configurations with no
`:block-capture` key are unchanged (rules answer false; layer and window capture
behaviour is byte-for-byte the D322 path).  The remaining Phase 4.4 behaviour keys
remain unimplemented and are refused only by their absence from the rule vocabulary
until their underlying policy exists; the shader-effect keys and layer-rule
`:corner-radius` remain deferred to the effects subsystem.  Known limit: a layer
rule's separate `:dim-behind` rect is still a separate scene node from the layer,
matching D322; window-rule `:dim-behind` is part of the frame's decoration node list
and so is excluded with the window.  Window capture exclusion is policy only — a
capture target of a window itself (rather than an output or region) still has no
protocol producer.

**Evidence.** `wayland.test.config` extends
`window-rule-appearance-keys-validate` with `:block-capture t`, explicit
`:block-capture nil`, and the existing refusal checks.  `wayland.test.rattoon` adds
`window-rule-block-capture-hides-the-window-from-captures-only` (visible screen
pixel, ordinary capture pixel, marked client and chrome nodes, capture shows the
background underneath, a window popup inherits the exclusion, and a reload restores
the capture).  `wayland.test.layer-shell` adds
`a-window-surface-policy-blocks-capture` for the framework generic and popup
inheritance with a window-policy compositor.  Targeted
`config layer-shell rattoon` reports 3 suites, 505 tests, 0 failed, 0 skipped; the
full suite reports 59 suites, 1801 tests, 0 failed, 0 skipped.
`./scripts/check-loads.sh` loads all six systems and reports
`purity: no libwayland or libwlroots in the image`; `./scripts/purity-check.sh`
reports `purity: ok`; `./scripts/rattoon.sh --check-config` reports `loaded` for both
`rattoon/config/init.lisp` and the user's `~/.config/rattoon/init.lisp`;
`git diff --check` is clean.  No live VT/DRM/nested/hardware session was run.
