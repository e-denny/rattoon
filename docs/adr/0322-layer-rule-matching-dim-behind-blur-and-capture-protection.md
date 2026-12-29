# D322 — Layer-rule matching, dim-behind, blur keys and capture protection

**Date:** 2026-12-29
**Status:** accepted; headless, unit and render checks only, no hardware or VT gate.
**Slice:** Phase 4.5 of the Umbriel configuration plan
(`rattoon/src/config-support.lisp`, `rattoon/src/compositor.lisp`,
`cl-compositor-framework/src/scene.lisp`,
`cl-compositor-framework/src/layer-shell.lisp`,
`cl-compositor-framework/src/compositor.lisp`,
`cl-compositor-framework/src/package.lisp`, `rattoon/config/init.lisp`,
`tests/unit/config.lisp`, `tests/unit/rattoon.lisp`, `tests/unit/layer-shell.lisp`,
`tests/unit/scene.lisp`, `tests/unit/screencopy.lisp`, `docs/`)

**Context.** D180 and D189 gave `ADD-LAYER-RULE` a namespace, an output, a layer
override, `:exclusive` and `:hide`.  The gap matrix left layer-rule matching,
dimming, blur and capture protection as unimplemented: namespaces were exact strings
only, there was no `:at-startup` or `:layer` selector, a layer surface could not dim
the screen behind it or blur its own backdrop, and a screen capture could not leave
a notification or overlay out of a screenshot.  This slice closes those gaps
without adding a schema or an option registry (D11, D14, D222).

**Decision.**

1. **Layer rules take matcher selectors and a `:match` plist.**  `:namespace` accepts
   a plain exact case-sensitive string, a `(:regex PATTERN [:case-insensitive t])`
   form or an array of either, using the same matcher vocabulary as D319's window
   rules.  `:output` accepts a connector name, `"*"` or a matcher, compared
   case-insensitively against the output name.  The optional `:match` plist carries
   `:namespace`, `:output`, `:layer` (the layer the client requested, not the rule's
   override) and `:at-startup` (the first sixty seconds).  A rule with no selector
   matches nothing; the first matching rule in file order wins and later rules never
   merge into it.  Top-level `:layer` stays the action that overrides the client's
   layer, so `:match '(:layer :top)` and `:layer :overlay` are distinct.  This keeps
   rattoon's first-match-wins rule from D319; Umbriel's layer rules accumulate and
   treat plain namespaces as unanchored regexes, a deliberate documented difference.
2. **`:exclusive` normalizes as the documentation always claimed.**  `nil` and
   `:ignore` mean the client's exclusive zone is ignored; `t` and `:client` mean it is
   honoured; anything else is refused by name.  `:hide`, `:dim-behind`,
   `:blur`, `:blur-popups`, `:blur-ignore-alpha`, `:blur-optimized` and
   `:block-capture` are validated by `ADD-LAYER-RULE`, unknown keys are refused, and
   a duplicate selector both at top level and inside `:match` is refused.  Reload
   clears layer rules in `BEGIN-CONFIGURATION` as before.
3. **`:dim-behind` is a framework layer policy.**  `cf:layer-surface-dim-behind`
   answers 0 to 1 (default 0); the layer-shell arrangement keeps an input-transparent
   black rect with that alpha directly beneath the layer node, covering that layer's
   output.  The layer, its popups and surfaces above it stay bright, several dimming
   layers stack, and the rect is removed when the layer is hidden, unmapped, closed or
   the rule disappears on reload.  A `cf-surface` owns its dim rect so `FORGET-SURFACE`
   takes it out of the scene with the layer.
