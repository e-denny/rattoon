# D161 — The overview draws every group of every region as a tile, and a press on one chooses it

**Date:** 2026-12-03
**Status:** implemented and tested (**869 tests, 0 failed** overall; 17 new: fifteen on the grid,
the pictures, the pixels and what a key, click, drag and close box do, one on the command
dialect, one on the scene's draw list).
**Slice:** the rendered overview, chosen from the candidates the handoff recorded.

D146 made the overview a computed view and a set of commands, and left the screen alone.  This
is the screen: a modal overlay that draws every group of every region as a tile, with each
group's own arrangement scaled into its tile, a snapshot of each frame's window, and the keys
and pointer acting on what is drawn.  The shape is the **grid of every group** rather than a
picture of the current screen, because the reason to open an overview is to reach a group that
is not on screen -- a region's other group, or the other side of a split -- and a view of only
the selected groups would be a picture of what the person is already looking at.

**Nothing is stored, and the tiles are the model's answer computed now.**  `OVERVIEW-LAYOUT`
walks the outputs, the leaves of each region tree and each region's groups, and calls the same
`WORKSPACE-FRAME-RECTS` the screen uses for every group, selected or not.  Two pure functions
do the arithmetic that is new: `OVERVIEW-GRID` picks the columns and rows from the tile count
and the screen's shape -- rounded from the screen's aspect, then nudged by one when a
neighbouring count divides the tiles exactly, so nine groups are three by three rather than four
by three with three holes -- and `OVERVIEW-FIT` gives the scale and offset that put a region's
rectangle inside a tile without stretching it or blowing it up past its own size.  Both are
tested on numbers, because a grid is arithmetic and a wrong scale is invisible until it is a
pixel.

**A tile's picture is a snapshot taken once, when the overview opens.**  The reason is
cf.switcher's -- a client repaints when it likes, so a live thumbnail is either a panel that
repaints with it or a picture whose freshness depends on what else was damaged -- and there is
a second reason: a drag can carry a window to another tile, and the picture of it should be the
picture the person picked up.  The overlay's background is opaque, so the windows under it are
culled out of the frame rather than painted over, and no window policy learns that the overview
is up.

**The overlay is built once per opening and then only two rings move.**  Rebuilding the node
list on a keypress would change the draw list's order, and a changed order is a full repaint by
definition; so the tiles, labels, frame rectangles, pictures and close boxes are created in
`OVERVIEW-DRAW` and the selection and drop rings are two more nodes that `OVERVIEW-MOVE-
HIGHLIGHT` and `OVERVIEW-SHOW-DROP` move and resize.  The rings are drawn under the pictures,
inset by one pixel of frame border, which is why a selected window reads as outlined rather
than as tinted.

**It is modal through the framework's three seams, and it needed one export to use them.**  The
keyboard goes through `SWITCHER-KEY`, which the framework asks before a grab or a binding; the
pointer through `ON-POINTER-BUTTON` and `ON-POINTER-MOTION`, as `:AROUND` methods that hand the
event to the overview while it is up and call `next-method` otherwise.  `SWITCHER-KEY` was
imported into `cf` but not exported from it, so the seam could only be reached through the
backend package; exporting it is the framework change this slice needed, and it is the same
one-line fix D159 records for `ON-POINTER-MOTION`.  Everything else is rattoon's.

While the overview is up every key press is consumed, including the ones it does not use.  A
key that fell through would be typed into a client the person cannot see, and Alt+Tab would
draw the framework's switcher on top of the grid -- the two overlays share one overlay root, so
the second would erase the first.

**A press records, a release acts.**  Pressing a picture moves the ring to it and starts a
possible drag; releasing without moving chooses it (`OVERVIEW-SELECT`: show the group, focus the
tab, lay out, focus the keyboard), releasing on the background closes the overview, and
releasing on an empty frame chooses that frame as the next launch's slot.  Moving more than four
pixels with the button down makes it a drag, which draws the drop ring round the frame under
the pointer and, on release, calls `MOVE-CLIENT` -- so a drop across regions is a membership
change under the one-display rule (D145), and a drop on the window's own frame changes nothing.
A press on a close box asks the window to close through `xdg_toplevel.close`, and the overview
goes with it, because its pictures are snapshots of windows that no longer match.

**Keys.**  Tab and j/k (and Up/Down) walk every client, wrapping; h/l (and Left/Right) jump to
the next tile that has one, so a region's other group is one key away; Return chooses, `c`
closes the window under the ring, Escape hides the overview.  Stepping over empty tiles is
deliberate: a ring nothing happens to is worse than a ring that skipped.

**A framework bug the view found, which mattered beyond the view.**  The scene's draw-list
collector returned `NIL` for a node that was not visible instead of returning the items it had
already collected, so an invisible node silently discarded every item before it.  The overview
has one invisible node -- the drop ring, hidden until a drag starts -- and it took the sheet,
the tiles, the labels and the selection ring with it: the overlay drew frames and pictures on a
black screen.  The same bug applies to the desktop, because hiding a group hides its clients by
setting their nodes invisible: a hidden window in the middle of a group would drop the draw
items of the windows before it, and the damage diff would then never repaint them.  The fix is
one form: the accumulator is returned outside the visibility test.  A scene test now checks that
a hidden node in the middle of three visible ones leaves the other two drawn, and a rattoon test
reads a pixel of the painted overview so the overlay's drawing is not only a claim about nodes.

**A repair that the view exposed.**  `OVERVIEW-SELECT` selected a group with `REGION-SELECT` and
laid out, but selecting is not showing: the group that was on screen kept its windows visible,
so choosing an entry from another group left two groups drawn on one region.  It now hides the
old group and shows the new one, the same order `SWITCH-WORKSPACE` uses, and the click test
asserts the old group's window is hidden.

**Not done.**  No default binding: the built-in set stays small and the command ships as
`(bind "Super+o" (overview-toggle))`.  A frame with several clients draws only its shown tab --
no tab strip, so the extra members of a stack are choices on the keyboard but not visible ones.
Frames carry no titles, and the only text is a tile's region and group.  There is no drag ghost
(a ring says where it would land), no animation or fade, and no scrolling grid: more tiles than
fit make smaller tiles rather than a second page.  A client that closes while the overview is up
leaves a picture of itself behind until the overview is closed.  Tiles of every output share one
grid, so a second output's groups are not placed where that output is; nothing here has met a
second output, a real pointer or a card, and the pixels (as opposed to the nodes) are a gate's
business, not these tests'.

**Amended by D342.** The drawn overview's tiles are every workspace of every output rather than every group of every region; the interaction model is unchanged.
