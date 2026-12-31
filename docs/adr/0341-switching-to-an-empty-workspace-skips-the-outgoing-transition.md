# D341 — Switching to an empty workspace skips the outgoing transition

**Date:** 2026-12-30
**Status:** accepted; unit and headless tests only, no hardware needed.
**Slice:** Workspace redesign slice 3 amendment (`rattoon/src/compositor.lisp`,
`rattoon/src/animation.lisp`, `tests/unit/rattoon.lisp`)

**Context.** With workspace motion enabled (the shipped configuration uses
`:workspaces '(:style :slide ...)`), `SELECT-WORKSPACE` kept the outgoing workspace's
clients and chrome visible while the transition ran.  When the destination workspace was
empty there were no incoming nodes to transition to, so the outgoing workspace was left
on screen while it slid away against a blank destination, which reads as the old
workspace flashing back over an empty workspace.  The transition finish also restored
the outgoing nodes to their resting positions and opacity while they were still visible,
just before hiding them, leaving a restore-before-hide window in the cleanup sequence.

**Decision.**

1. **An empty destination workspace changes instantly.** `SELECT-WORKSPACE` starts a
   transition only when the destination has visible clients (and a positive workspace
   duration exists).  With an empty destination it hides the outgoing workspace before
   selecting the new one and starts no workspace animation.  Switching to an occupied
   workspace keeps the configured fade, slide and reveal transitions unchanged.
2. **The transition finish hides the outgoing workspace before restoring its node
   state.** `ANIMATE-WORKSPACE-TRANSITION` removes the outgoing workspace from the
   transition list, hides its clients and chrome, and only then restores positions,
   opacity, clips and effects for both workspaces.  The hidden workspace's node state is still
   restored so it can be shown again at its layout geometry; it is never visible at that
   geometry for a cleanup frame.

**Consequences.** Switching from a populated workspace to an empty one shows the empty
workspace immediately with no outgoing flash.  Transitions between occupied workspaces
retain their motion and end with the outgoing workspace hidden, its state restored, and
no outgoing workspace left in the transition set.
