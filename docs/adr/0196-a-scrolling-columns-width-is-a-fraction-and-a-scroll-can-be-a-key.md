# D196 — A scrolling column's width is a fraction, and a scroll can be a key

**What a person asked for.**  The scrolling layout's `extent_presets` and
`default_extent_fraction`, as Umbriel has them; and an example of a scroll that runs a
command -- hold a modifier and wheel down to change group.  The fourth group of the
configuration slice.

**The column's extent.**  A scrolling layout now answers per column rather than for the
whole strip: the width of a column is, most specific first, the group's
`:column-width` in pixels (what a drag or `adjust-column-width` writes), the column's own
**extent** -- a fraction of the region -- then the layout's `:column-width`, then the
layout's `:default-extent`, and finally the share of the region a strip uses when nobody
has said anything, with a lone column still taking the whole width.  The extent lives on
the *frames* of the column (`frame-extent`), not in a table keyed by column, because
columns are rebuilt whenever a frame is consumed or expelled: a column's frames are kept
with one extent between them, and the first frame that has one answers for the column.
`(cycle-extent)` steps the focused column through the layout's `:extent-presets` -- a
third, a half, two thirds and the whole region when the file names none, which is
Umbriel's list -- and `(set-extent 2/3)` chooses one outright; both wrap or refuse rather
than fail a key, and a group whose layout is not a scrolling one answers NIL.  The two
options are layout keys, so they are checked by the same schema and reach a group through
the same specificity chain as `:column-width`.  `scrolling-column-size` grew a column and a
column count in its arguments, because "the width" is no longer one number.

**The scroll binding.**  `ScrollUp`, `ScrollDown`, `ScrollLeft` and `ScrollRight` are key
names the binding table holds, so `(bind "Super+ScrollDown" (switch-workspace :next))` is
checked, reloaded and replaced like any other binding -- no new section, no second table.
The framework gained the seam the same way the button path has one:
`on-pointer-axis (compositor axis value)` is asked before the focused client hears the
event, and `inject-pointer-axis` now answers true for a scroll the compositor took.  The
default answer is NIL, so a session with no scroll bindings behaves exactly as before, and
a locked session still sends everything to the lock client.  A binding consumes a matching
scroll whether or not it runs: what the client must not do is scroll a window the modifier
just took the scroll for.  One gesture is one command -- the first event runs it and the
next 150 ms of events are consumed silently -- because a wheel reports one event per notch
but a touchpad reports a stream for one flick.  The cooldown is in time rather than in
scroll units, which is what makes it work for a wheel, a touchpad and a nested session's
parent, whose amounts are in units of its own.

**Not in this slice.**  A window-rule `:extent` (Umbriel's per-application
`default_scrolling_extent`), tab groups inside a column taking their own extents, and any
animation when a column changes width.

**Shipped file and docs.**  `rattoon/config/init.lisp` shows a strip with the four presets
and a half-width default, binds `Super+r` and `Super+Shift+r` to the extents, and binds
`Super+ScrollDown`/`Up` to the groups; `docs/config-and-control.md` gains the extent
paragraph in the layouts section, the binding table rows and a paragraph on scroll
bindings; the framework doc records the axis seam, and the roadmap both settings.

**Evidence.**  Three configuration tests (presets and a default extent kept, with refusals
for an empty list, a fraction over one and a non-list; a binding whose key is a scroll
direction, including duplicate refusal; the two extent commands checked with their
arguments), eight rattoon tests (a column takes the layout's default extent, a column's own
extent outranks it, cycling walks the presets and wraps both ways, `set-extent` refuses a
width that is not a fraction, a master layout has no extent to cycle, a modifier and the
wheel runs a command and an unmodified scroll does not, the sign of the axis picks the
binding, and a configured scroll binding switches groups end to end), and the shipped
configuration still evaluates with its new bindings.  Suite: 41 suites / 1301 tests green;
loads and purity green.
