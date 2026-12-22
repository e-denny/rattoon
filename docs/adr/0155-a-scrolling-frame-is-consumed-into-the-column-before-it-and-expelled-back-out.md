# D155 — A scrolling frame is consumed into the column before it, and expelled back out

**Date:** 2026-12-03
**Status:** implemented and tested (**802 tests, 0 failed** overall; 6 new: five on the tree
arithmetic and one on a live headless compositor that consumes and expels a real strip).
**Slice:** the two operations D148 recorded as missing from scrolling

A scrolling strip's columns were created and never merged: expel was missing, so a stack of
windows could not become a row of columns, and there was no way back.  The two operations are
inverses, and the shape of the tree is what made them awkward -- a strip is right-nested
`:ROW` splits and a column is a `:COLUMN` split or a lone frame -- so the implementation works
on the lists `SCROLLING-COLUMNS` already produces and writes the tree back from them.

**Columns are read out, one list is changed, the tree is made again.**
`SCROLLING-SET-COLUMNS` takes the list of columns and rebuilds the strip right-nested, with a
lone frame staying a frame rather than a split of one.  That is faithful to what the layout
draws, because the scrolling layout takes its geometry from the column widths and not from
the tree's ratios; the price is that a tree the user built by hand under a *different* layout
loses its ratios when this runs, which is a fair price for the strip being the strip.

**Consume moves the focused frame into the column before it**, where it becomes the last
member of that column; a column that is left empty disappears, because a column with no frame
is not a column.  A frame in the first column has nothing before it, so nothing happens and
the function answers NIL -- a key bound to this at the left end of the strip does nothing,
which is the honest answer rather than moving the frame to the end.  **Expel gives the
focused frame a column of its own immediately after the one it is in**, so expelling twice
walks a stack out to the right; a frame already alone in its column is already a column, and
that also answers NIL.  Neither touches the focus: the client that moved keeps the keyboard,
which is what makes a key repeat sensible.

**The commands are binding-shaped.**  `CONSUME-FRAME` and `EXPEL-FRAME` take an optional
`:GROUP` (a group or its name, defaulting to the focused region's) and lay the screen out
again; they answer NIL unless the group's layout is scrolling, because on a layout that has
no columns there is nothing to consume into or expel from.  They are in the command schema
with that one key, so a configuration binds both without a REPL, and the default bindings do
not: which keys a strip's two directions deserve is a user's taste, and D148 already said
the same about tabs.

**Not done.**  No animation or scroll easing when the strip changes; no cap on how many
frames one column may hold, and no "consume into the next column" (only the previous one);
a group that is not scrolling is a no-op rather than an error, which is deliberate but means
a mistyped binding is silent; and none of it has been tried with a real pointer or a real
scrolling session.
