# D143 — A layout occupies a region, not a screen

**Date:** 2026-12-03
**Status:** implemented in the model and wired into the compositor, tested; no interactive
resize and no rendering of the split.
**Slice:** where a layout is allowed to run

A lap of the layout code assumed the rectangle it was handed was the output.  It is not:
on an ultra-wide screen a user wants a dwindle arrangement on the left and floating windows
on the right, side by side, at the same time.  A layout therefore belongs to a **region**,
and an output's area is a tree of regions:

- a **region** is a rectangle with its own grouping model (`:DESKTOPS` or `:TAGS`, D142),
  its own ordered set of groups, exactly one selected group, and its own layout;
- a **region split** divides a rectangle between two of those, by direction and ratio, and
  is itself a region for the purpose of its parent.

Everything that used to take `(width height)` now takes `(x y width height)`, and the one
function that draws a frame of the model -- `apply-layout` -- walks the *leaves*: one
`REGION-APPLY-LAYOUT` per leaf, each with its own layout and its own selection.

Two rules make splitting honest.  The **split has no gap**: a gap is what a layout puts
between the frames it tiles, not what the screen puts between two independent arrangements,
so the two are not the same number and are not allowed to pretend to be.  And **the new
side gets a copy of the group names**, empty, because a binding that says "group 3" must
find a group 3 on whichever side of the split has the focus; a side with no groups would
make half the keyboard unbound.

Resizing is through the split: a split divides its own rectangle again among its children
when it is resized, so a nested window whose parent shrinks re-lays both halves without any
other bookkeeping, and a nested split cannot outlive its parent's rectangle.

**Not done.**  Splitting is a command (`SPLIT-REGION`) and a model operation, not yet a
mouse drag on the boundary: there is no pointer grab that moves a layout edge, no rule that
places a new window in a named region, and no configuration section that describes a split.
The split is not remembered in the state file either -- a restart gives back one region --
because the state file (D138) records selections, and a region tree is structure that
belongs to the configuration, which is a phase-6 item.

**Superseded by D342.** The region tree and splits were removed; a workspace owns exactly one layout and its output area directly.
