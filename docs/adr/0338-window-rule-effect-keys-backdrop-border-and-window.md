# D338 — Window-rule effect keys: `:window-effect`, `:backdrop-effect`, `:border-effect` and `:border-effect-unfocused`

**Date:** 2026-12-29
**Status:** accepted; headless, unit, GPU render gate and config checks only, no hardware or VT gate.
**Slice:** Phase 4.3 completion of the Umbriel configuration plan
(`cl-compositor-framework/src/render.lisp`, `render-pixman.lisp`,
`render-gles2.lisp`, `scene.lisp`, `package.lisp`, `rattoon/src/config-support.lisp`,
`rattoon/src/compositor.lisp`, `rattoon/src/decoration.lisp`, `rattoon/src/settle.lisp`,
`rattoon/src/package.lisp`, `scripts/render-gles2-gate.lisp`,
`rattoon/config/init.lisp`, `tests/unit/config.lisp`, `tests/unit/render.lisp`,
`tests/unit/rattoon.lisp`, `docs/`)

**Context.** Phase 4.3's appearance slice (D320, D321) left its last item open: the four
shader-effect keys `:window-effect`, `:backdrop-effect`, `:border-effect` and
`:border-effect-unfocused` were refused by name because the effects registry introduced
in D258 only reached picture-bearing leaves during transitions.  A named effect is a
UV-warp pass with a GLES2 fragment shader and/or a CPU pixel function, and `APPLY-EFFECT`
already transformed pixels inside a target rectangle.  What was missing was a way for a
window rule to keep an effect on a window, its backdrop and its border; the scene had no
resting-effect slot, rectangle effects were deliberately ignored by inherited node
effects, and the renderer seam could not warp the pixels behind a rounded shape or
composite an offscreen shape back over a target.

**Decision.**

1. **The four keys resolve against the existing effect registry when the rule is added.**
   `ADD-WINDOW-RULE` accepts `:window-effect`, `:backdrop-effect` and `:border-effect`
   as a symbol or string naming a registered `DEFINE-EFFECT` preset, or `:off`, `"off"`,
   `:none`, `"none"` or `nil` for no effect; a name is normalised to the registry keyword
   and an unknown name or non-name value is refused at load time, naming the key and the
   registered effects.  `:border-effect-unfocused` is a boolean stored beside them.
   Custom effects have to be defined before the rule that names them, because a reload
   clears custom effects and rules together, exactly as `SET-ANIMATIONS` resolves its
   `:effect` names.  First-match-wins and live rule resolution stay.
2. **A rule effect is a resting effect on the scene node, separate from a transition.**
   `scene-node` gains `rule-effect`; `collect-draw-items` falls back to it when neither
   the node nor an ancestor supplies a transition `effect`, and a transition's effect
   wins while its slot is set.  A transition captures the effect it found and restores it
   on finish, so `:window-effect` draws again after an open, close, minimize or workspace
   transition without the transition's syncs overwriting it.  Inherited node effects
   still do not reach rect or shadow items, preserving D258's rule for transitions.
3. **Rectangles gain shape and backdrop effects; buffers gain a popup backdrop effect.**
   `rect-node` carries `shape-effect` (the rectangle's own painted pixels, used by a
   frame's border rings) and `backdrop-effect` (the pixels behind the rounded shape before
   the fill).  `buffer-node` carries `backdrop-effect` for a popup's whole rectangle.
   `draw-item` renders a shape effect into the renderer's reusable scratch target, warps
   it with `APPLY-EFFECT`, then composites it back through the target clip with OVER
   blending; a mesh shape is translated to the scratch origin so drag physics keeps the
   same silhouette.  A backdrop effect calls `EFFECT-BACKDROP` under the rounded shape in
   place of the blur pass; when the effect cannot run on the active renderer the built-in
   blur runs instead, matching Umbriel's fallback for an unusable backdrop shader.
