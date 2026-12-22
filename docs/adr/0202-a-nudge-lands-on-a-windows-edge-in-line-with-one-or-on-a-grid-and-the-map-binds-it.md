# D202 — A nudge lands on a window's edge, in line with one, or on a grid, and the map binds it

**Date:** 2026-12-07
**Status:** implemented and tested (**1338 tests, 0 failed** overall; 4 new tests on the lines a
nudge may land on, plus the configuration dialect's `:grid` checks and one more row of the
shipped map's own test).
**Slice:** the phase-6 roadmap's next Layouts item, "snapping a floating window to another
window's edge or to a grid, and a default key" (D160 had left both open).

D160 made a key nudge a floating window and land it flush against the region's edge, and said
in its own "Not done" that snapping was to the region's edges only and that no default
bindings existed.  A window in the middle of a screen is the case that was left: the lines a
person means are the windows already there, and a key that can only find the screen's edge is
a key that still needs a pointer.

**One question, answered by a list of lines.**  `SNAP-EDGE` asks where one edge of the moving
rectangle lands.  The lines it may land on are the region's matching edge; every other frame's
edges in the same group, both flush against it and in line with it; and, when a binding names
one, the lines of a grid measured from the region's origin.  A tiled frame's rectangle comes
from the same `WORKSPACE-FRAME-RECTS` the layout draws with, and a floating frame's from its
own remembered rectangle, so the lines are where the pixels are rather than a second idea of
where the windows are.  The frame being moved is left out: a window cannot snap to the place
it already is.

**Flush, and in line.**  A window moving right meets a neighbour with its right edge at the
neighbour's left; a window further along has its right edge at the neighbour's right.  Both
read as "in line with that one" to a person, so both are candidates rather than only the
collision.  The same reading on the other axis gives the top and bottom, and the nearest
candidate wins, so a narrow window beside a wide one lines up its far edge instead of stopping
short of the flush one it was never going to touch.

**The grid is opt-in.**  `MOVE-FLOATING` and `RESIZE-FLOATING` take `:grid`, a whole number of
pixels, and the default is no grid.  That is not timidity: the registered nudge step is eight
pixels and a window's size is whatever its client asked for, so a moving edge is generally
off any grid line, and a default grid would quietly turn a step of 40 into 42 whenever a line
was within tolerance.  A binding that wants a grid says so -- `(move-floating :left :grid 16)`
-- and the nudge keeps D160's exact-step reading otherwise.  A window's edge and the region's
edge are tried first and the grid only when neither is within reach, because the requirement
is that a window near another window lands aligned with it, not that it lands on the grid
first.

**Nearer than before, not merely near.**  D160's rule was that the edge must have come nearer
to the region's edge, which is what stops a window that touched an edge being unable to leave
it: a step away lands exactly one tolerance out and a bare distance test would pull it back.
That rule is now stated on absolute distances and applies to every line, so it reads the same
for a neighbour's edge and for a grid line.  Two consequences are deliberate.  A line the nudge
crossed still counts, because snapping *through* a line should land on it rather than just
short; the region's edge never exposed this because the move clamps at it.  And a resize that
moves an edge off a line it was already on is not pulled back, which is the same stickiness
rule read the other way.

**A snapped resize may not undo the clamp.**  A resize already stops at the smallest window
and at the region's edge, so a candidate line that would make the rectangle smaller than
`+FLOATING-MINIMUM-SIZE+` or push it outside the region is not taken; the resize's answer
stands.  A move is translated as a whole and then clamped into the region again, so a grid
line a pixel past the screen's edge cannot carry the window off it.

**A bug this slice found.**  The first version had `SNAP-EDGE` answer the edge's current
coordinate when no line was found and the callers compare the answer with the coordinate to
decide whether anything snapped.  That is wrong exactly when a line is where the edge already
is: the comparison read it as "nothing found", and the grid was then tried and won.  The test
that failed was a neighbour whose left edge sat exactly under the moving window's right edge
after the step -- the simplest possible flush snap.  `NEAREST-REACHED-LINE` now answers NIL
when nothing is near, which is a state no coordinate can be mistaken for.

**The default keys.**  `rattoon/config/init.lisp` now binds `Super+Alt` and an arrow to
`(move-floating :direction ...)` and the same with Shift to `(resize-floating :direction ...)`.
Super with an arrow already swap-moves the tiled window and Super+Ctrl moves the master
divider, so Super and Alt together is the pair that was left; the built-in Alt map uses Alt
alone and is untouched.  D160 declined to guess these; the roadmap item asks for them, so this
is the answer to that taste question rather than a reversal of the reasoning.

**Pointer drags still do not snap.**  D160's reason holds: a continuous gesture that jumps
fights the hand, and a discrete one that lands helps it.  The snapping is the key's, and the
shipped map now presents it as such.  A drag that ends near a neighbour is where the person
put it.

**The docs.**  §5.6's keyboard paragraph says what a nudge may land on and that a window's
edge beats the grid, the binding example adds `:grid`, the default-map table gains the two
Super+Alt rows, the sentence that told a user to bind the nudge themselves is replaced, and the
"What does not" list no longer claims snapping to a window's edge, a grid or a default nudge
key is missing.  `docs/roadmap.md` ticks the item.

**Evidence.**  Four new tests in the rattoon suite: a nudge lands flush against a neighbour; a
narrow neighbour makes the moving window line up with its far edge; a grid line is taken when
the binding asks for one and loses to a nearer neighbour's edge; a resize lands its moving edge
flush against a neighbour.  The configuration dialect accepts `:grid` as a whole number or
NIL and refuses zero, negative and fractional steps (three new refusals), and the shipped map's
test asserts `("MOVE-FLOATING" :left)` for Super+Alt+Left and
`("RESIZE-FLOATING" :left)` for Super+Alt+Shift+Left.  Suite: 43 suites / 1338 tests green;
loads and purity green.

**Not in this slice.**  Snapping during a pointer drag or to a window in another group or
region; a grid that is a session setting rather than a binding's argument; snapping a floating
window's origin and its far edge at once (a window whose size is not a multiple of the grid
cannot have both); and key repeat or acceleration.  Nothing here has met a real pointer, a
real client or a card.
