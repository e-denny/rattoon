# D206 — An overview tile shows its tabs and titles, a drag carries a footprint, and a close refreshes

**What a person asked for.**  The phase-6 Window management item, "an overview tile's tab
strip and frame titles, a drag ghost, and an overview that follows a window closing while it
is up".  D161 had left all four open, and said so in its own "Not done": a frame with several
clients drew only its shown tab, frames had no titles, a drag said where it would land with a
ring and nothing about what it carried, and a client that closed while the overview was up
left a picture of itself until the overview was closed.

**The strip is at the bottom, because the top is taken.**  A frame's close box sits in its
top-right corner and a single window's title goes top-left, so the tab strip is a row along
the frame's bottom edge: one segment per live client, divided equally, the shown one in the
highlight colour and the rest in the frame's.  The height is eight pixels capped at a third of
the frame, and a frame too short or too narrow for a readable strip gets none -- the same rule
that already leaves out a frame that scaled away.  A press on a segment is a press on the
client's entry, so choosing a tab is choosing that window: the model shows the tab
(`WORKSPACE-FOCUS-WINDOW` does that) and the overview goes, as any choice does.

**Titles come from the window, and a stacked frame puts one in each tab.**  A frame's title is
its shown client's `xdg_toplevel` title, drawn over the picture for a single window and inside
each tab for a stack, truncated by the same `FONT:TRUNCATE-TEXT` the labels use.  A window with
no title draws nothing rather than the word "untitled": the label strip still names the region
and group, so the frame is never anonymous.  The tile's own label stays title-free, which is
what keeps a tile from having two headings.

**The ghost is a footprint, and it is drawn over the pictures.**  It is one rectangle in the
ghost colour, held where the press grabbed the window (the pointer records the offset into the
entry's rectangle at the press), sized to the entry's scaled rectangle, shown while a drag is
in flight and hidden on release.  A picture of the dragged window would be nicer and is not
what this does: taking a snapshot per motion would add a node to the overlay during the drag,
and D161's rule is that a changed draw-list order is a full repaint.  The drop ring still says
where the window would land; the ghost says what is in the hand.  It is created after the
pictures so a footprint is not hidden underneath one.

**A close refreshes rather than hides.**  `OVERVIEW-CLOSE-ENTRY` used to hide the overview
because the pictures would otherwise lie; now it only asks the client to close, and
`OVERVIEW-REFRESH` rebuilds the view when the window has actually left its group.  The trigger
is a `:AFTER` piece of core advice on `WORKSPACE-REMOVE-WINDOW`, the one place a group forgets
a window, added beside the existing `:BEFORE` piece that runs the closed hook -- so a window
that closes for its own reasons, not only one closed from the overview, is followed too.  The
refresh keeps the ring on the client it was on, or on the same position when that client has
gone, and drops a press in flight: the rectangles the press started on belong to the old grid.
The view is built fresh (the constructor is cheap, the nodes are new), and the compositor's
`COMPOSITOR-OVERVIEW` is replaced before the draw, so nothing can reach the old one.

**Evidence.**  Four tests, three new and one changed: a two-window frame's strip has two tabs,
the shown one marked and each carrying its title, and pressing the other tab makes that window
the frame's shown one and takes the overview away; a single window's title is drawn; a drag
makes the ghost visible at the entry's size and a release hides it; and the close box asks the
client to close, leaves the overview up while the client decides, and the overview follows the
window out when it leaves its group, with its picture gone.  Suite: 43 suites / 1345 tests
green; loads and purity green.

**Not in this slice.**  A strip that scrolls when a frame has more tabs than segments; a
picture in the ghost (see above); a title that is elided in the middle rather than at the end;
and an animation when a tile's contents change.  The refresh also takes fresh snapshots of
every window, which is the same cost a second opening pays and not a per-frame one.
