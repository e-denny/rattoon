# D156 — A floating frame sits outside the group's tiled tree, so a window can float over the tiles

**Date:** 2026-12-03
**Status:** implemented and tested (**810 tests, 0 failed** overall; 8 new: six on the model and
one on moving a client between frames, which this needed).
**Slice:** the `:float` half of window rules (D157), which needed somewhere to put the window

The six layouts were whole-group policies, so "floating" meant a region or a group running the
`floating` layout.  A rule that floats one window out of a tiling group had nothing to point at:
there was no object meaning "this client is not in the arrangement".  The frame is that object,
and the smallest honest way to say it is a frame the layout never sees.

**A floating frame is a frame of the group that is not in its tree.**  The group keeps a second
list, `WORKSPACE-FLOATING-FRAMES`, beside the frame tree.  The tree is what
`LAYOUT-FRAME-RECTS` divides, so every policy -- including a user's, defined in an
initialisation file -- is untouched: no policy has to know that floating frames exist, and none
can accidentally place one.  A floating frame keeps its own rectangle in the frame's existing
`RECT` slot, the same slot a floating layout uses, and is cascaded from the region's corner
when it has none yet.  The alternative design -- a flag on a frame inside the tree -- would have
had to teach all six policies to skip it, including dwindle, which recurses over splits; a
second list costs the model four functions and keeps the protocol at three questions (D148).

**What the model answers with it.**  `WORKSPACE-WINDOWS` and `WORKSPACE-SHOWN-WINDOWS` report
the floating clients after the tiled ones, so the overview, the single-display rule's
`CLIENT-SLOTS`, group pruning, group removal and saving a group's contents all see a floating
client without changes.  `WORKSPACE-FRAME-OF` finds a floating frame like a tiled one, so
focusing, rotating tabs and tab counts work.  `WORKSPACE-FRAME-RECTS` appends the floating
frames after the layout's rectangles -- clamped inside the region, cascaded by a 32-pixel step
so two of them are not exactly on top of each other -- so `APPLY-WORKSPACE-LAYOUT`, the
overview, and anything else that walks frame rectangles sees the floating window at its own
place.  `WORKSPACE-TILED-FRAMES` is what a split targets, so splitting a group never reaches
into the floating list.

**A client is in one frame of a group.**  The floating list made a latent gap in
`ASSIGN-CLIENT` visible: dropping a client into a frame of the group it was already in added it
there and left it in the frame it came from, so a frame move produced a client in two stacks.
A move now removes the client from the frame it was in, and a frame that empties goes as it
would have if the client had closed -- the same rule for a tiled and a floating frame
(`WORKSPACE-FORGET-EMPTY-FRAME`).  This matters for D157 because a rule floats a *new*
window, but an overview drop into a floating frame is the same move.

**A floating window takes the keyboard but not the launch slot.**  Focus is one question and
"where does the next tiled client go" is another, and the second must not follow a dialog into
the middle of the screen.  `WORKSPACE-NOTE-FOCUS` sets the focused client always and the target
frame only when that client is tiled.  This is what keeps a `:SINGLE` display -- monocle --
showing the tile the user was in while the dialog floats above it, rather than jumping to
whichever frame happens to be first.

**A floating frame is made for one client.**  Removing the last client of a floating frame
removes the frame, because there is no slot to keep; a tiled frame keeps one empty frame per
group for the next launch (D144).  A client added to a group it is already in stays where it is
even with `:float` -- moving a window out of the arrangement it was tiled in is a different
request, and none of this session's commands asks for it.

**Not done.**  Nothing moves or resizes a floating window yet (no drag, no binding, no
`frame-rect` command), and a floating client's size request is the frame's rectangle rather than
its own preferred size, so a dialog is the cascade's size until a resize binding exists.  A
floating frame is lost when a configuration installs a new region tree, because the client
carry-over is by group name and nothing carries the floating placement (D149).  No test drives
a real client through it; every claim is the model's arithmetic and a headless compositor.

**Amended by D342.** The floating frame still sits outside the workspace's tiled tree; a reload no longer replaces a region tree and leaves workspace objects in place.
