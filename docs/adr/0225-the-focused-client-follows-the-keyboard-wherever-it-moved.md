# D225 — The focused client follows the keyboard wherever it moved

**What was wrong.**  With two windows in a group, pressing the maximize key after
*clicking* the window wanted maximized the other one.  The keyboard really had moved --
the framework's click-to-focus in `CF:ON-POINTER-BUTTON` calls `cf:focus-surface` -- but
the group's focused client, `WORKSPACE-FOCUSED`, is set only by
`WORKSPACE-FOCUS-WINDOW`/`WORKSPACE-NOTE-FOCUS`, which the command paths call.  Nothing
on the pointer path did, so the person was working in one window while every command
still meant the window before it: `TOGGLE-MAXIMIZED-WINDOW` looked up
`(workspace-focused group)`, got the stale window's frame, and maximized that.  The same
gap was in follow-the-mouse (`focus-under-pointer` calls `focus-surface` directly) and in
activation: an xdg-activation token or a taskbar's `activate` reaches
`CF:SHOW-AND-FOCUS-SURFACE`, whose default method focuses the surface, and rattoon's
override only handled the minimized case.  Activation carried a second mistake of the
same family: a window whose group was not the one on its region was made visible and
raised *over* the group on screen, because a region displays one group (`REGION-SHOW`).

**The fix.**

1. **`SYNC-FOCUSED-WINDOW`** (`rattoon/src/compositor.lisp`) makes the model agree with
   the seat: it reads `(srv:seat-keyboard-focus seat)`, finds the frame and group that
   hold that client, and calls `WORKSPACE-FOCUS-WINDOW`, which also makes it the frame's
   shown tab and target.  The group's region also makes its output the focused one, as a
   window's map and an overview tile already do, so a key meaning "this screen" follows a
   click on the other monitor.  A surface that is not a client of a frame -- a bar, a
   menu, a lock screen, a window that has just mapped -- leaves the model alone, and so
   does a seat with no keyboard focus: a session losing the keys is not a window taking
   them.
2. **Called at the three seams where the keyboard moves without a command**, each right
   after `focus-surface`: `CF:ON-POINTER-BUTTON`'s press cleanup (the same `prog1` that
   already synced the cursor and the chrome, D215), `focus-under-pointer`, and
   `CF:SHOW-AND-FOCUS-SURFACE` after `call-next-method` (with `sync-decorations`, since
   an activation now recolours the frame it focuses).
3. **`ENSURE-GROUP-SHOWN`** makes a window's group the one its region is showing when the
   region is showing another one.  Activation calls it *before* the raise, because
   `SELECT-GROUP` lays the group out and gives its remembered window the keyboard, which
   would undo the activation's own focus if it came second.  `RESTORE-MINIMIZED-WINDOW`
   had the same three lines inline and now shares it.

**Why.**  The group's focused client and the seat's keyboard focus are one fact seen from
two sides, and a command that asks for "the focused window" has to get the window the
person is typing in.  The command paths keep the two together by construction; these
three do not, so they say what they mean explicitly, in rattoon's own code, rather than
through the configuration's advice -- the same reason D215 gave for the chrome.

**Evidence.**  Four tests in `wayland.test.rattoon`:
`a-click-moves-the-focus-model-with-the-keyboard` (two windows; a press on the first
leaves `workspace-focused` on it and `toggle-maximized-window` maximizes *its* frame --
the test fails without the fix at both the model assertion and the maximize assertion),
`following-the-mouse-moves-the-focus-model-with-the-keyboard`,
`activating-a-window-shows-its-group-and-focuses-it` (a window in hidden group 2 is
activated: the group is shown and its window is the focused client), and
`a-click-on-another-screen-makes-it-the-focused-one` (the window is on output 2 and the
focus is put back on output 1; a press at (450,50) makes output 2 focused, and the
maximize key then answers that window's frame).  Suite: 43 suites / 1276 tests green.

**Not in this slice.**  A plugin that calls `cf:focus-surface` itself still moves only
the seat; the generic seam D215 deferred for the chrome would cover it for both, and is a
framework change.
