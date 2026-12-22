# D253 — Mesh warp, shadow lattice, reveal wipe and unstretched resize animation

**Context.**  D252 left three named rendering limitations: `:reveal` was a crossfade because
the tree had no output-wide pass, drag physics split a window into snapshot tiles and its
shadow stayed rectangular, and the resize animation scaled the client's framebuffer with the
frame.  The last one shows as a terminal swapped from stack to master having its glyphs
stretched vertically with the taller master rectangle for the duration of the animation,
then snapping back when the client commits the new-size buffer.  A user asked for the first
three gaps and for a way to avoid the stretched text.

**The decision.**

1. **A mesh is a scene value and a renderer primitive.**  `cf.scene` gains a `mesh` struct: a
   row-major `COLUMNS x ROWS` grid of `(X Y U V)` points.  `cf.render` gains
   `composite-bitmap-mesh` and `fill-shadow-mesh`, sharing `mesh-triangles` so both renderers
   triangulate a grid the same way.  Pixman rasterises the triangles on the CPU with
   barycentric interpolation and the top-left fill rule, sampling the bitmap's octets or its
   cached shadow coverage mask at the interpolated rest coordinate; GLES2 draws the same
   triangles through the texture and shadow programs with client-side arrays, with the
   shadow shader's varying coordinate carrying the rest-space footprint position so the SDF
   falloff bends with the mesh.  `collect-draw-items` transforms node-local mesh points into
   device coordinates; a mesh item's rectangle is its deformed bounding box, and its draw
   signature carries the mesh so a deformation repaints.  The default methods draw the
   unwarped bounding box for a renderer without a mesh path.
2. **Drag physics uses one mesh and a mesh shadow.**  A physics drag takes one snapshot of
   the whole window content instead of a 4x3 grid of tiles and draws it over the 5x4 lattice,
   which removes tile seams and the per-tile scale approximation.  The frame's shadow node
   gets a mesh over its footprint; each shadow grid point samples the same lattice field
   bilinearly (clamped at the content edge), so the shadow soft edge and shape trail the
   pointer with the content.  The snapshot and shadow meshes are removed/restored when the
   sheet settles.
3. **`:reveal` is a spatial wipe, not a crossfade.**  A scene node gains an output-local
   `node-clip-rect`; `collect-draw-items` resolves a node and its ancestors' clips into a
   device rectangle on each draw item (`draw-item-user-clip`), and `scene-clip-regions`
   intersects it with the damage, occlusion and viewport clips.  A workspace `:reveal`
   transition leaves both groups fully opaque and grows the incoming group's clip from zero
   width to the region width (left to right when moving to a later group, right to left when
   going back), then clears the clip and hides the old group at finish.  This combines the
   two live scenes without a shader pass; a configurable shader effect registry remains
   open.
4. **Layout resize animations do not stretch client pixels.**  In `animate-frame-layout`
   the frame's chrome nodes are still transformed over the move/resize timeline, but the
   shown client node keeps its captured scale and is moved with the frame's origin and
   clipped to the interpolated content rectangle.  A new-size client buffer therefore stays
   at native glyph size while the growing frame reveals it instead of scaling the buffer and
   snapping at the end.  `rattoon`'s `on-surface-commit` skips the decoration and window
   position resync while a `:layout-frame` animation is in flight, which would otherwise
   jump the animated window to the final slot for one commit.  Hit testing is unchanged
   because only the visual node geometry during the transition is clipped; the model's
   rectangle is set before the animation starts.

**Consequences.**  The three D252 limitations about reveal, mesh warp and shadow lattice are
resolved; `:effect` still has no shader registry and rounded client clipping is still open.
The scene has a general per-node clip rectangle and mesh support, and the renderer seam has
two new drawing primitives.  A resize animation no longer distorts text, though the frame
chrome (including its title) still scales with the animated rectangle.  The full test suite
is the evidence gate for the renderer paths and the transition.

**Evidence.**  New tests cover bitmap mesh warping and shadow mesh deformation in
`wayland.test.render`, a workspace reveal wipe in `wayland.test.rattoon`, and the updated
resize/resize-clip and drag-physics mesh assertions in `wayland.test.rattoon`.  The full
suite reports 43 suites, 1351 tests, 0 failed, 0 skipped.
