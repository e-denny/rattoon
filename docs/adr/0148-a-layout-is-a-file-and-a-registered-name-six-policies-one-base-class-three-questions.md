# D148 — A layout is a file and a registered name: six policies, one base class, three questions

**Date:** 2026-12-03
**Status:** implemented and tested: six built-in policies, each in its own file, a
registry, and a test policy registered the way a user's would be (**741 tests, 0 failed**
overall; 23 new across D147 and D148).
**Slice:** the layouts a compositor ships with, and how a person adds one

The layout code was one file that grew a class per policy, and the configuration knew
their names in a list.  That is fine for two policies and wrong for six plus whatever a
user writes.  Two changes, and they are the same argument: a policy is a unit, and the
image should be its own list.

**A layout answers three questions, not one.**  Geometry was the only answer, which made
"tabbed" and "stacking" and "monocle" impossible to express: they differ not in where
frames go but in whether the group's other clients are shown.

- `LAYOUT-FRAME-RECTS` -- where each frame goes, as a rectangle per frame, given the
  group (not just its tree) so a policy can read the focused client and the group's own
  settings.
- `LAYOUT-INSERTION` -- where a new client's frame goes: `:COLUMN` appends, `:SPLIT`
  divides the focused frame (dwindle), `:FLOAT` cascades, `:SCROLL` adds a column at the
  right.
- `LAYOUT-DISPLAY` -- which clients of the group are on screen: `:FRAME` one per frame,
  `:STACK` every client of every frame (a pile), `:SINGLE` only the focused frame (a
  monocle).

The defaults are the common case (`:COLUMN`, `:FRAME`), so a policy that only tiles
implements one generic function and is finished.  The per-group state a policy needs
belongs on the group (`WORKSPACE-LAYOUT-SETTING`), not on the layout object, because a
region's layout object is shared by its groups: a scrolling group's column width is a
property of that group, and widening it must not widen every group on the screen.

**Six policies, one file each.**  `master-stack`, `dwindle`, `floating`, `scrolling`
(niri's columns, scrolled so the focused column is at the left edge), `monocle` (one
window, the group's frames behind it), and `stacking` (sway's stacking / ion3's tabbed:
every frame the region's size, stepped down so the pile is visible, every client
displayed; `:tabbed` is the same policy under sway's name).  Each file registers itself
with `DEFINE-LAYOUT`, so `src/layouts/` is the only place the built-in set is listed and
the asd component list is the only place the files are.

**The registry is what a configuration names.**  `*LAYOUT-TYPES*` was a `defparameter`
and `LAYOUT-FROM-SPEC` was an `ecase`; now `LAYOUT-TYPES` reads the registry and
`MAKE-LAYOUT` looks the policy up, so `(layout :default :scrolling :column-width 900)` and
a user's `(define-layout :centred ...)` are the same kind of name.  The schema's option
list stays shared and a policy reads the keys it knows, because a per-policy key list
would make switching type mean editing the keys as well.

**Not done.**  No mouse drag on a frame boundary (only `REGION-RESIZE` and
`SPLIT-REGION` as commands), no animations or transitions between layouts, and the
scrolling policy has no "consume into this column" / "expel from this column" yet -- its
columns are created, they are not merged.  A user's policy has the same status as a
built-in one and no more.

**Amended by D342.** The layout registry and its questions are unchanged, but each workspace owns one layout and `SPLIT-REGION` is gone with the region tree (D342).
