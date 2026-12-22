# D250 — A floating layout moves its windows by mouse, and the title bar is chrome a press can take

**What was wrong.** Two holes showed up together on workspace 1 after D249.  First,
converting a group to `:floating` left its frames in the group's tree, and the drag and
keyboard-nudge predicates only accepted frames in `WORKSPACE-FLOATING-FRAMES`, so the
windows D249 had freed looked loose and could be moved by neither Super-drag nor
`move-floating`; D249's consequence saying otherwise described the walk, not the code.
Second, a frame's title bar is drawn as scene nodes that are deliberately not hit-testable
(the border is drawn above its client, so a hit-testable node would swallow every press on
the window it surrounds), and the only chrome press the compositor tested was a tab.  A
press on a single-window title bar therefore found no surface under the pointer and the
framework focused nothing: clicking the client worked, clicking its bar did nothing.

**The decision.**

1. A layout answers whether it floats the arrangement: `LAYOUT-FLOATS-P` is `nil` by
   default and true for the `:floating` layout.  `WORKSPACE-FLOATING-FRAME-P` asks that
   question as well as whether the frame is in the group's floating list, so a frame the
   floating layout keeps at its own rectangle is free to the same drag, resize, keyboard
   nudge, client move/resize write-back and cursor shape as a rule-floated one.  A
   maximized frame is never treated as free: its rectangle is the group's area, not its
   own.  `move-floating` and `resize-floating` also start from `WORKSPACE-FRAME-RECTS` when
   a floating-layout frame has no `FRAME-RECT` yet, so a key nudges the cascaded rectangle
   that is actually on screen.
2. The frame's own chrome is a bare-press target too.  `FRAME-CHROME-HIT` picks the
   topmost frame drawn under the point (by the scene stack, so a window in front wins and a
   bar behind it is not pressed through) and asks what a press there means.  A bar press
   focuses and raises the frame's shown client; on a floating frame it also starts a move
   grab, and a corner of the bar resizes; a floating frame's border or edge within the
   existing eight-pixel tolerance resizes it.  This needs no modifier because the bar and
   border are the compositor's chrome, not the client's pixels; a window with no chrome
   (client-side decoration, or `+PLAIN-DECORATION+`) has no bare-press chrome and the
   press stays the client's, so D158/D159's rule for the body and edges is unchanged.
3. With the drag modifier held, the whole floating window -- floating frame or
   floating-layout frame -- still moves or resizes from any point, and a boundary line
   behind it still resizes when no window is under the point.  Without the modifier the
   pointer shows the move or resize shape only over chrome a bare press would take, and
   stays the arrow over the client's own pixels, so the shape still matches what the press
   does.

**Consequences.** A workspace switched to `:floating` (or configured with `:floating`)
has genuinely draggable windows: Super-drag moves or resizes any of them, and in a session
nested inside a compositor that takes Super, the drawn title bar moves a floating window
and its border resizes it without any modifier.  Clicking a tiled or floating window's title
bar focuses and raises it, the same way clicking its client does.  The keyboard nudge and
the pointer agree about which frames are free, and a maximized frame is left to the
maximize state.  A client whose frame draws no chrome keeps every pixel of its content.

**Evidence.** `wayland.test.rattoon` gains five tests:
`a-window-in-a-floating-layout-is-dragged-with-super-and-the-left-button` (switch a group
to `:floating` and Super-drag one of its tree frames),
`a-floating-layout-window-is-nudged-from-where-it-is-drawn` (a cascaded frame with no
`FRAME-RECT` nudges from the drawn rectangle),
`a-floating-window-is-dragged-by-its-title-bar-without-the-modifier`,
`a-floating-window-resizes-from-its-border-without-the-modifier`, and
`clicking-a-title-bar-focuses-and-raises-the-window` (a tiled frame whose bar is pressed
takes the keyboard focus).  The whole suite reports **43 suites, 1327 tests, 0 failed,
0 skipped**.
