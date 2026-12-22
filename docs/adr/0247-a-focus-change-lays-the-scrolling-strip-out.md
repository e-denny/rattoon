# D247 — A focus change lays the scrolling strip out

**What was wrong.** On workspace 4 -- a `:scrolling` group with `:default-extent 1/2` --
with two `kitty` terminals, clicking the first left the second terminal drawn inside the
focused frame and an empty frame beside it. A live session said why: the frames' decoration
rectangles were `(8 38 1272 1394)` and `(1288 38 1272 1394)` while the clients' scene nodes
were at `(-1270 66 1268 1364)` and `(10 66 1268 1364)` -- each window one column further
left than its frame, so the focused window was off the left edge and the unfocused one was
painted in the focused frame's slot. The chrome was right because `sync-decorations` reads
`workspace-frame-rects` fresh; the clients were stale because a focus change never ran the
layout. `workspace-frame-rects` shifts a scrolling strip so the focused column starts at
the region's left edge, so for that layout a window's rectangle is a function of the
focus -- but only the commands that asked for a layout got one: `select-tab`,
`assign-client` and `overview-select` call `apply-layout`, while `focus-window`
(`focus-client`) and the three paths that reach focus without a command -- the framework's
click-to-focus, follow-the-mouse and an activation, all through `sync-focused-window` --
only synced the chrome. That was invisible on the layouts whose rectangles do not depend
on the focus (master/stack, dwindle, floating) and wrong only on the strip, which is why
two terminals on workspace 4 found it.

**The decision.** A focus change lays the screen out. `focus-client` ends in
`apply-layout` instead of `sync-decorations`, and `sync-focused-window` calls
`apply-layout` after it has made the model follow the keyboard -- `sync-focused-window`
is what the click-to-focus, follow-the-mouse and activation paths already call. The
fourth path is the framework's own: a window that maps takes the keyboard inside
`SURFACE-COMMITTED`, before rattoon's `on-surface-commit` runs, so that method now brings
the model and the chrome into step when the seat's keyboard focus is the committing
surface and the frame's recorded active flag disagrees. The recorded flag is what keeps
every later commit of a terminal from paying a layout pass; and the newly mapped window's
frame is drawn with the active colours without any command having run. `apply-layout` ends
in `sync-decorations`, so the chrome still follows the focus; and for every other layout
it lays the group out to the rectangles it already had -- `place-window` configures a
client only when its slot's size changed, and the scene's own diff draws nothing when
nothing moved -- so the cost is a walk over the frames per focus change, which is what
`select-tab` and `overview-select` already paid. The layout is recomputed when the focus
moves rather than being a property only of the commands that change the layout, so the
scrolling policy needs no special case in the focus paths.

**Consequences.** The strip scrolls for every way the focus moves -- a key
(`focus-window` with `:next`, `:previous` or a direction), a click, follow-the-mouse, an
activation, a restore from minimized -- and each window stays inside the frame whose
border and bar are drawn around it. One side effect of the same pass: switching tabs with
`focus-window` now also places the newly shown tab's node, which is the layout's
`workspace-visible-clients` answer and could not happen while a focus change skipped the
layout.

**Evidence.** `wayland.test.rattoon` gains
`a-focus-change-scrolls-a-scrolling-strip` (`focus-window :previous` moves the client
nodes from the overflowed strip's positions to the unshifted ones) and
`a-click-scrolls-a-scrolling-strip` (a press on the second column focuses it and scrolls
it to the right edge); `a-frame-is-not-drawn-before-its-window-draws` now also asserts the
frame wears the active colours when the mapped window takes the keyboard. A headless
session with the user's configuration -- 2560x1440 at scale 3/2, gaps and margin 8, two
`kitty` clients on a `:scrolling` group with `:default-extent 1/2` -- now draws each buffer
inside its frame: `(10 36 1268 1394)` and `(1290 36 1268 1394)` under frames at
`(8 8 1272 1424)` and `(1288 8 1272 1424)`. The walk that started it is the user's: launch
two terminals on workspace 4 in the session and see both frames hold their own window.
