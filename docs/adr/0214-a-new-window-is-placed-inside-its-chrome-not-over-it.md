# D214 — A new window is placed inside its chrome, not over it

**What broke.**  Launch a terminal: it has the active border and rounded corners.  Launch a
second: the first turns inactive as it should, and the second has **no border and square
corners** -- and it stayed that way.  Both windows drew their own header bar (kitty
negotiates client-side decorations), so what was missing was the compositor's border, not
the bar.

**Why.**  The border and the bar are the client's *inset*: `apply-workspace-layout` asks
`FRAME-DRAWING-DECORATION` for the content rectangle before placing the client.  A frame
created by `WORKSPACE-ADD-WINDOW` starts with no decoration -- the `frame` class's
`decoration` slot initialises to NIL -- and `FRAME-DRAWING-DECORATION` falls back to
`+plain-decoration+` (no border, no radius, no bar) until something resolves it.  What
resolves it is `SYNC-DECORATIONS`, and `APPLY-LAYOUT` runs the layout **first** and the
decorations after:

```
(dolist (output ...) (dolist (region ...) (region-apply-layout region)))
(sync-decorations compositor)
```

So the new client was given the whole frame rectangle, the chrome nodes were drawn
afterwards *around* it, and the client -- painted over them -- covered the border.  The
window was geometrically inside a frame that had a border; the border was simply hidden
under it.  Nothing repaired it later, because `SYNC-DECORATIONS` had already set the
frame's decoration and every later layout used it: the damage was done in the one pass
where the two disagreed.  That is also why the *first* window looked right: the second
window's map ran a layout for the whole screen, which re-placed the first window with its
decoration now resolved.  Each window heals the previous one, and the newest one is always
broken -- which is exactly the screenshot.

**The fix.**  `ASSIGN-CLIENT` resolves the decoration of the frame the client landed in
before the layout at the end of the same call:

```lisp
(let ((landed (workspace-frame-of group client)))
  (when landed
    (setf (frame-decoration landed) (decoration-for-window client compositor))))
```

`SYNC-DECORATIONS` sets the same value again a moment later, so the two cannot disagree;
doing it here is what makes the *first* pass right.  A rule's overrides come with it,
because `DECORATION-FOR-WINDOW` is the same function the sync uses.

**Evidence.** `a-new-window-is-placed-inside-its-chrome-at-once` in
`wayland.test.rattoon`: with a two-pixel border and no bar, a fake window's frame answers
`:bar :never` and border 2 *before any explicit layout*, and the client's node sits at
(2, 2) rather than (0, 0).  Live, in a headless session at 1000x600 with the shipped
configuration and two `kitty` clients spawned through the eval channel: the second window
now wears the active blue border with its rounded corner, where it previously had none and
the first had already turned inactive.  Suite: 43 suites / 1358 tests green.

**Not in this slice.**  Empty frames (a slot a user split but has not launched into) still
get their decoration from the sync pass rather than at creation; nothing covers their
chrome so nothing is hidden, but a frame drawn between the two passes would be plain.  Nor
is the ordering of layout-then-chrome changed: the layout genuinely needs the decoration
first, and both places now resolve it, which is cheaper than reversing two passes that
depend on each other.
