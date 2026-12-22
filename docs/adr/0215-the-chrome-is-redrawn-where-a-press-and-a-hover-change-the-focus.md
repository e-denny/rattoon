# D215 — The chrome is redrawn where a press and a hover change the focus

**What was wrong.**  Clicking a window that did not have the keyboard focused it, and its
border kept the inactive colour; it became blue only when something else happened to lay
the screen out.  The keyboard path was fine -- `focus-window` is a command, and every
command path in rattoon ends in `APPLY-LAYOUT`, whose last step is `SYNC-DECORATIONS`.
The pointer path is not a command: the framework's click-to-focus lives in
`CF:ON-POINTER-BUTTON`'s default method, which calls `focus-surface` and sends the button,
and nothing on that path asks rattoon to redraw anything.  The same was true of the
hover path -- follow-the-mouse calls `focus-surface` from `pointer.lisp` -- so a window
focused by resting the pointer over it kept the colour of the window before it.

**The fix.**  `SYNC-DECORATIONS` is called where the focus can move without a command:

- `CF:ON-POINTER-BUTTON`'s cleanup, on every press (the same `prog1` that already restores
  the cursor shape on release).  A press the compositor took for a drag changes no focus
  and costs one walk over the frames; a press that reaches the framework focuses the window
  under the pointer and the chrome follows.
- `focus-under-pointer`'s follow-the-mouse step, after `focus-surface`.

Both are rattoon's own code, so no advice is involved and a session with no configuration
behaves the same.  `SYNC-DECORATIONS` resolves the active colour from
`(first (compositor-focus-stack))`, which `focus-surface` has already updated by the time
either caller returns.

**Why not the advice seam.**  `rattoon/src/init.lisp` already advises `cf:focus-surface`
to run the user's `*focus-changed-hook*`, and putting the redraw there would have covered
every path at once.  It is installed by the configuration machinery, so a session started
with `:config-path nil` -- every unit test, and any future bare session -- would not have
it, and the fix would be invisible exactly where it is regression-tested.  The two
explicit calls are where rattoon's own focus changes happen; a third party calling
`cf:focus-surface` from a plugin is the case the hook exists for.

**Evidence.**  `clicking-a-window-colours-its-border-active` in `wayland.test.rattoon`:
two windows, red active and blue inactive borders; the last-mapped window starts active,
a press on the other moves both colours, and the test reads the *rendered* pixels rather
than the decoration values.  Live, headless at 1000x600 with two `kitty` clients and the
shipped configuration, clicking at (100,100) through the eval channel swapped the colours
exactly:

```
row 300          active (#4c7899)          inactive (#2f343f)
before click     x = 601, 602, 990, 991    x = 8, 9, 591, 592
after click      x = 8, 9, 591, 592        x = 601, 602, 990, 991
```

The test's own first attempt failed for a reason worth recording: the pointer starts at
(0,0) and its picture is drawn over the frame's top-left corner, so a pixel read there is
the cursor's outline, not the border.  The existing colour test had moved the pointer away
before rendering and I had not; the new test now parks the pointer first and says why.

**Not in this slice.**  A focus change made by a plugin or a third party outside these
paths still waits for the next layout; giving `cf:focus-surface` a generic seam for it is
a framework change, not a rattoon one.  And a press that lands on a *layer surface* now
redraws the chrome with no window focused -- correct, since the keys really did leave the
windows, but it is the first time a bar click recolours every frame.  Suite: 43 suites / 1359 tests
green.
