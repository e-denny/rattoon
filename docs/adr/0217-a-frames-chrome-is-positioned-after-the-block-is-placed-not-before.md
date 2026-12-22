# D217 — A frame's chrome is positioned after the block is placed, not before

**What was wrong.**  The first time a frame's decoration was ever drawn, its background
and its border were put at the output's origin.  `SYNC-FRAME-DECORATION` wrote both
rectangles and *then* called `PLACE-DECORATION-NODES`, which exists to put the block
beneath the frame's shown client -- and a placement moves its nodes, to the anchor, which
for a frame with no client is (0, 0) at the bottom of the stack.  So the two shapes kept
the size they had been given and lost the position: an empty group shown for the first
time drew its frame's background and border at the top-left corner of the screen, one
size too big for the corner, until the next layout moved them.  The function's own
comment says "the block has to be placed before anything is positioned"; the code did the
opposite.

**The fix.**  The order is what the comment says.  The tab text nodes are created first
(placement moves them), then the block is placed, and only then are the background, the
border, the tabs, the accent and the title positioned.  A frame that is drawn again, the
common case, creates nothing and skips the placement, so nothing changes for it.

**Evidence.**  `a-group-drawn-for-the-first-time-puts-its-frame-at-the-margin` in
`wayland.test.rattoon`: a session with `(gaps :width 8 :margin 12)`, a four-pixel border
and an empty group 2 that has never been on screen; after the switch, the border's pixel
is at x = 12 and nothing of the frame is at the output's origin.  Live, the same
empty-workspace drawing shows the frame at (8, 8, 1879, 2061) in the scene's draw list
instead of (0, 0, 1879, 2061).  Suite: 43 suites / 1361 tests green.
