# D356 — A client commit during a workspace transition stays on the animation path

**Date:** 2027-01-01
**Status:** accepted; unit tests only, no hardware needed.
**Slice:** `rattoon/src/compositor.lisp`, `rattoon/src/animation.lisp`,
`tests/unit/rattoon.lisp`

**Context.** On a session with four terminals in workspace 1 and one in workspace 2,
switching to workspace 2 with `:workspaces '(:style :slide)` showed the second workspace
sliding in and then a one-frame flash of the workspace 1 terminals at their resting
positions just before they disappeared.  A commit during a workspace transition was
treated as an ordinary commit: `ON-SURFACE-COMMIT` called `resync-frame-decoration` and
`resync-window-position`, which put the committing frame's chrome and client node back at
the frame's rest rectangle.  The transition's update callback overwrote those positions
on its next tick from the positions captured at the start, so the commit only showed for
the frames between the commit and the next animation tick.  The commits arrive while the
slide runs for two reasons: focus change redraws in the terminal clients, and
`synchronize-window-suspensions` sends the xdg-toplevel suspended-state configure as a
window slides off the output, toggling with the next frame when the commit has moved the
node back on screen.  The outgoing workspace's windows are still visible during the
slide, so a reset to rest is drawn over the incoming workspace for one refresh.

**Decision.**

1. **Both workspaces are owned by the transition until its finish.**
   `SELECT-WORKSPACE` adds the incoming workspace beside the outgoing one to
   `COMPOSITOR-TRANSITION-GROUPS` while a workspace animation is active, and the
   transition's finish callback releases both.  The settle and refresh passes already
   treat a transition group as owned by the animation; a selected incoming workspace is
   settled normally either way.
2. **A commit does not re-place a frame the transition owns.**  `ON-SURFACE-COMMIT`
   treats a frame whose workspace is in `COMPOSITOR-TRANSITION-GROUPS` the same way as a
   frame with an in-flight `:layout-frame` animation: it refreshes the client's
   window-geometry clip from the commit (D254) and skips `resync-frame-decoration` and
   `resync-window-position`.  The commit still updates the client's buffer, damage and
   frame callbacks; only placement and chrome geometry stay with the animation.
3. **The finish order stays D341's.**  The finish still hides the outgoing workspace
   before restoring both workspaces' node state, so the restored rest geometry is never
   visible.

**Consequences.** A focus redraw, a suspended-state response or any other client commit
during a slide, fade or reveal leaves both workspaces on the animation path; the outgoing
workspace no longer flashes back to its rest rectangle and the incoming workspace does
not jump to its destination before the motion ends.  Suspension state for an outgoing
workspace settles once as it leaves the output instead of toggling on every commit.
Commits outside a transition still reconcile decoration and position as before, and
window-geometry clips still follow a client's new buffer during the motion.

**Evidence.** `wayland.test.rattoon` gains
`a-client-commit-during-a-workspace-slide-keeps-the-node-on-its-path`, which commits both
workspaces half way through a slide and checks both nodes stay on their animation paths,
then checks the finish still hides the old one, shows the new one and clears the
transition list.  The targeted suite reports `1 suite, 460 tests, 0 failed, 0 skipped`.
