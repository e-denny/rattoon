# D249 — A raised window takes its chrome with it, and a layout change keeps the windows still

**What was wrong.** Two things showed up on workspace 1 when the user switched it from
`:master` to `:floating` with three terminals, after focusing the middle one first.

*The border and the window disagreed.* A frame's decoration is separate scene nodes --
one background, one title, one tab accent and one border -- kept in the root's child list
around the client node by `place-decoration-nodes`, which ran only when the nodes were made
or the anchor changed.  Raising a window (`cf:raise-window-with-popups`, on focus, a click
or a map) moves only the client node, and `sync-frame-decoration` put back only the border,
above the client.  So the middle window's client and border were at the top of the stack
while its background and title stayed below the third window's block: the cascade showed
the middle frame's border around a slice of the third frame's pixels.  The live session's
scene order after focusing the middle window was

```
frame0 bg, title, accent, client, border
frame2 bg, title, accent, client, border
frame1 bg, title, accent            <- left behind
frame1 client, border               <- raised
```

*Converting to floating moved every window.* The floating layout gives each frame its
remembered `FRAME-RECT` and cascades a frame that has none, and a tiling layout never
writes `FRAME-RECT`.  So `set-layout :floating` laid the three windows out at the corner's
cascade -- `(8 8 1696 949)`, `(16 16 1696 949)`, `(24 24 1696 949)` in a 2560x1440 region
-- instead of leaving them in the master/stack rectangles they were occupying.  The
keypress that was meant to free the windows rearranged them.

**The decision.**

1. `sync-frame-decoration` calls `place-decoration-nodes` on every sync, not only when the
   block is created.  That puts the background, title, tabs and accent directly beneath the
   shown client and the border directly above it, wherever the client node now sits in the
   stack.  A block that was not moved comes out in the same order, so the scene's diff sees
   no change and a commit that only repaints a terminal costs one small list rebuild.
2. Replacing a group's layout through the `(setf workspace-layout)` accessor records the
   rectangles currently in force as each client-bearing frame's own `FRAME-RECT` first
   (`(defmethod (setf workspace-layout) :around ...)` in `region.lisp`).  A layout that
   computes its rectangles ignores the slot, and a layout that reads them -- the floating
   one -- starts from what is on the screen.  `set-layout`, `cycle-layout`,
   `set-workspace-layout`, `set-default-layout` and a rule's `:layout` all go through the
   accessor, so every way of changing a group's layout keeps the windows still.  A
   maximized frame is skipped: it is drawn at the group's area, not at its own rectangle,
   and recording that rect would make it unmaximize into the whole region.  A frame with no
   client is skipped because it has no window to leave anywhere.

**Consequences.** Overlapping windows now show each window's own border, title bar and
background around its own pixels, whatever its place in the stack, and a new or focused
window comes to the top complete with its chrome.  Converting a group to `:floating` leaves
every window exactly where it was; the layout no longer arranges them, they overlap as they
are, and moving one with Super and the mouse shows they are floating.  A tiling layout
entered from floating still arranges the frames by its own rule, because `FRAME-RECT` is
kept but ignored; switching back to floating later records the tiling rectangles then in
force, not the old floating ones.

**Evidence.** `wayland.test.rattoon` gains
`a-raised-window-carries-its-decoration-with-it` (focus the middle of three windows and
check every frame's background, title, accent, client and border are five consecutive
entries in the scene's child list, with the focused client above the others) and
`switching-a-group-to-floating-leaves-its-windows-where-they-are` (capture the master
layout's frame rectangles, switch to `:floating`, and compare).  A headless session with
the user's configuration and three `kitty` clients reports, after focusing the middle
window, three contiguous blocks with the focused middle window's block on top; after
`set-layout :floating` the frames are still at `(8 8 1521 1424)`, `(1537 8 1015 708)` and
`(1537 724 1015 708)` -- the master layout's rectangles -- with the same scene order.  The
walk owed is the user's: focus the middle terminal, switch workspace 1 to floating, and
drag a window across another.
