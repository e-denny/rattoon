# D216 — Hiding a frame's chrome is a drawing, so it is recorded

**What was wrong.**  A workspace nobody had launched anything in showed a frame with a
title bar, at the geometry of a frame on another workspace, wearing that frame's active
colours and its client's title -- and the user was right that it was a copy of the frame
on the other workspace.  It was that frame's own scene nodes.

`CF:ON-SURFACE-COMMIT` redraws the bar of the frame the committing client is in, because
a title or an application id arrives with a commit and the bar is what says it.  The
redraw is `RESYNC-FRAME-DECORATION`, which repeats `SYNC-FRAME-DECORATION` with the
rectangle, the focus and the visibility the *last drawing* used -- the node record's RECT,
ACTIVE and VISIBLE slots.  `HIDE-FRAME-DECORATION` turned the nodes' own visibility off
and left those slots alone, so VISIBLE still said true from before the group was hidden.
A terminal renames itself with every prompt, so a commit from a window in a hidden group
was a matter of seconds: the record was read back as "visible", and the hidden frame's
background, border and old title were drawn again, over whatever the shown group had on
screen.  Nothing told them to go away until the next `SYNC-DECORATIONS` -- a workspace
switch, a layout change -- hidden them again, which is why the ghost came and went.

The geometry of the ghost is ws1's master frame to the pixel, its colours are the active
ones it had while it held the keyboard, and it was drawn *over* the empty group's frame
because a frame with no client inserts its block at the bottom of the stack.

**The fix.**  `HIDE-FRAME-DECORATION` records `(setf (frame-decoration-nodes-visible
nodes) nil)` as well as hiding the nodes.  VISIBLE is documented as "the values the last
drawing used", and a hidden block is not on the screen, so the record was simply wrong;
with it right, `RESYNC-FRAME-DECORATION` still updates the title nodes (cheap, and the
text is right when the group comes back) with `:visible nil`, which draws nothing.

The same slot is what `FRAME-TAB-AT` answers from, so hidden frames' tabs also stopped
being pressable, which they had been: a click on a tab of a group nobody is looking at
would have rotated it.

**Why not guard the commit instead.**  `CF:ON-SURFACE-COMMIT` could skip the resync when
the client is not displayed, and that would be a second rule beside the first: two places
deciding whether chrome is on screen.  The record is the one answer, and it is now kept
truthful.

**Evidence.**  `a-commit-in-a-hidden-group-does-not-bring-its-chrome-back` in
`wayland.test.rattoon`: a window on group 1 behind a green active border and a bar,
`SWITCH-WORKSPACE "2"`, then a title change and `CF:ON-SURFACE-COMMIT` on the group-1
window.  Before the fix the rendered pixel at (0,0) was the hidden frame's active border
and the hidden frame's background covered the shown group's; after it, both are the
shown group's inactive colours, and switching back still draws group 1's own chrome with
the title the client last committed.  Suite: 43 suites / 1361 tests green.
