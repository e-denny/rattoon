# D158 — A floating window is moved and resized by the same Super-drag, and its first size is the client's

**Date:** 2026-12-03
**Status:** implemented and tested (**837 tests, 0 failed** overall; 9 new: six on the drag and
three on a client's own move and resize requests).
**Slice:** the holes D156 left in the floating frame

D156 gave a floating window a rectangle and no way to change it: the size was the cascade's,
and the only drags were of lines.  A floating window that cannot be moved or resized is a tile
with a different shape, so this slice closes that and the two defects the first attempt showed.

**The gesture is the boundary gesture, on a window instead of a line.**  Super and the left
button inside a floating window moves it; within eight pixels of an edge or a corner it
resizes from those edges, with the opposite edges held still, so dragging the left side moves
the left side under the hand and leaves the right side where it is.  The tolerance is wider
than a boundary's five because a floating window's edge is also where its shadow and its
client-side decoration live.  A floating window is drawn over the tiles, so it hears the press
before a boundary line behind it, and without the modifier the press is the client's, exactly
as before.

**The grab writes the frame's rectangle and lays the screen out again**, which is the same
contract a boundary drag has with a ratio (D150): a scene node moved by hand would be undone by
the next layout pass, because a floating frame's rectangle *is* where the window is.  The
rectangle is clamped inside the region -- dragging a window past an edge stops its far edge at
the region's rather than losing it -- and no side may go below `+FLOATING-MINIMUM-SIZE+` (64),
which is the point where a window has no title area left to grab.  There is nothing to commit
on release and nothing in the state file, so a restart cascades the window again, as D156
already said.

**The first rectangle is the client's own size.**  `WINDOW-PREFERRED-SIZE` reads the surface's
committed buffer and bounds it by the toplevel's `min`/`max` size hints, so a dialog opens at
the size its author chose instead of two thirds of the screen; a client with no buffer yet
still gets the cascade's two thirds.  That moved one thing in D156: the cascade counts
*floating* frames only, so the first floating window in a group is at the region's corner
rather than 32 pixels in, and the second is offset from the first.

**A client's own request ends as its rectangle.**  A client-side-decorated window is moved by
its own title bar through `xdg_toplevel.move`, and resized through `xdg_toplevel.resize`; the
framework runs both as move and resize grabs on the scene node.  `GRAB-ENDED` now writes the
node's position (and, for a resize, the size the drag asked for) back into the floating frame,
so a Firefox or GTK window does not snap to where it was the next time anything is laid out.  A
tiled window is not in a floating frame, so nothing is written and the layout pass puts it back
where the arrangement says -- which is the tiling answer, and it is tested.

The write-back is an `:after` method on the framework's `MOVE-GRAB` and `RESIZE-GRAB`, which are
shared with tinywl and the framework's own tests, so it runs only when the grab's owner is a
`RATTOON-COMPOSITOR`.  Without that guard the framework suite and tinywl's move tests fail with
"no method for `COMPOSITOR-OUTPUTS`"; a method on another system's class is a method on that
class everywhere, not only in the image that defined it.

**Not done.**  No resize cursor over a floating window's edge (the pointer does not change
shape), which the boundary drag lacks too; no keyboard move or resize; no snapping to region
edges or to other windows; a window cannot be dragged into another group or onto another output
(nothing binds the overview, and there is no `(output ...)` section); the rectangle is a scene
node position, so a client-side-decorated window's geometry offset is not modelled, which was
already true of `PLACE-WINDOW`; and nothing here has met a real pointer, a real client or a
second output -- every claim is a headless compositor with faked toplevels and injected events.

**Amended by D342.** The drag behaviour is unchanged; there is no session state file at all, so a restart rebuilds everything from configuration (D342).
