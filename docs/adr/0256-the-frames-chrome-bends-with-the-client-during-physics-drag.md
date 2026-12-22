# D256 — The frame's chrome bends with the client during physics drag

**Context.**  After D253–D255, dragging a floating window deformed its client snapshot
and shadow while the frame's background, border, title, tabs, highlight and shade stayed
axis-aligned rectangles.  On screen the window's content bent inside a rigid box, so the
frame did not move with the client it surrounds.

**What was wrong.**  `PHYSICS-UPDATE-MESH` set a mesh only on the snapshot node and the
shadow node.  `RECT-NODE` and `TEXT-NODE` had no mesh slot and `COLLECT-DRAW-ITEMS`
drew them as flat shapes and bitmaps, so there was no path by which the frame's own
chrome could follow the lattice.

**The decision.**
1. `RECT-NODE` and `TEXT-NODE` gain a `MESH` slot and `COLLECT-DRAW-ITEMS` transforms
   it into the draw item's bounds, exactly as bitmap and shadow nodes already do.  A
   meshed rectangle draws through the new `FILL-ROUNDED-RECT-MESH`: pixman samples the
   cached rounded coverage mask in rest space, and GLES2 reuses the rounded shader with
   the interpolated rest-space position as `v_texcoord`.  A meshed text node uses the
   existing `COMPOSITE-BITMAP-MESH` path on its cached raster.
2. `PHYSICS-UPDATE-CHROME-MESHES` gives every non-shadow decoration node a mesh over its
   local rest rectangle, sampling the same lattice field with `PHYSICS-DISPLACEMENT-AT`
   relative to the content rectangle (clamped outside it).  `PHYSICS-UPDATE-MESH` calls
   it on every drag update, so chrome meshes are refreshed after any decoration sync;
   `PHYSICS-CLEANUP` restores the nodes' original meshes.

**Consequences.**  The client snapshot, shadow, background, border, title, tabs,
highlight and shade all deform over one lattice, so the frame bends and settles as one
window with no stiff box around the warped picture.  Chrome outside the content rectangle
follows the nearest content edge's displacement, matching the existing shadow edge rule.
Unrelated flat rectangles and text keep their existing draw path.

**Evidence.**  `wayland.test.render` gains
`a-rounded-rect-mesh-warps-a-shape-over-its-grid` (fill and border band), and
`wayland.test.scene` gains `a-meshed-chrome-node-carries-its-warp-into-the-draw-list`
(rectangle and text items).  The physics drag test in `wayland.test.rattoon` now asserts
the frame background and border carry meshes, deform off their rest grid with the client,
and have their temporary meshes cleared when the drag settles.  The full suite reports 43
suites, 1356 tests, 0 failed, 0 skipped.
