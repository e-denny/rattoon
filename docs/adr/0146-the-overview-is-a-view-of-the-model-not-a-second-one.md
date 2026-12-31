# D146 — The overview is a view of the model, not a second one

**Date:** 2026-12-03
**Status:** implemented as data and commands, tested; not rendered.
**Slice:** seeing everything at once, and dragging between layouts

An overview shows every window of every group of every region at once, and lets a user
click one, drag it somewhere, or close it.  The temptation is a second structure -- a
per-region thumbnail list, a shadow index of "all windows" -- and then the work of keeping
it equal to the model.  There is no second structure.  `OVERVIEW` walks the outputs, the
regions, their groups and their frames, and for each group runs the same
`WORKSPACE-FRAME-RECTS` the screen uses, inside the region's rectangle; the result is a list
of entries (client, region, group, frame, rectangle, displayed).  Nothing is stored, so
nothing can be stale, and a group that is not selected still reports where its clients would
be -- which is what makes the overview an overview rather than a screenshot.

Two consequences fall out.  A client that belongs to two tags has two entries with two
different rectangles, and exactly one of them is the displayed one: the overview is where the
multiplicity of tags becomes visible instead of confusing.  And an **empty frame** appears in
`OVERVIEW-FRAMES` although no entry in `OVERVIEW` mentions it, because an empty frame is
exactly the drop target a user is looking for (D144).

The three operations are the existing ones, not new ones: selecting an entry is
`REGION-SELECT` + `WORKSPACE-FOCUS-WINDOW` + `apply-layout`, dragging is `MOVE-CLIENT` (that
is, `ASSIGN-CLIENT`, D145), and closing is `xdg_toplevel.close`.  A drag from a dwindle half
to a floating half is therefore a membership change under the single-display rule, which is
the only way it could be safe with tags: the client leaves the groups it may no longer be in,
and it cannot be in two layouts at once.

The cost is arithmetic: every `OVERVIEW` call lays out every group, selected or not.  With
tens of groups that is microseconds of integer arithmetic on the model, and it is the same
function that draws the screen, so the overview cannot disagree with the screen about where a
window is.  If a session ever has thousands of frames, the fix is a rect cache inside
`WORKSPACE-FRAME-RECTS`, not a parallel index.

**Not done.**  No thumbnails and no animation: this slice is the model and the commands, and
the visual overview needs a scene pass that renders each client into its entry's rectangle.
No keyboard navigation of the overview, no drop indicators, no "close all in this group".

**Amended by D342.** The overview still stores nothing and now walks outputs and workspaces directly instead of regions and groups; `OVERVIEW-MOVE` takes a workspace.
