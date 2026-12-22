# D144 — A frame is a stack, and an empty frame is a slot

**Date:** 2026-12-03
**Status:** implemented in the model and the scene placement, tested.
**Slice:** what a window container is

A window container is a **frame**: a stack of clients in layout order with one of them
shown.  One client is the ordinary case; two or more is a tab group, where the shown index
is the visible tab and rotating it is the whole of tab switching.  Zero clients is a **slot**:
an empty frame is a real, first-class thing, not an absence.

That last case is the point.  A user who wants to prepare a workspace before launching
anything splits an empty frame into two, splits one of those again, and chooses which slot
the first client should fill; the client lands there instead of wherever the layout would
have put it.  The mechanism is a target frame on the group: focusing an empty frame makes it
the target, adding a client fills the target if it is empty, and the group's only frame is
filled rather than left beside an empty one when the group is still new.

Where a client goes when there is no target is the **layout's** answer, not a global rule:

- `:COLUMN` (master and stack, the default) appends a new frame in layout order, so N
  clients are N tiles;
- `:SPLIT` (dwindle) divides the focused frame's space with the newcomer, alternating the
  axis each time, so the tree the user sees is the tree the layout draws;
- `:FLOAT` (floating) gives the newcomer its own rectangle, cascaded so it is not exactly
  on top of the last one.

The frame tree is the structure and the layout is the geometry: master and stack flattens
the leaves and tiles them, so a hand-made split does not survive a switch to it; dwindle
reads the tree, so dragging a boundary and switching to dwindle are the same thing.  That
asymmetry is stated rather than hidden, because the alternative -- one structure that both
layouts honour -- would make every tiling layout carry a split tree it does not use.

Pruning follows from "empty is a slot": a frame left empty by a client closing is removed
unless it is the group's only frame, so closing a window gives its space back, and a group
always has somewhere to put the next client.

**Not done.**  No title bars, no drag-to-tab, no per-tab size, no "join this frame"
binding: tabbing into a frame is `(workspace-add-window group client :frame frame)`, which
is what a binding or a drop will call.  Tab rotation is a function (`ROTATE-FRAME`), not a
default key: the framework's Alt+Tab switcher already exists (D20), and which frames are
tabbed is the user's structure rather than a policy this file can guess.
