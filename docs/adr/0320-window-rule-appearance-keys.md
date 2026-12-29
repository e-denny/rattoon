# D320 — Window rules carry the full appearance key set live

**Date:** 2026-12-28
**Status:** accepted; headless, unit and render checks only, no hardware or VT gate.
**Slice:** Phase 4.3 of the Umbriel configuration plan
(`rattoon/src/config-support.lisp`, `rattoon/src/compositor.lisp`,
`rattoon/src/decoration.lisp`, `rattoon/src/settle.lisp`, `rattoon/src/motion.lisp`,
`rattoon/src/animation.lisp`, `rattoon/src/drag.lisp`, `rattoon/src/overview.lisp`,
`rattoon/src/package.lisp`, `cl-compositor-framework/src/scene.lisp`,
`cl-compositor-framework/src/package.lisp`, `rattoon/config/init.lisp`,
`tests/unit/config.lisp`, `tests/unit/rattoon.lisp`, `tests/unit/scene.lisp`, `docs/`)

**Context.** D301, D302, D303, D305–D309, D316 and D317 built the chrome
`SET-DECORATION` exposes and made a rule's `:decoration` plist the override vocabulary,
but the plan's Phase 4.3 still listed rule appearance gaps: boolean backdrop blur,
popup blur, per-window client-request and optimized answers, `:dim-behind`, and the
deferred shader-effect selectors.  The rule matching and placement slice landed in
D319; this slice fills the appearance keys without inventing a schema or a new
vocabulary.

**Decision.**

1. **The rule's `:decoration` plist is the full chrome vocabulary.**  Outer border,
   border colours, radius, corner shape, shadow switch/softness/colour/offsets, colours,
   backdrop blur radius, title-bar mode/height/font/alignment/buttons and tab-bar keys
   all merge through `decoration-over` and are reachable from a rule.  Two decoration
   fields join the same vocabulary: `:blur-optimized` (the renderer path override,
   `:session` inheriting `SET-BLUR` or a boolean) and `:dim-behind` (0 to 1).  Both are
   normally written as top-level rule keys; the decoration fields are what make them
   survive the merge and reach the draw.
2. **Top-level blur switches resolve live.**  A rule's `:blur` is a boolean switch:
   `t` clears any inherited explicit decoration radius so `SET-BLUR`'s radius applies
   unless the same rule's `:decoration` names a blur radius, and `nil` sets the radius
   to zero.  `:blur-optimized` overrides the `:optimized` entry of the renderer options
   for the window and its popups; the current single-scene renderer still takes the live
   backdrop path for either value, as the session `:optimized` request already did.
3. **Client requests and popups follow their window.**  A rule's
   `:blur-client-requests` overrides `SET-BLUR`'s `:client-requests` for that window
   and every popup whose parent chain ends at its toplevel; `surface-rule-window`
   resolves a popup to its owning toplevel.  The blur capability is advertised while
   the master switch is on and either the global policy or any window rule allows client
   requests, so a rule can re-enable requests when the global default is off without
   hiding the protocol.  A rule's `:blur-popups t` blurs a popup's whole rectangle with
   the owning window's effective blur radius.  The framework gained
   `buffer-node-blur-whole-p`; `collect-draw-items` turns that into a blur region over
   the node's clipped surface rectangle instead of the committed
   `ext_background_effect_v1` region, so popups blur the live content behind them
   without a client request.
4. **`:dim-behind` is an output shade under the frame block.**  A value from 0 to 1
   draws a black rectangle with that alpha over the frame's output, placed below the
   frame's shadow and every other decoration node.  Content below the window darkens;
   the window, its popups and windows above draw undimmed.  Several dimming windows
   stack because each owns its own shade.  The node is not hit-testable, is hidden with
   the frame's chrome and removed with the window, and is deliberately outside the
   frame's visual node list so rule opacity, drag opacity and move/scale/zoom/close
   transitions neither fade nor stretch it.  The frame record stores the settle pass's
   output rectangle and overview flag so a commit-time resync can place or hide the
   shade without re-resolving the output.  The overview suppresses the shade when shown
   and `OVERVIEW-HIDE` refreshes the chrome to restore it.
5. **Unsupported appearance keys are refused by name.**  `:blur-ignore-alpha` is
   refused because the renderer does not mask blur by client alpha yet.
   `:backdrop-effect`, `:border-effect`, `:window-effect` and
   `:border-effect-unfocused` are refused until rattoon has a shader-effect subsystem
   to name.  The refusal happens at load time, so a configuration cannot silently
   believe a key works.
6. **First-match-wins and live resolution stay.**  `decoration-for-window` applies the
   matched rule's `:decoration` plist first and its top-level `:blur`,
   `:blur-optimized` and `:dim-behind` keys after it; the settle and refresh passes
   resolve again, so state selector changes and configuration reloads update the
   appearance without a notification table.

**Consequences.** A configuration can toggle blur per window, disable or enable
client-requested blur per window and popup, blur popups over their rectangle, override
the optimized renderer request, darken what is behind a window on its output and use the
complete chrome override vocabulary in a rule without writing `SET-DECORATION` calls.
Existing behaviour with no appearance keys is unchanged: `:dim-behind` defaults to zero,
rule blur defaults to inheritance, and the popup whole-surface flag defaults off.  Known
limits: `:blur-ignore-alpha` and the shader-effect keys are refused; the renderer still
takes one live path for both `:optimized` values; `:dim-behind` draws an output-sized
rectangle rather than clipping to visible surfaces, so a dimming window on one output
does not affect another output, and the overview restores the shade by refreshing chrome
when it closes.

**Evidence.** `wayland.test.config` adds `window-rule-appearance-keys-validate` covering
the boolean switches, `:dim-behind` range, full `:decoration` normalization, the
decoration fields and all named refusals.  `wayland.test.rattoon` adds
`window-rule-appearance-controls-blur-optimized-and-dim-behind` (rendered pixels for the
dim shade under a window, stacking, hit-test transparency, blur switch, optimized
override, overview suppression/restore, `:blur nil`, reload removal) and
`window-rule-blur-client-requests-and-popups` (popup whole-rectangle blur, per-window
client-request refusal through popups, capability advertisement from a rule, and the
optimized override).  `wayland.test.scene` adds
`a-whole-surface-blur-region-covers-the-buffer` for the framework draw-item region.
The targeted `config scene rattoon` run reports 3 suites, 523 tests, 0 failed, 0
skipped; the full suite reports 59 suites, 1786 tests, 0 failed, 0 skipped.
`./scripts/check-loads.sh` loads all six systems and reports
`purity: no libwayland or libwlroots in the image`; `./scripts/purity-check.sh` reports
`purity: ok`; `./scripts/rattoon.sh --check-config` reports `loaded` for both
`rattoon/config/init.lisp` and the user's `~/.config/rattoon/init.lisp`; `git diff
--check` is clean.  No live VT/DRM/nested/hardware session was run.