4. **Layer blur keys reuse the existing backdrop blur path.**  `:blur t` blurs the
   layer surface's whole rectangle with the session blur radius, gated by the master
   `:enabled` switch; `:blur nil` turns it off.  `:blur-popups` does the same for the
   layer's descendant XDG popups (resolved through the popup parent chain to
   `xdg-popup-layer-parent`), always over the popup's whole rectangle.
   `:blur-ignore-alpha` (0 to 1) masks rule-based blur by the client content alpha
   through the same `BLUR-MASK` both renderers already implement (D321), and
   `:blur-optimized` overrides the renderer `:optimized` entry.  With no `:blur` key
   on the matching rule, the layer surface keeps the client-requested region path and
   the session `:client-requests` policy it had before, so existing configurations
   are unchanged.
5. **`:block-capture` leaves a layer and its descendants out of captures.**  The
   framework adds `cf:layer-surface-block-capture-p` (default nil), a
   `CAPTURE-EXCLUDED-P` slot on scene nodes, and `SYNC-CAPTURE-EXCLUSIONS`, which
   copies the layer's answer to its sub-surfaces and popups.  `SCENE-DRAW-LIST`
   gained `:EXCLUDE-CAPTURE T`, which drops a marked node and its subtree, and
   `wlr_screencopy` draws a scratch target with that list whenever the scene holds a
   marked node; the ordinary frame target is untouched, so the surface remains visible
   on screen while output and region captures show what is underneath.  A reload
   without the rule clears the mark and restores the capture on the next frame.
6. **Both default config files document the new keys.**  `rattoon/config/init.lisp`
   and the user's `~/.config/rattoon/init.lisp` describe the matcher selectors,
   `:match`, dimming, blur keys and `:block-capture` with commented examples; the
   user's unrelated customisations are unchanged.  Shader-effect and corner-radius
   layer keys remain deferred until the effects subsystem exists.

**Consequences.** A configuration can match layer namespaces with regexes or arrays,
select by requested layer and startup time, dim the display behind a panel or
launcher, blur a bar or its menus with an alpha threshold, and keep notifications out
of screenshots and recordings.  Existing configurations with no new keys behave as
before, except that `:exclusive nil` now actually ignores the zone as the docs said
and `:client`/`:t` stay honouring.  Known limits: layer rules still choose the first
match rather than accumulating; `:backdrop-effect` and `:corner-radius` are not
implemented; window `:block-capture` remains a Phase 4.4 behaviour key; the optimized
blur flag is forwarded with the same single-scene renderer limit as D317; and layer
dimming has no entering-fade animation.

**Evidence.** `wayland.test.config` adds
`layer-rule-options-are-normalized-and-validated` (normalization of matcher, match
plist, exclusive and numeric values, plus ten load failures).  `wayland.test.rattoon`
adds four tests:
`layer-rule-selectors-match-namespace-layer-and-startup`,
`layer-rule-dim-behind-darkens-the-output-and-clears-on-reload`,
`layer-rule-blur-keys-reach-the-surface-and-its-popups` (node fields, rendered blur
pixels, popup inheritance and `:blur nil`), and
`layer-rule-block-capture-hides-the-layer-from-captures-only` (visible frame, capture
pixels, popup inheritance and reload).  `wayland.test.layer-shell` adds
`a-layer-surface-policy-dims-below-and-blocks-capture` for the framework generics and
dim rect placement; `wayland.test.scene` adds
`an-excluded-node-is-left-out-of-a-capture-draw-list`; `wayland.test.screencopy`
adds `a-capture-leaves-out-a-block-capture-node` for the scratch capture pass.
Targeted `config rattoon layer-shell scene screencopy` reports 5 suites, 576 tests,
0 failed, 0 skipped; the full suite reports 59 suites, 1799 tests, 0 failed, 0
skipped.  `./scripts/check-loads.sh` loads all six systems and reports
`purity: no libwayland or libwlroots in the image`; `./scripts/purity-check.sh`
reports `purity: ok`; `./scripts/rattoon.sh --check-config` reports `loaded` for both
`rattoon/config/init.lisp` and the user's `~/.config/rattoon/init.lisp`;
`git diff --check` is clean.  No live VT/DRM/nested/hardware session was run, and the
GLES2 blur path is compiled but not exercised on a GPU here.
