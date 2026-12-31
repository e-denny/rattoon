# D150 — Super and the left button drag a region boundary; a frame split is not a drag

**Date:** 2026-12-03
**Status:** implemented and tested (**775 tests, 0 failed** overall; 7 new: six on a live
headless compositor with injected pointer events, one that a configuration may bind the
cancel command).
**Slice:** the pointer gesture for the one boundary in the model

A split screen was reachable only from the REPL: `SPLIT-REGION` made two regions and
`REGION-RESIZE` moved the line, and neither had a mouse.  The framework already has what
the gesture needs -- grabs are objects, `ON-POINTER-BUTTON` is a generic dispatched on the
compositor so a policy sees a press before the client does, and a grab receives motion
already clamped to the output -- so the work was deciding *which* line a press means and
what a drag writes into the model.

**The boundary is the model's, not a layout's.**  A region split decides the rectangle a
region's layout is handed, so every policy respects it: dragging the line between a
dwindle half and a floating half narrows both, and each keeps dividing its own rectangle
by its own rule.  A frame split is different in kind.  It is an arrangement *inside* one
group, and whether it means anything is the policy's answer -- dwindle divides by it,
master/stack and floating tile by position and ignore it.  A drag on a line most policies
would ignore is not a feature; it is a control that does nothing.  Giving layouts a fourth
question ("where may I be dragged?") is the honest way to bring frame boundaries into the
gesture, and that question belongs with the protocol, not before it.  So this slice drags
region splits and says so.

**A modifier is required because a split has no gap.**  D143 says a division of the screen
has no gap between its sides; the gap between frames is a layout's business.  That makes a
region boundary a line at the edge of a client's rectangle rather than a strip of empty
space, so a bare press near it is the client's press, and a compositor that quietly took
those would be a compositor whose windows cannot be clicked at their edges.  The gesture is
therefore Super and the left button within five pixels of the line -- Super because the
default bindings use Alt for walking windows and groups, and a pointer gesture should not
share a modifier with the keys.

**The drag writes a ratio, and the arithmetic does the rest.**  `SPLIT-RECTS` already turns
a direction and a ratio into two rectangles, and `REGION-RESIZE` gives every child its
share; so the grab sets `REGION-SPLIT-RATIO` from the pointer's position along the split's
axis and resizes the split in place.  A ratio rather than pixel widths is what keeps the
proportions when the output changes size, which is the same reason the model stores one.
The pointer's distance from the line at the press is remembered, so a press five pixels off
does not jump the line five pixels on the first motion, and the ratio is clamped to 0.05 to
0.95 -- the range a split may be made with -- so a drag past the edge stops at a sliver
rather than turning a region inside out.  The nearest boundary within tolerance wins, which
is how a press in the corner where an outer and an inner division meet moves the inner one.

**The ratio does not outlive the arrangement.**  It is not written to the state file: a
region tree is configuration (D143), and where a person put a boundary belongs to the
arrangement the file describes, not to the session.  A restart rebuilds the tree from the
file; a reload does too.  Persisting a dragged ratio would make the state file describe
structure, which is the thing D143 decided it must not.

**Cancelling is a command, not Escape by default.**  The framework's rule is that Escape
ends a grab only when the compositor binds it, and binding Escape globally would take it
from every client that uses it (editors, games, pagers).  So `(end-grab)` exists as a
command, ends any grab rather than only a boundary drag -- cancelling the mouse is what a
person means -- and the default bindings leave it unbound: a user who wants
`(bind "Super+Escape" (end-grab))` can have it.

**Not done.**  No drag on a frame split (see above: it needs the protocol question); no
resize cursor while the pointer is over a boundary, so the gesture has no visual hint; the
modifier and the tolerance are not configurable, because there is no section for pointer
gestures yet; and none of it has been tried with a real pointer device -- the tests inject
events into a headless session, which proves the model arithmetic and the grab's lifetime
but not the feel.

**Amended by D342.** The region boundary drag and region splits were removed; the layout-boundary drag for frame splits, master ratio and column width remains (D151, D152, D342).
