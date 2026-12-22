# D223 — A window is placed by its window geometry, not by its buffer

**What changed.**  A client's scene node draws its buffer, and a client with client-side
decorations puts a shadow outside the window it declares with
`xdg_surface.set_window_geometry`.  Placement had ignored the difference: `place-window`
put the buffer's top-left at the frame's content origin, so the window the person sees was
drawn one shadow down and to the right of its slot and spilled past the frame's border on
the far sides.  pavucontrol's geometry is `(14 12 524 399)` inside a 552x428 buffer, which
is exactly the shift the volume-control window showed.

**Decision.**

1. **A slot is a window-geometry rectangle.**  `PLACE-CLIENT-NODE` subtracts the
   surface's geometry offset before moving the node, and `PLACE-WINDOW` is built on it, so
   every layout, maximize, overview and region path inherits the rule.  A surface that set
   no geometry -- undecorated, or not committed yet -- is its own buffer and keeps the
   old arithmetic.  The configure size is unchanged: an `xdg_toplevel.configure` already
   means a window-geometry size, so the client is asked for the content rectangle either
   way.
2. **A frame remembers where it put its content.**  `FRAME-CONTENT-ORIGIN` is set by the
   layout.  A client may declare a different geometry after it mapped (GTK allocates its
   shadow a commit late, and a state change can drop it), so `ON-SURFACE-COMMIT` puts the
   node back at that origin with the offset the client has now.  A grab owns the node's
   position while it runs and places by the geometry as it is, so a commit during a drag
   is left to the grab.
3. **Writing a drag back into the model speaks both spaces.**  A client-requested move or
   resize of a floating window ends with the frame's rectangle recovered from the node's
   window geometry plus the frame's own border and bar (`FRAME-CONTENT-INSETS`, the one
   statement of the chrome/content division that `FRAME-CONTENT-RECT` already subtracted).
   Previously the node position was written down as the rectangle, which counted neither
   the shadow nor the chrome, so a decorated floating window jumped by the decoration when
   dragged by its own title bar.

**Why.**  The framework already treats the node as the buffer's origin -- `node-geometry`
is the window's box inside it, and the grab and clamp arithmetic say so -- but placement
never asked.  It is the same distinction D42/D43 settled for dragging and clamping,
applied to where a window goes.  The result is that a CSD client's shadow is drawn where
the client drew it and the visible window fills the slot the layout gave it.

**Evidence.**  `wayland.test.rattoon` gained three cases: a tiled window with a declared
geometry is placed by it; a decorated floating window dragged by its own title bar comes
back to the rectangle the pointer made; a client that changes its geometry is put back at
the frame's content origin.  A headless session with real pavucontrol places its node at
`(-12 46)` for a content origin of `(2 58)` and a geometry offset of `(14 12)`, and the
524x399 window exactly fills the 524x399 content rectangle.  Suite: 43 suites / 1267
tests green.
