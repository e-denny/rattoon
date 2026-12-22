# D258 — Named shader effects: a registry in the seam and `:effect` on transitions

**Context.**  D251 and D252 left the animation tables' `:effect` key accepted but drawing
nothing because the tree had no effect registry; D257 left the same item open under the
roadmap's "other scene effects".  The renderer seam already had the two primitives a
preset needs -- blur's offscreen pass and the mesh/rounded shader path -- but no way for a
configuration to name a post-processing pass, and no CPU reference to compare a GPU
shader against.

**The decision.**
1. **An effect is a named value in `cf.render`.**  `EFFECT` carries a name, description,
   GLSL ES 1.00 fragment source and an optional CPU pixel function; `DEFINE-EFFECT`
   registers one (validating the shader and pixel types, replacing an existing name),
   `FIND-EFFECT` and `EFFECT-NAMES` resolve the registry, and `CLEAR-CUSTOM-EFFECTS`
   restores the shipped presets.  The built-ins are the identity `:none` and four warps --
   `:pixelate`, `:wave`, `:ripple` and `:swirl` -- each with matching GLSL and CPU
   arithmetic.  The shader contract is `v_texcoord` normalized to 0..1 from the rectangle's
   top-left, `uv_origin`/`uv_scale` mapping it to the sampler, `progress` 0..1 (0 the
   identity), `size`, `texel_size` and `texture_sampler`; the CPU function takes
   `(U V PROGRESS WIDTH HEIGHT)` and returns the source UV.  `APPLY-EFFECT` is the new
   generic: it transforms a rectangle already on a target through the target's clip.
2. **Both renderers implement the pass.**  Pixman copies the rectangle out to a Lisp
   vector, calls the effect's CPU function for each pixel in the clip, and writes the
   sampled pixel back (a shader-only effect leaves the picture unchanged, since pixman has
   no shader compiler).  GLES2 copies the rectangle into one reusable scratch target,
   compiles the effect's fragment shader lazily per renderer, caches it by name and source
   (recompiling when a redefinition changes the source), and draws the rectangle back with
   SRC blending through the effect program; a shader that fails to compile is logged once
   and leaves the picture unchanged rather than taking a frame down.  Both renderers return
   NIL for zero progress or an unknown name, so the animation path can call
   `APPLY-EFFECT` unconditionally.
3. **Scene nodes carry an effect into their picture items.**  `SCENE-NODE` gains
   `EFFECT` and `EFFECT-PROGRESS`, inherited down a subtree; `collect-draw-items` resolves
   them onto buffer, bitmap and text draw items, `DRAW-ITEM-SIGNATURE` includes both so a
   fading effect repaints, and `DRAW-ITEM` calls `APPLY-EFFECT` after the picture is drawn
   through the same item clip.  Rect and shadow items do not carry effects, so an
   ancestor's effect reaches the picture-bearing leaves -- a client's buffer, a bitmap or
   a text raster -- and not the frame's border or a blurred backdrop.
4. **Rattoon validates `:effect` and fades it through transitions.**  `SET-ANIMATIONS`
   resolves `:effect` against the registry, refuses an unknown name, and stores the
   normalized keyword; `DEFINE-EFFECT` is re-exported through `RATTOON` and `RATTOON.CONFIG`.
   Window open, close and minimize, workspace transitions and the overview apply the
   configured effect at full strength when the transition starts and fade its progress to
   zero as it settles, restoring each node's previous effect on finish or cancellation.
   `BEGIN-CONFIGURATION` clears custom effects along with custom curves, and the animation
   summary reports `:effect`.

**Consequences.**  A configuration can register a shader preset or name a shipped one on
`:windows-in`, `:windows-out`, `:windows-minimize`, `:workspaces` or `:overview`; with
nothing configured the built-in instant defaults and their pixels are unchanged.  The
registry is process-wide and renderers cache compiled programs per name, so a reload that
changes a shader recompiles it on the next draw.  `:reveal` remains a spatial clip wipe,
and the remaining phase 7 items (HDR, VRR, explicit sync, Xwayland, input methods, multi-GPU
and sandboxed sockets) are still open.

**Evidence.**  `wayland.test.render` gains `named-effects-are-registered-and-validated`,
`an-effect-warps-the-rectangle-it-is-given`, `a-clipped-effect-leaves-pixels-outside-its-clip-alone`
and `a-scene-node-effect-reaches-its-picture-item`; `wayland.test.rattoon` gains
`named-effects-are-validated-configured-and-cleared-on-reload`,
`a-window-open-effect-fades-to-identity` and `a-workspace-effect-fades-across-the-switch`.
`scripts/render-gles2-gate.sh` gains seven checks (a built-in effect at progress zero and
full strength, agreement with pixman on the pixelate edge, and a custom GLSL effect), and
reports 29 checks, 0 failed.  The full suite reports 43 suites, 1366 tests, 0 failed,
0 skipped.
