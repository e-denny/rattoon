# D255 — The physics drag snapshot stays above the frame chrome

**Context.**  After D253/D254, dragging a floating terminal left its content blank for
the whole drag and it reappeared when the elastic sheet settled.  The frame's background
was what showed instead, with the border and title still drawn.

**What was wrong.**  `DRAG-PHYSICS-STATE` placed the snapshot directly below the client
node, which is the right slot while the decoration block is where it was.  But every
pointer motion runs `APPLY-LAYOUT` with layout animation disabled, and `APPLY-LAYOUT`
still calls `SYNC-DECORATIONS`; `PLACE-DECORATION-NODES` re-inserts the shadow,
background, title and tab highlight directly beneath the client anchor, ahead of the
snapshot, so the opaque background covered the snapshot.  The live client node was hidden
for the drag, so nothing else was drawn until `PHYSICS-CLEANUP` removed the snapshot and
showed the client again.

**The decision.**  `PHYSICS-UPDATE-MESH`, which runs at drag start and on every motion
and integration step, re-places the snapshot directly below the client anchor before
setting its mesh.  The snapshot therefore keeps the slot between the frame's background
and title (below) and its border and client node (above), whatever chrome sync ran in
between.  The drag state no longer places the snapshot once at construction, because the
update is the single place that owns its position and stack order.

**Consequences.**  The dragged window shows its warped content continuously from the
press until settlement, with its chrome underneath and its border on top; decoration
syncs during the drag cannot hide it.  The snapshot is moved in the scene each frame it
already updated its mesh, so the draw list is unchanged when nothing else changed.

**Evidence.**  The physics drag test in `wayland.test.rattoon` now asserts the snapshot
is above the frame's background after a pointer motion, which is the step that used to
hide it.  The full suite reports 43 suites, 1354 tests, 0 failed, 0 skipped.
