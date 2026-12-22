# D31 — The scene is a retained node tree, and regions are copied when they are set

**Status:** accepted

**Context.** Phase 3a/3b drew every mapped surface at its attach offset, in commit order. That
is not a scene: nothing could be placed, nothing could be hit-tested, "on top" meant "committed
last", and `wl_pointer.set_cursor` was recorded but nothing was drawn. Phase 3c needs two
windows, a pointer and a cursor before grabs or tinywl can exist.

**Decision.**

1. **`cf.scene` is a retained tree per output** with four node kinds: `tree-node` (a group;
   the root is one, and layer-shell's layers will be more), `buffer-node` (a mapped
   `wl_surface`, sized by its current buffer and never by a value the compositor chose),
   `rect-node` (a solid premultiplied rectangle) and `image-node` (pixels we own). A node has a
   position in its *parent's* space, a visibility flag and a parent; the root's parent is the
   output, so a root child's position is output-local, which is the space both the renderer and
   hit testing use.
2. **Placement is the compositor's statement, the attach offset is the client's.** A node's
   position is where the compositor put the window; `wl_surface.attach`'s x, y is the client's
   own offset for its content inside the surface, and the two are added at draw time. A surface
   with *no* shell role keeps a node at the origin and is therefore drawn exactly where phase 2a
   drew it (its attach offset), which is why the phase-2a pixel assertions still mean what they
   meant.
3. **Stacking is placement order, not commit order.** A new window goes on top; committing is
   not raising. Phase 2a's "commit order is draw order" made two redrawing clients flip places
   several times a second (the scene gate found it: the hit test at (37,37) alternated between
   the two windows). `scene:node-raised` exists for the click-to-raise policy that will use it.
4. **Hit testing is a front-to-back walk** returning the node and the point in that node's own
   space; the compositor turns a `buffer-node` into a surface. A `buffer-node` is hit only where
   it is mapped, inside its buffer, and inside its committed **input region** — which is now
   acted on, for the first time.
5. **Regions are copied when they are *set*, not when the surface commits** (amending D29
   item 2). A client is allowed to destroy the `wl_region` immediately after
   `set_input_region`, and weston's clients do; reading the rectangles at commit time read an
   empty region, so `weston-eventdemo`'s window became input-transparent at (0,0) while its
   real input region was `(32 32 436 336)`. Three states are kept for input: `nil` (never set,
   the whole surface), `:empty` (an empty region, click-through), and a list of rectangles.
6. **The cursor is a node that is drawn last and never hit-tested.** It is
   `scene:cursor`, a sibling of the root rather than a child of it, so the pointer can never be
   standing on the pointer; its position *is* the pointer's position in output space, and the
   default image is a 16x16 arrow generated from a table (no theme, no libxcursor until
   phase 5).

**Consequences.** `cf:compositor-scene`, `cf:scene-hit-test`, `cf:on-new-toplevel` and
`cf.scene:set-node-position` are the surface a compositor author writes against. Damage,
clipping, culling, layers, per-output roots and hit-testing of popups stay open; the node types
and the coordinate rule do not change when they arrive.
