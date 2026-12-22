# D257 — Rounded client clipping

**Context.**  The roadmap's first remaining phase 7 item was rounded client clipping.
Frames with `:radius` had rounded backgrounds and borders, but the client's buffer was
still a rectangular draw inside the inset content, so its square corners could cover the
frame background inside the inner border arc.

**What was wrong.**  `cf.scene` had only an axis-aligned clip pair: `buffer-node-clip` was
a surface-local rectangle and `node-clip-rect` was a layout-space reveal rectangle.
`CF.RENDER:COMPOSITE-BUFFER` had no way to mask a buffer path, and rattoon's frame
decoration knew its radius only while drawing the frame's own shapes, never when placing
the client node.

**The decision.**
1. **A rounded clip is a buffer-node property.**  `BUFFER-NODE` gains
   `BUFFER-NODE-CLIP-RADII`, four radii in `(top-left top-right bottom-right bottom-left)`
   layout pixels for the buffer's clip rectangle, or for the whole layout rect when
   `BUFFER-NODE-CLIP` is NIL.  `MAKE-BUFFER-ITEM` converts them to device pixels, records
   the clip as `(X Y WIDTH HEIGHT TL TR BR BL)` on the draw item, and bounds the item's
   viewport clip by the same rectangle.  Opaque rectangles are clipped to the bounding
   rectangle and trimmed by each rounded corner's square, which is conservative: it never
   claims a pixel the rounded clip hides, so opaque culling cannot leave stale corner
   pixels.
2. **The renderer masks a buffer through the rounded clip.**  `COMPOSITE-BUFFER` takes an
   optional `:CLIP-ROUNDED` shape.  Pixman composites the source through a cached
   per-corner coverage mask in the draw's own coordinates (keyed relative to the draw so a
   moving window reuses it); the mask fills the clip bounding rectangle and overwrites only
   the four corner squares.  GLES2 adds a clipped-texture program: a vertex varying carries
   the destination-local position and the fragment shader evaluates the per-corner rounded
   distance, using the same half-pixel ramp as the reference renderer.  Both blend OVER
   when a clip is present, because an opaque XRGB buffer's transparent clipped corners must
   let the target show through.
3. **Rattoon derives the radii from the frame decoration.**  `WINDOW-CLIP-RADII` answers
   the frame's inner radius, `max(0 radius - border-width)`, on only the corners the content
   rectangle shares with the frame: bottom corners with a top bar, top corners with a
   bottom bar, all four with no bar, and NIL for a square decoration.  `SYNC-WINDOW-GEOMETRY-CLIP`,
   `PLACE-CLIENT-NODE`, `PLACE-WINDOW` and `RESYNC-WINDOW-POSITION` carry the frame through
   to the node, including the commit-during-layout-animation path from D254.

**Consequences.**  A client's pixels follow the frame's rounded inner corners in the normal
path; the client's own buffer and CSD shadow stay clipped to the declared window geometry,
and the rounding applies to that geometry rectangle.  Rounded frames keep their opaque
culling for the interior, minus only the four corner squares.  Square decorations (radius
0 or radius no larger than the border) take the old rectangular path and keep byte-identical
pixels.  The physics-drag snapshot node is still rectangular; that and the shader effect
registry remain open under the roadmap's other scene effects.

**Evidence.**  `wayland.test.render` gains `a-rounded-clip-cuts-a-clients-corners` (centre,
edge, antialiased arc, and a clip rectangle smaller than the buffer), `wayland.test.scene`
gains `a-buffer-nodes-rounded-clip-reaches-its-draw-item`, and `wayland.test.rattoon` gains
`a-clients-rounded-clip-follows-the-frames-decoration` for the top-bar, bottom-bar, barless
and square cases.  The full suite reports 43 suites, 1359 tests, 0 failed, 0 skipped; the
GLES2 renderer gate reports 22 checks, 0 failed, confirming the clipped-texture program
compiles in the real GPU renderer.
