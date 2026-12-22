# D227 — A maximized frame keeps the group's margin

**What was wrong.**  `TOGGLE-MAXIMIZED-WINDOW` gave the frame the *region's* rectangle,
`(x, y, width, height)`, while every layout policy insets the space it divides by the
layout's `:margin`.  So a maximized window was the only window on the screen with no gap
around it: it grew by a margin on all four sides, touched the edge of the display, and
looked like a different window rather than the same window larger.  With the shipped
configuration's `(set-gaps :width 8 :margin 8)` that is 8 pixels on every side, and it is
the same margin the frame came back to on restore.

**The fix.**  `WORKSPACE-FRAME-RECTS` (`rattoon/src/workspace.lisp`) computes the group's
area with `INSET-RECT` and the effective layout's `LAYOUT-MARGIN` -- the same helper and
the same value every policy in `src/layouts/` uses -- and gives a maximized frame that
rectangle.  A floating frame that is maximized takes the same area, because a maximized
frame is not a tiled one and floating chrome is inside the region too.

**Why.**  "The group's area" is the phrase the layout section has used since D148, and
`:margin` is part of what a layout's area means: `master-stack`, `dwindle`, `scrolling`,
`stacking`, `monocle` and `floating` all inset by it, each in one `INSET-RECT` call.  A
maximize that skipped it was the one place in the model that spelled the area differently,
and the visible result was a frame that contradicted every other frame on the screen.  The
alternative -- a separate "maximized margin" setting -- would have been a second answer to
a question the session had already answered once.

**Evidence.**  `maximizing-a-frame-keeps-the-layouts-margin` in
`wayland.test.rattoon`: an 800x600 output, `(set-gaps :width 8 :margin 12)`, one fake
window maximized.  Before the fix the window's scene node is at `(0 0)` and its client is
asked for `800x600`; after, at `(12 12)` and `776x576`, and the configure still carries the
`maximized` state.  Restoring puts the frame back where the layout puts it.  Every existing
maximize test passed unchanged, because they run with no margin.

The same session rendered, an 800x600 output, `(set-gaps :width 8 :margin 8)`, a 2-pixel
red border and one window maximized -- the numbers are `cf:frame-pixel`, so they are the
pixels the person would see:

```
                          x = 0 .. 9 (row 300)            right border   top border
before D227   FF000000 FF000000 FF1E1E1E FF1E1E1E ...     798..799       0..1
after          FF000000 (x8)  FFFF0000 FFFF0000 ...       790..791       8..9
```

the screen's own background where the gap should be, and the frame one margin in on all
four sides.  Suite: 43 suites / 1280 tests green.
