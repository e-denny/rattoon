# D152 — A master ratio and a column width are the group's, and master/stack and scrolling have lines

**Date:** 2026-12-03
**Status:** implemented and tested (**785 tests, 0 failed** overall; 5 new and one rewritten:
three on the arithmetic -- the two per-group values, the master line, the scrolling line --
and two live drags; the rewritten one moves a press on a line-less policy to monocle).
**Slice:** the two remaining dragged boundaries, and the state move they needed

D151 stopped at dwindle and named the reason: master/stack's divider writes `MASTER-RATIO`,
and scrolling's writes `:COLUMN-WIDTH`, but the first lived on the layout object, which a
region shares among its groups, so dragging in one group would have moved every group's
divider.  This is the move D148 already prescribed -- per-group state belongs on the group
-- applied to the two values that predate the rule.

**Settings first, the layout second.**  `MASTER-STACK-MASTER-COUNT` and
`MASTER-STACK-MASTER-RATIO` read `WORKSPACE-LAYOUT-SETTING` and fall back to the layout's
slot, which is what a group inherits when it has said nothing.  That keeps
`(layout :default :master :master-count 2 :master-ratio 0.6)` meaning "this is the rule for
groups that have not been changed" rather than "this is the only value", and it makes a
dragged divider, a REPL `SETF`, and a future binding the same write.  `LAYOUT-RECTANGLES`
still takes the layout's values, because it answers a question about a rectangle and a
count, not about a group -- which is exactly why the group-aware path is
`LAYOUT-FRAME-RECTS`.

**A line exists when the arrangement is divided.**  Master/stack has a line only when there
is a stack: with no stack the master column is the whole width, and the edge of the region
is not a division between two windows.  The position is computed with the same arithmetic
the drawing uses, including the group's own count and ratio, and with a gap the line sits in
the middle of it.  Scrolling has a line at the focused column's right edge, and only when a
second column exists: the strip is scrolled so the focused column starts at the region's
left edge, so its right edge is the first line a pointer can mean.  Both answer `NIL` when
there is nothing to divide, so a press there stays the client's -- the same rule D151 set.

**Two kinds of value, two kinds of mapping.**  A ratio is a fraction of a span the boundary
carries (`:ORIGIN`, `:EXTENT`), which serves a region split, a frame split and a master
column.  A scrolling column is a width in pixels, so its kind maps the pointer directly to
`COORDINATE - ORIGIN` and clamps the way `ADJUST-COLUMN-WIDTH` does -- a tenth of the region
at the small end, the region at the large end.  A master ratio is clamped to 0.1 and 0.9,
the range the constructor accepts, so a drag cannot put the layout in a state a
configuration could not ask for.  The master ratio and the column width are written as the
group's settings, never on the layout object; a region split still resizes its tree and a
frame split still records a ratio for the layout to recompute.

**Not done.**  No keyboard commands for the two new values (a "widen master" / "narrow
column" binding would need a command form whose argument is a delta, and the command schema
has no numeric argument type yet); no drag for `MASTER-COUNT`, which is a discrete count
rather than a line; no per-group `SHARE` for a scrolling group that was configured without
a width; still no resize cursor while the pointer is over a line, and no real pointer device
has driven any of it.

**Amended by D342.** Master ratio/count and column width are per-workspace settings; each workspace owns its layout object, so the region-shared-layout premise is obsolete.
