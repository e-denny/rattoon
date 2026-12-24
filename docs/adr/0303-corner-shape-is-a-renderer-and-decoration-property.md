# D303 — Corner shape is a decoration property the renderers draw

**Date:** 2026-12-23
**Status:** accepted; unit, headless pixel and render-node checks, no live compositor/VT gate.
**Slice:** appearance window chrome and renderer geometry (`rattoon/src/config-support.lisp`,
`rattoon/src/decoration.lisp`, `rattoon/src/compositor.lisp`, `rattoon/src/workspace.lisp`,
`rattoon/src/package.lisp`, `cl-compositor-framework/src/render.lisp`,
`cl-compositor-framework/src/render-pixman.lisp`,
`cl-compositor-framework/src/render-gles2.lisp`,
`cl-compositor-framework/src/scene.lisp`,
`cl-compositor-framework/src/package.lisp`)

**Context.** Umbriel's `[appearance]` block has `corner_shape` with `smooth` and
`circular`, and its appearance page says `smooth` corners ease out of the straight edges
while `circular` uses plain arcs, with full-radius corners staying circles either way.
Rattoon's rounded rectangles were circular arcs only, in both the pixman reference
masks and the GLES2 signed-distance shaders.  D302 left `:corner-shape` deferred as the
remaining renderer part of Phase 2.1; the user selected it next.  The option needs a
shape, not merely a keyword, because the frame's background, border rings, shadow, blur
mask and the client's rounded clip all share the same corner outline.

**Decision.**

1. **`:corner-shape` is a decoration key, defaulting to circular.** `DECORATION` gains
   `CORNER-SHAPE` (default `:CIRCULAR`), with exported accessor
   `DECORATION-CORNER-SHAPE` and documentation.  `PARSE-CORNER-SHAPE-VALUE` accepts
   `:SMOOTH` and `:CIRCULAR` plus their string spellings;
   `CONFIG-DECORATION-PLIST` refuses any other value with a message naming the option,
   for `SET-DECORATION` and a window rule's `:decoration` plist.  `DECORATION-PLIST`
   includes the key, so `DECORATION-OVER` carries a rule override into the frame's
   resolved decoration, and `BEGIN-CONFIGURATION`'s decoration reset restores the
   circular default.  The default is deliberately unlike Umbriel's `smooth`, because
   omitting the key must preserve rattoon's previous picture.
2. **Smooth corners are the same superellipse Umbriel draws.** The shared geometry in
   `cf.render` implements a gradient-normalised Lp superellipse whose exponent blends
   from p=4 toward p=2 as the radius grows from a quarter to half of the shorter side;
   the corner extent is `min(radius * 1.8409, half-min)` for p=4 and the
   diagonal-matching factor for intermediate exponents, so the 45-degree point matches
   the circle and a full-radius corner or pill stays a circle either way.
   `ROUNDED-RECT-DISTANCE` returns the signed distance at a point, and
   `CORNER-SHAPE-EXTENT` returns the distance at which a corner can stop being flat.
   The GLES2 shaders repeat the same formulas in `*CORNER-SHAPE-GLSL*`, with a
   `corner_shape` uniform set by every draw path and `corner_circle_weight` returning 1
   for circular arcs.
3. **Every rounded surface carries the shape.** `RECT-NODE`, `SHADOW-NODE` and
   `BUFFER-NODE` gain corner-shape slots (the buffer's is `CLIP-CORNER-SHAPE`) with
   defaults `:CIRCULAR`; `MAKE-RECT-NODE` and `MAKE-SHADOW-NODE` accept
   `:CORNER-SHAPE`, and a draw item carries one `CORNER-SHAPE` from its node.
   `SYNC-FRAME-DECORATION` sets the frame's background, outer ring, inner ring and
   shadow to the decoration's shape, and `SYNC-WINDOW-GEOMETRY-CLIP` sets the client's
   clip shape from the frame's drawing decoration.  The pixman renderer keys its
   rounded-mask, shadow-mask and clip-mask caches on the shape, expands the flat-band
   spans to the smooth corner extent (so mask construction stays band-optimised and
   matches the per-pixel reference), and enlarges the opaque culling's corner cuts to
   the smooth extent.  The GLES2 renderer passes the shape through its rounded,
   textured-rounded, shadow, clipped-texture and colour-transform programs, including
   the blur backdrop, mesh paths and both client-buffer kinds.
4. **The seam accepts the shape on every rounded primitive.** `FILL-ROUNDED-RECT`,
   `STROKE-ROUNDED-RECT`, `FILL-ROUNDED-RECT-MESH`, `FILL-SHADOW-RECT`,
   `FILL-SHADOW-MESH` and `BLUR-BACKDROP` accept `:corner-shape`; `COMPOSITE-BUFFER`
   accepts `:clip-corner-shape` beside `:clip-rounded`.  The defaults are `:circular`,
   so existing callers and all rounded shapes outside the frame decoration (overview,
   switcher, scratchpad) are pixel-for-pixel unchanged.

**Consequences.** A configuration can make frame corners smooth with
`(set-decoration :corner-shape :smooth)`, and a window rule can override it, with the
same shape applied to the background, both border rings, the shadow, blur mask and the
client's clipped content.  Omitting the key keeps rattoon's circular corners and all
existing pixels.  Smooth corners extend further along the straight edge than circular
arcs of the same radius, so flat-band masks, opaque-clip cuts and CPU/GPU shader bounds
all use the smooth extent; a full-radius corner is still exactly circular.  Known
limits: no live compositor/VT gate was run for the rattoon frame; GPU smooth corners
were checked on the render node by drawing the same fill, stroke, shadow and full-radius
shapes with both renderers and comparing the sampled pixels, and the shader programs
compile and pass the existing GPU gate.  `:opaque-fullscreen` remains the only
unimplemented Phase 2.1 key; title-bar buttons and tab-bar styling remain in their own
phases.

**Evidence.** `wayland.test.config` adds `corner-shape-is-validated-and-reset`:
the stored shape, string spelling, refusal of an unknown shape naming the option, a
window rule override and reset to circular on reload (33 tests).  `wayland.test.rattoon`
adds `a-smooth-corner-shape-changes-the-corner-and-follows-a-rule`: circular and smooth
frame pixels differ at a corner, the smooth corner covers less of that pixel, and a
window rule's shape reaches both the frame decoration and the client clip (358 tests).
`wayland.test.scene` extends the buffer-clip draw-item test and adds a rect-node check
so the shape reaches the draw item (57 tests).  `wayland.test.render` adds three tests:
smooth and circular fills differ at the corner while the 45-degree point and full-radius
circles match; a smooth mask matches the per-pixel coverage scan for fills and border
bands; and smooth clip masks and shadows follow their shape (71 tests).  The targeted
run reports `4 suites, 519 tests, 0 failed, 0 skipped`; the full suite reports
`58 suites, 1693 tests, 0 failed, 0 skipped`.  `./scripts/check-loads.sh` loads all six
systems and reports `purity: no libwayland or libwlroots in the image`;
`./scripts/purity-check.sh` reports `purity: ok`;
`./scripts/rattoon.sh --check-config rattoon/config/init.lisp` reports
`config: rattoon/config/init.lisp: loaded`; `./scripts/render-gles2-gate.sh` passes
`31 checks, 0 failed`; `git diff --check` is clean.
