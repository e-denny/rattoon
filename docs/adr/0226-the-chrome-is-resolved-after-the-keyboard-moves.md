# D226 — The chrome is resolved after the keyboard moves

**What was wrong.**  Three terminals in group 1, then group 2 to open a terminal and a
floating Volume Control, then back to group 1 -- and every frame was drawn inactive, so
it looked as if no terminal had the keyboard.  The keyboard was on the right terminal:
the group's focused client and the seat both said so.  It was the *chrome* that was
wrong.  `SYNC-DECORATIONS` decides which frame is active from
`(first (compositor-focus-stack))`, and four commands ran `APPLY-LAYOUT` -- which syncs
the chrome -- *before* `CF:FOCUS-SURFACE` moved the keyboard: `SELECT-GROUP`,
`DELETE-WORKSPACE`, `OVERVIEW-SELECT`, and `ADVANCE`'s re-focus after an output change or
a close.  While switching, the leaving group's window is still the front of the focus
stack, so the layout coloured every visible frame inactive; then the focus moved, and
nothing redrew the chrome -- `APPLY-LAYOUT` had already requested the frame, and the
frame that was drawn was the stale arrangement.

**The fix.**  `SYNC-DECORATIONS` runs again after the keyboard moves, at those four
sites.  `OVERVIEW-SELECT`'s own `cf:request-frame` went with it, since `sync-decorations`
requests one.  The chrome is still a value resolved from the keyboard, which is D215's
rule; what changed is that no caller leaves it resolved from the *previous* keyboard.

**Why not reorder instead.**  The focus could move before the final `APPLY-LAYOUT` -- the
group's geometry is already placed by `SHOW-WORKSPACE` -- and the layout's own sync would
then be last.  That works, and it was the alternative; but it makes the colours depend on
statement order in four functions, and an explicit sync after the focus says what the
chrome needs and survives someone reordering the layout later.

**Evidence.**  `a-group-switch-colours-the-group-it-returns-to` in
`wayland.test.rattoon`: two windows with red and blue borders, switch to group 2, a
window there, switch back, render -- the frame holding the keyboard is `#ff0000` and the
other `#0000ff`.  Before the fix it reads blue and blue, which is exactly the reported
screen.  `deleting-the-shown-group-colours-the-group-it-reveals` and
`clicking-the-overview-colours-the-client-it-focuses` cover two of the other three sites,
and each was confirmed to fail with its own sync removed; the `advance` site needs a
close or an output change to reach and shares the same one-line rule.

The same walk with three real `weston-simple-shm` clients in group 1, two in group 2,
group 1 again, then a rendered frame: the focus stack said the remembered terminal had
the keyboard before and after the fix, and the pixels were the difference --

```
                       focused frame        the other two frames
before the fix         #xFF0000FF            #xFF0000FF
after                  #xFFFF0000            #xFF0000FF
```

Suite: 43 suites / 1279 tests green.

**Not in this slice.**  A plugin that calls `cf:focus-surface` itself still leaves the
chrome to the next layout (D225's framework seam).  And the framework switcher builds its
list from the focus stack filtered only for mapped windows, so it can offer a window of a
group that is not the one on screen; letting Alt+Tab cross groups or not is a policy
question of its own, not a one-line fix.
