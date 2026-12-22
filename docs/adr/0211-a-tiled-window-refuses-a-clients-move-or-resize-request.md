# D211 — A tiled window refuses a client's move or resize request

**What was wrong.**  Dragging pavucontrol by GTK's header bar pulled the window out of its
frame: the client slid across the screen while the compositor's border and bar stayed
where the arrangement put them, and on release the layout pass snapped it back.  The
framework runs a client's `xdg_toplevel.move` as an interactive move grab on the window's
scene node (`srv:TOPLEVEL-MOVE-REQUESTED`), with no notion of tiling; rattoon writes the
grab's result into the *frame's* rectangle only for a floating frame (`GRAB-ENDED` on a
`move-grab`), and a tiled client is restored by the next layout pass.  So the drag was
never going to be right for a tile: it moved the one thing the arrangement does not own.

**The decision: refuse it.**  A tiled window's rectangle is the layout's, so a move or
resize request on one starts no grab at all: `:around` methods on
`srv:toplevel-move-requested` and `srv:toplevel-resize-requested` for `cf-surface` check
`TILED-WINDOW-P` (the window has a frame, and it is not a floating one) and answer NIL
with a debug log line.  A client in no frame yet -- one being placed -- falls through to
the framework, as does every floating window, whose grab is unchanged: it moves, and the
release writes the rectangle into the frame.  The same applies to a resize from a client's
own invisible edge, which had the same shape of glitch and the same lack of an owner.

**Why not float it instead.**  Dragging a tiled window's own title bar could promote the
frame to floating and then move it, which is what a mouse-driven desktop usually does.
That is a policy change to how a window leaves the arrangement -- it would need a decision
of its own, a rule or command to say when a drag floats, and tests for the frame's tab
stack, its maximized state and its place when it comes back -- and it is not what the
person asked for: they asked for the window to stop leaving its frame.  The refusal is the
smaller, predictable answer; the promotion stays available as a later decision.

**Evidence.**  `a-client-move-request-of-a-tiled-window-is-refused` and
`a-client-resize-request-of-a-tiled-window-is-refused` replace the test that used to
assert the old behaviour ("a tiled client may ask to move as well ... the pass puts it
back"); the two floating-window tests still assert the grab and the rectangle.  Suite:
43 suites / 1354 tests green.

**Not in this slice.**  Float-on-drag (above); a key that floats the focused window, which
would be the other way to get out of the arrangement (maximize and minimize have keys,
float does not); and the same refusal for a client that asks while its frame is maximized,
where the rectangle is the frame's area but the state is neither tiled nor floating in the
file's vocabulary.
