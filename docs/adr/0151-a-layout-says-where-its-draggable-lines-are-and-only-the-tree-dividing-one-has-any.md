# D151 — A layout says where its draggable lines are, and only the tree-dividing one has any

**Date:** 2026-12-03
**Status:** implemented and tested (**780 tests, 0 failed** overall; 5 new: three on the
protocol arithmetic -- the line, the gap, the policy with no lines -- and two on a live
headless compositor with injected pointer events).
**Slice:** the fourth layout question, and the dwindle lines it makes draggable

D150 shipped the region boundary and recorded the frame boundary as not done, for a stated
reason: a frame split is an arrangement inside one group, and only a policy that divides by
the tree reads it, so a compositor that dragged the line *it* computed would be inventing a
control the drawing never had.  The way out is not to guess the line but to ask the policy,
which is a fourth question in the protocol D148 set up.

**The question is data, not a grab.**  `LAYOUT-BOUNDARIES` is handed the group and the
region rectangle and returns a list of plists:
`(:KIND :FRAME-SPLIT :TARGET SPLIT :AXIS :X :ORIGIN N :EXTENT N :POSITION N :START N
:LENGTH N)`.  AXIS and POSITION say where the line is, START and LENGTH how far it runs --
that is the hit test -- and ORIGIN and EXTENT are the span whose fraction is the value a
drag writes.  KIND and TARGET say what writing means, which the compositor's drag code
decides: it has two kinds today (`:REGION-SPLIT` resizes the tree, `:FRAME-SPLIT` records a
ratio and lets the layout recompute).  A policy therefore answers with numbers, defines no
grab, and never sees a pointer; the grab stays one class in `drag.lisp` because a drag is
the compositor's policy, not a policy's.

**The default is none, and that is the point.**  `LAYOUT-BOUNDARIES` has a method on
`LAYOUT` that returns NIL.  A policy that tiles by position has no lines, and dragging one
would be a control that does nothing: master/stack's column boundary is a consequence of
`:master-count` and `:master-ratio`, not a split a user made.  So a press on that boundary
is the client's press, exactly as before.  The gesture is offered where it can be honoured,
which is a property of the design rather than a limitation of the hand.

**Dwindle answers by walking the tree the way its drawing walks it.**  The margin is applied
once at the region's edge, each split takes its gap, and a nested split's rectangle comes
from the splits above it -- the same calls, in the same order, as
`LAYOUT-FRAME-RECTS`.  With a gap the line sits in the middle of it and a drag maps the
pointer across the split's space to the ratio, so the pointer and the line agree to within
half a gap; without one they agree exactly.  The line is taken from the first side's
rectangle rather than computed from the ratio a second time, so it lands where the frames
were actually drawn.

**Only dwindle, because the other two need a move first.**  Master/stack's divider would
write `MASTER-RATIO`, and scrolling's column edge would write `:column-width` -- but the
first lives on the layout object, which a region shares among its groups, so dragging it in
one group would move every group's divider.  The second already lives per group
(`WORKSPACE-LAYOUT-SETTING`), so it is the smaller of the two; both are the D148 rule
"per-group state belongs on the group" applied to a value that predates it.  Doing that move
is a design change to those policies, not a wire-up, so this slice stops at the policy that
is already correct and names the two that are next.

**Not done.**  No dragged master/stack or scrolling boundary (above); no resize cursor while
the pointer is over a line; the modifier and the tolerance are still not configurable; and
the gesture has only been driven by injected events, never by a real pointer.

**Amended by D342.** `LAYOUT-BOUNDARIES` is unchanged, and its lines now belong to the one workspace that owns the layout; the old region-boundary line was removed.
