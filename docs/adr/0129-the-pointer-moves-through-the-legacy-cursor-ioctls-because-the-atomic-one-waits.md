# D129 — The pointer moves through the legacy cursor ioctls, because the atomic one waits

**Date:** 2026-11-30
**Status:** changed and tested: **613 tests, 0 failed**; `drm-gate` 55 checks, 0 failed;
`gate.sh` 27 passed, 2 skipped; `check-loads` and purity clean.  Not yet walked on the
card: the run that answers it is D127's walk, a fourth time.
**Slice:** the asynchronous cursor update -- D83's leftover, which D128 named as the real
answer and could not be, because it is its own measurement

The third walk (`/tmp/cursor-scale2c.log`) put the pointer on the plane and the log said
exactly what the previous two runs had been unable to say:

    437 frames over 23.6 s, every one `dmg=empty ... flip=none cursor=plane`
    libinput: event processing lagging behind by 28-47ms  (rate-limited after five)

23 cycles a second with **no flips at all** means the cycle itself was the cost, and the
only new work in it was the pointer's commit.  This mode is 3840x2160 at **30 Hz** (D126
measured `gap 32-34 ms`), so a *blocking* atomic commit costs a whole frame; one commit per
cycle therefore makes the compositor a 23 Hz loop, and everything sharing the loop -- the
window's position during a drag, a client's configure, a resize -- updates at 23 Hz on a
30 Hz panel.  That is what "the terminal is jagged when you move it" is.

**The number that should have said so was wrong.**  The first line of the run said
`cursorwait=0.0ms` while the slow-commit line beside it said 5.3 ms: `stats-line` passed
*seconds* to a formatter that prints milliseconds.  Fixed here, because a unit bug in the
one field that measures a latency is a latency nobody measures.

**What changed.**  The pointer is shown through the legacy cursor ioctls, which are
asynchronous by design and are how a hardware pointer is meant to be moved:

- `drmModeSetCursor` names the picture (`set`), `drmModeMoveCursor` puts it somewhere
  (`move`), and handle 0 is the call's way of hiding it.  The kernel translates both into
  the same plane update the atomic request makes, with `legacy_cursor_update` set, so the
  driver may apply them without the synchronous tail.  Our picture is a linear dumb buffer
  with a handle, which is exactly what the ioctl takes, and the picture rules D110 measured
  (64x64 and up, whole) are the plane's rules and still apply.
- **A commit that changes nothing sends nothing.**  The scanout remembers the handle, size
  and position the plane last accepted; a frame that asks for the same ones does no ioctl
  at all, and `cursor-moves` counts only what was actually sent.  During a window drag
  every frame asks for the pointer, and only the frames the pointer moved in should reach
  the kernel.
- **The atomic commit is the fallback, chosen once.**  A card that refuses the asynchronous
  pair (EINVAL, ENOSYS) keeps the blocking path, the refusal is remembered
  (`cursor-legacy-failed-p`) so it is not retried per frame, and the run says why once
  (`format-cursor-legacy-refusal`).  A refusal on the frame it happened falls back on that
  frame, so the pointer never disappears.
- **What the screen was told is forgotten when the screen is re-programmed.**  A VT switch
  is not ours to keep state across: `drm-scanout-forget-cursor-screen` clears the picture
  and position (and the refusal, since a card that said no while somebody else owned the
  screen may say yes now), which is called from `forget-vt-screen-contents`.

**The tests had to move.**  D127's first card run failed because the recording scanout
replaced `drm-scanout-commit-cursor` -- so the lines between the arguments and the ioctls
were executed by no test at all.  The recording scanout now answers the three things the
real method may reach for (the two legacy ioctls, the atomic fallback, the atomic hide) and
the *choice* between them is what the tests assert: the arrow test demands a `set` and a
`move` and no atomic commit; the hidden-pointer test demands a `set` with handle 0; the
refused-commit test demands that both paths refusing is a counted refusal and not a
signal; a new test pins "a pointer that has not moved is not sent again"; another pins the
card that refuses the legacy pair (one atomic commit, the refusal remembered, and the pair
not asked again on the next frame).

**What this does not do.**  It has not been on the card yet -- the fourth walk is the
evidence.  A **dma-buf** pointer still goes through the blocking atomic commit (a GPU
client's cursor image cannot be named to the legacy ioctl without deciding what the ioctl
does with a tiled handle, and that is a question for its own run), so a GPU-backed pointer
is still committed the slow way; it changes rarely, and the skip-if-unchanged rule keeps it
to the frames it actually moves in.  Nothing here is async flip, in-fence, or overlay
plane work.

**The lesson.**  A synchronous ioctl in the frame path does not cost "a bit more per
frame": it *sets the loop's rate*, and every subsystem sharing the loop inherits it.  A
pointer is the one thing whose rate must be the screen's, not the syscall's -- so the call
that moves it has to be the one designed not to wait, and the measurement that says so is
the frame rate with no flips in it.