4. **The renderer seam provides the offscreen and backdrop primitives.**  `CLEAR-TARGET`
   writes a colour with source semantics so a scratch target can be cleared to transparent
   (pixman composites a one-pixel SRC image; GLES2 clears through the scissor clip),
   `ENSURE-SCRATCH-TARGET` keeps one reusable offscreen target on each renderer and frees
   it with the GLES2 context, and `COMPOSITE-TARGET` composites a source target over the
   destination through the destination's clip with OVER blending.  `EFFECT-BACKDROP`
   transforms the pixels already drawn under a rounded shape: pixman reads the shape's
   pixels first, runs the CPU pixel warp and composites the result through the cached
   rounded coverage mask; GLES2 copies the visible shape rectangle into a scratch target,
   warps it through the cached effect program and draws it back through the textured
   rounded shader.  Both leave pixels outside the shape and outside the target clip alone,
   and a shader-only effect leaves the reference renderer's pixels unchanged, the same
   honest fallback `APPLY-EFFECT` makes (D258).
5. **Rattoon wires the keys through the existing live paths.**  `sync-frame-decoration`
   resolves the shown client's matching rule and: sets `:window-effect` as the client
   node's resting effect; sets `:backdrop-effect` on the frame background (and makes a
   fullscreen background visible when only the effect is asked for) and on descendant
   popup buffer nodes; sets `:border-effect` on the inner and outer border rings only
   while the frame is on screen, decorated and not fullscreen, and when the frame is
   active or the rule sets `:border-effect-unfocused t`.  `sync-surface-rule-effect`
   applies the window effect to every surface of the window (including sub-surfaces and
   popups) and the backdrop effect to popup surfaces; it runs on commit and through
   `sync-all-surface-rule-effects` at `APPLY-LAYOUT`, so rule changes, focus-selector
   changes and reloads update existing windows and clear removed effects.  No session
   setter or schema was added.

**Consequences.** The last Phase 4.3 task is implemented: a configuration can name a
shipped or custom effect for a window's content, backdrop or border, keep a border effect
on unfocused windows, or switch any of them off with `:off`/`nil`.  With no effect key a
rule draws exactly as before.  The deliberate differences from Umbriel are: rattoon uses
its existing `DEFINE-EFFECT` UV-warp registry rather than presets, pools, multi-pass
chains, audio/palette feedback, border overlay/light/padding, or screen/cursor effects;
there is no global `[effects]` table, so selection is per rule; `:window-effect` yields to
a transition effect while it runs; `:backdrop-effect` replaces the built-in blur per frame
and popup within the frame/card rectangle; border effects warp the two border rings
offscreen; and the layer-rule `:backdrop-effect`/`:corner-radius` keys remain future work.
The overview shows `:window-effect` in its snapshots because `snapshot-window` uses the
same draw items, while the frame backdrop and border effect are not part of the overview's
own card chrome.  No live pointer, real client, hardware, VT or nested session was
exercised.

**Evidence.** `wayland.test.config` updates `window-rule-appearance-keys-validate` for
accepted effect names, `:off`/nil and the new `:border-effect-unfocused` boolean, and adds
`window-rule-effect-keys-resolve-against-the-registry` for a custom effect, unknown-name
refusals and reload clearing.  `wayland.test.render` adds
`a-resting-rule-effect-yields-to-a-transition-effect`,
`effect-backdrop-warps-only-inside-the-shape` and
`clear-target-and-composite-target-compose-an-offscreen-shape`.
`wayland.test.rattoon` adds `window-rule-backdrop-effect-warps-the-backdrop-and-popups`,
`window-rule-window-effect-warps-client-content`,
`window-rule-window-effect-yields-to-a-transition-and-returns` and
`window-rule-border-effect-follows-focus-and-decorations` (rendered pixels for the
rounded backdrop warp, client content warp, border ring warp, focus gating and reload
clearing).  The targeted `config render rattoon` run reports 3 suites, 604 tests, 0
failed, 0 skipped.  `scripts/render-gles2-gate.sh` now has backdrop-effect, offscreen
composite and clear checks and reports 39 checks, 0 failed.  The full suite reports 59
suites, 1874 tests, 0 failed, 0 skipped.  `./scripts/check-loads.sh` loads all six systems
and reports `purity: no libwayland or libwlroots in the image`; `./scripts/purity-check.sh`
reports `purity: ok`; `./scripts/rattoon.sh --check-config` reports `loaded` for both
`rattoon/config/init.lisp` and the user's `~/.config/rattoon/init.lisp`; `git diff
--check` is clean.
