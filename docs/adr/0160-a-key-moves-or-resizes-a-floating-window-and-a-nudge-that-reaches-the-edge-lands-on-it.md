# D160 — A key moves or resizes a floating window, and a nudge that reaches the edge lands on it

**Date:** 2026-12-03
**Status:** implemented and tested (**852 tests, 0 failed** overall; 7 new: six on the commands and
the binding that carries them, one on the configuration dialect).
**Slice:** keyboard move and resize with snapping, the candidate the session's handoff recorded
first after D159.

D158 gave a floating window a pointer gesture, and the pointer is not always the tool at hand: a
tiling user reaches for a key, and a keyboard-only session could float a window (D157) but not
then put it anywhere.  Two commands close that, and they are the pointer's own arithmetic.

**The commands are the drag's geometry, with a direction instead of a pointer.**  `MOVE-FLOATING`
and `RESIZE-FLOATING` take a direction -- `:LEFT`, `:RIGHT`, `:UP`, `:DOWN` -- and call
`MOVE-FLOATING-RECT` and `RESIZE-FLOATING-RECT`, the functions the grab uses.  Nothing is
duplicated: the region clamp, the 64-pixel floor and "the opposite edges stay where they were"
are the code the press runs, so a key and a hand cannot disagree about where a floating window
may be.  A move translates, so the size is untouched; a resize names the edge that moves, so
`:UP` is the top edge, and a negative step pulls that edge in -- which is how the same two
commands both grow and shrink a window.

**A step is the pointer's own tolerance.**  `+FLOATING-NUDGE-STEP+` is 8 pixels, the same as
`+FLOATING-RESIZE-TOLERANCE+`: a nudge reaches the distance at which the pointer would be said to
be on the edge.  With snapping on -- the default -- an edge that comes within that distance of
the region's edge *while moving towards it* lands flush against it, so one press reaches the edge
without counting pixels, and `:snap nil` moves by exactly the step every time.  Only the edge the
nudge moves towards is considered, and only when the nudge brought it nearer: without that
comparison the step away from a snapped edge would land exactly one tolerance out and be pulled
back, which would make a window that touched an edge impossible to move off it.

**The window is the focused one.**  A key has no hit test, so keyboard focus is what "this
window" means: a command acts on the focused client when it is in a floating frame and returns
NIL when it is tiled.  That makes a binding harmless in a group of tiles rather than an error,
and it is why the region a nudge clamps to is the frame's own region, not the focused region: a
floating window cannot be pushed out of the region that holds it.

**Configuration.**  The dialect gained a `move-direction` type (`:LEFT`, `:RIGHT`, `:UP`, `:DOWN`)
and a `pixels` type (a non-zero whole number up to 4096, so a step of zero -- a key that does
nothing -- is refused when the file is checked rather than silently doing it).  Both commands are
in `*COMMAND-SCHEMA*`, so a binding is checked before it runs:
`(bind "Super+Left" (move-floating :left :step 24))` and
`(bind "Super+Shift+Right" (resize-floating :right :step 40 :snap nil))` are the shape the tests
drive end to end through injected keys.

**Not done.**  No default bindings were added: the built-in set is deliberately small (Alt+Escape,
Alt+j/k, Alt+1-9) and a Super+arrow default is a taste question the user has not answered, so the
commands ship as bindable and documented rather than assumed.  Snapping is to the region's edges
only -- not to another floating window's edge, not to a tiled frame's, and not to a grid -- and a
pointer drag does not snap, because a continuous gesture that jumps fights the hand while a
discrete one that lands helps it.  There is no key repeat or acceleration, no moving a floating
window to another group or output, and the pointer's shape is not re-asked after a nudge, so a
shape under a resting pointer is stale until the next motion (the D159 rule for a modifier pressed
without motion).  Nothing here has met a real pointer, a real client or a card; every claim is a
headless compositor with faked toplevels and injected events.
