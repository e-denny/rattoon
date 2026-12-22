# D251 — Effects and motion: blurred backdrops, soft shadows, node opacity and the two transitions

**Context.** Phase 7 opens with scene effects and an animation framework.  The window
chrome already drew rounded borders and bars (D163) and the overview a static grid of
pictures (D161), but nothing could frost a backdrop, soften a window's edge, fade a
node, or move between two arrangements without the change being instantaneous.  The
renderer seam had fills, rounded shapes and bitmap composites, but no offscreen pass
and no per-item alpha; the compositor had no clock of its own beyond the reactor's
event-driven frames.

**The decision.**

1. **Effects are seam primitives, not a second drawing path.**  `cf.render` gains
   `blur-backdrop` (blur already-drawn pixels under a rounded shape), `fill-shadow-rect`
   (a soft shadow around a rounded rectangle) and an `:opacity` keyword on every drawing
   primitive (`fill-rect`, `fill-rounded-rect`, `stroke-rounded-rect`,
   `composite-buffer`, `composite-bitmap`).  The nine-tap separable kernel lives once in
   the seam (`blur-kernel`, `blur-padding`, `blur-step`), so the reference renderer's CPU
   arithmetic and the GLES2 shader average the same texels.  Both renderers implement the
   new primitives and the keyword: pixman computes the blur in Lisp and composites
   through a cached rounded or shadow coverage mask; GLES2 renders the backdrop into a
   cached offscreen target, blurs it horizontally and vertically through two
   framebuffer objects, and composites it back through a textured-rounded shader, while
   a shadow is a signed-distance fragment shader.  A renderer with neither falls back to
   a sharp backdrop and a hard shadow rather than refusing to draw.
2. **The scene has opacity and two effect shapes.**  Every `scene-node` carries
   `node-opacity` from 0 to 1, multiplied down the subtree by `collect-draw-items` and
   carried on the draw item (and its signature, so a fade repaints).  `rect-node` gains
   `blur` for a frosted backdrop; a new `shadow-node` carries the shape's size, radius,
   blur and colour, and expands its own draw footprint by the blur so damage, clipping
   and stacking include the falloff.  A node below full opacity is never added to the
   opaque culling rectangles.  A blurred item's damage is expanded to the whole shape
   plus the kernel's reach whenever the damage touches it, so a change behind a frosted
   frame redraws fresh source pixels instead of blurring an old blurred result.
3. **Chrome exposes the effects through the decoration.**  `SET-DECORATION` and a rule's
   `:decoration` plist accept `:blur`, `:shadow-blur`, `:shadow-colour`, `:shadow-x` and
   `:shadow-y`; all default off except the shadow's offset and colour, so a session that
   says nothing draws the pixels it always did.  The frame's background node carries the
   blur; its shadow node is drawn only when the frame has a shown client and a non-zero
   blur, so an empty slot has no shadow and a fade to zero removes the blur with it.
4. **Motion is a rattoon animation clock, not a retained timeline.**  `rattoon` gains
   `set-animations` (`:workspace-duration`, `:overview-duration`, `:easing`) with
   zero-duration defaults, five named easing curves (`:linear`, `:ease-in-cubic`,
   `:ease-out-cubic`, `:ease-in-out-cubic`, `:ease-out-quad`) or a function, a list of
   in-flight animations on the compositor and one reactor timer that wakes it about
   sixty times a second while the list is non-empty.  `TICK-ANIMATIONS` advances progress,
   calls each update and finish callback, requests a frame and re-arms or cancels the
   timer.  A reload finishes in-flight animations and resets the durations to zero.
5. **The two transitions.**  A workspace switch with a positive `:workspace-duration`
   keeps the outgoing group's clients and chrome visible, fades them from one to zero
   while the incoming group fades in, and hides the outgoing group and its chrome at
   the end; the model's selection and focus still change immediately, and a second
   switch finishes the first before starting the next.  The overview's open fades its
   sheet in and slides its tiles up from 18 pixels below their grid places; its close
   fades and slides out while the compositor already treats the overview as detached,
   then clears the overlay nodes when the motion ends.  Both use node opacity, the same
   easing curve and the same clock; with zero durations they are the instant operations
   they were before.

**Consequences.** A configuration can ask for frosted translucent frames and soft
shadows with the decoration keys, and for workspace crossfades and overview motion with
`set-animations`; the shipped `rattoon/config/init.lisp` turns all four on as the
starting point, while the built-in defaults and every existing test keep their pixels
and timing unchanged.  Blur is a GLES2 offscreen pass on the real desktop and a correct
CPU reference fallback elsewhere; damage behind a blurred frame is conservatively
expanded so partial repaints stay correct.  Node opacity also gives the overview and
future overlays a single way to fade a subtree, and the easing module gives later
animations a curve vocabulary without adding an animation library.  What remains for
phase 7 is scale transforms, animated borders, layout/scroll transitions and the rest of
the effects list.

**Evidence.** `wayland.test.render` gains six tests: the kernel's symmetry and sum, a
blurred edge and rounded corner, a soft shadow's falloff and opacity, and a node's
opacity fading a subtree; `wayland.test.rattoon` gains five: a floating frame's shadow,
a floating frame's blurred backdrop, a linear workspace crossfade at start, half way and
at its end, an overview opening and closing with fade and slide, and animation settings
stored and reset.  Both `render-gles2-gate` (22 checks) and a direct GPU smoke check of
blur, shadow and opacity produced the same shape of pixels as the reference tests.  The
full suite reports 43 suites, 1337 tests, 0 failed, 0 skipped.
