# D234 — A floating window opens in the middle, and a rule can lift one out of the stack

**What was wrong.**  The passphrase dialog that a `git push` put on screen did not float.  It
was added to the stack as another tile, which reads as "floating is broken" and is not: the
dialog's toplevel carried app id `zenity`, title `SSH key passphrase (github.com)` and **no
parent**, no rule in the configuration named either, and an unmatched window goes to the
focused group's arrangement.  Measured in a headless session through the eval channel after
`zenity --password`: `:floating 0`, `:tiled 1`.  With `(add-window-rule :app-id "zenity"
:float t)` and a fresh dialog: `:floating (((0 30 314 268)))`, `:tiled 1` -- one floating
frame beside a stack that had not moved.  The mechanism worked; nothing pointed it at the
dialog, and the rectangle it was given was the top-left corner.

Two things around that were wrong, and one was a real defect: `:reapply t` could not lift an
already-tiled window into a float.  `WORKSPACE-ADD-WINDOW` deliberately ignores `:FLOAT` for a
client already in the group -- "moving one out of the arrangement it was tiled in is a
different request" (D156) -- and no code made that different request, so a rule added and
reloaded left the dialog open on screen in the stack until it was closed and reopened.

**The decision.**  Three changes, one per thing.

1. **A floating window is centred in its group's region**, not cascaded from its corner.
   `CENTRED-WINDOW-RECT` puts the first one exactly in the middle and steps every later one
   `+floating-cascade-offset+` down and right from there, wrapped and clamped inside the
   region, so a second dialog does not hide the first and the pair still reads as a stack.
   A window floats to be answered, and a question put in the corner of the screen is in the
   corner of the screen.
2. **`:reapply` floats.**  `WORKSPACE-FLOAT-WINDOW` is the request D156 named and did not
   have: the client keeps its membership, leaves the tile it was sharing, the emptied frame is
   forgotten the way an emptied frame is, and it gets a rectangle of its own.  A rule with
   `:reapply t` reaches `WORKSPACE-FLOAT-WINDOW` through `REAPPLY-WINDOW-RULES`, before
   `:size` measures the frame that will hold it.  A rule can therefore take effect on the dialog that is already up.
3. **The shipped configuration names the dialogs that belong to no window**: `zenity` (the
   askpass shim `scripts/rattoon.sh` users reach, and D233's route) and `gcr-prompter` (gcr's
   own passphrase box), beside the polkit agent's.  A dialog sets no parent for a compositor to
   recognise it by, so "float every transient" is not available as a policy and each program
   needs its line.

**What this supersedes.**  D156's placement sentence -- a floating frame "is cascaded from the
region's corner when it has none yet", and `WORKSPACE-FRAME-RECTS` appends them "cascaded by a
32-pixel step" -- and its "not done" list, which recorded both the missing command and the
missing size.  The cascade is still what a *sequence* of floating windows does; what changed is
where the sequence starts.  The floating layout's own `CASCADE-RECT` for tabs inside one frame
is untouched: that is one window's tabs, not a group's windows.

**Evidence.**  `a-rule-can-float-a-window-over-the-group` now asserts the centred rectangle and
the middle position; `a-second-floating-window-steps-away-from-the-middle` pins the offset;
`a-rule-that-floats-an-open-window-takes-it-out-of-the-stack` maps a window, applies a
`:float t :reapply t` rule, and asserts it moved from the tile into a float, that the group
holds it once rather than in both, and that the tile it left is the empty one a group keeps.
The drag, resize, nudge and cursor-shape tests that used to read `(0 0 ...)` read the centred
rectangles now, which is the same arithmetic shifted, and `a-floating-frame-keeps-its-own-
rectangle` in `wayland.test.windows` reads the centred rectangle for a client with no
preferred size.  Suite: 43 suites / 1290 tests green.
