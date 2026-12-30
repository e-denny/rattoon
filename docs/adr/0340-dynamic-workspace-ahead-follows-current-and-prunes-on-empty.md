# D340 — Dynamic workspaces keep the next workspace ahead and prune it on empty

**Date:** 2026-12-30
**Status:** accepted; unit and headless tests only, no hardware needed.
**Slice:** Workspace redesign slice 3 amendment (`rattoon/src/workspace.lisp`,
`rattoon/src/compositor.lisp`, `tests/unit/rattoon.lisp`, `tests/unit/windows.lisp`)

**Context.** The dynamic workspace set is meant to make room in front of the user: a
client added to the workspace being shown leaves an empty workspace waiting next to it.
The first implementation found any empty workspace after the selection and, when it had
to create one, used the lowest free number on the output.  If an earlier workspace had
been pruned, adding a client to workspace 2 created workspace 1 before it instead of
workspace 3 after it, and a workspace emptied by its last client only lost the empty
workspaces after it when the next cycle happened to prune.  An empty ahead workspace
also needs to go as soon as the workspace before it is emptied so the workspace row does
not keep a placeholder for the workspace the user already left.

**Decision.**

1. **Adding a client to the selected dynamic workspace ensures an empty workspace after
   it.** `WORKSPACE-ADD-WINDOW` calls `OUTPUT-ENSURE-EMPTY-AHEAD` when its workspace is the
   output's selection, and `ASSIGN-CLIENT` still calls it for a frame-targeted addition.
   An existing empty workspace after the selection is reused.
2. **A newly created ahead workspace takes the next free number after the selected
   workspace, not a freed lower number.** `OUTPUT-NEXT-WORKSPACE-NUMBER-AFTER` starts at
   one more than the selected workspace's number and skips occupied numbers and names.
   Adding a client to workspace 2 therefore creates workspace 3 even when workspace 1 is
   no longer present; the general lowest-free rule for explicit workspace creation is
   unchanged.
3. **Emptying a dynamic workspace removes the empty dynamic workspace immediately after
   it.** `WORKSPACE-REMOVE-WINDOW` calls `OUTPUT-REMOVE-EMPTY-WORKSPACE-AFTER` once the
   last client has left.  The removed workspace must be empty, dynamic, not selected and
   not the leading `:EMPTY-ABOVE` workspace; the emptied workspace itself stays so the
   user is not moved off the screen they are on.  The cycle-wide prune remains for other
   empty dynamic workspaces, but preserves the empty workspace immediately after a
   selected workspace that holds a client -- otherwise each reactor cycle would remove
   the workspace that the next launch or switch expects to find.
4. **The assignment order keeps the ahead workspace from being pruned before use.**
   `ASSIGN-CLIENT` removes the client from its old memberships and prunes empty dynamic
   workspaces before adding the client to the destination, which is selected and therefore
   protected; the destination's add then creates the ahead workspace, and the later
   ensure call reuses it.

**Consequences.** A dynamic session behaves as a ladder: adding a client to workspace 1
creates empty workspace 2, the cycle prune keeps it while workspace 1 has a client,
adding one to workspace 2 creates empty workspace 3, and closing the last client on
workspace 2 removes the empty workspace 3 while workspace 2 stays selected.  Declared
persistent workspaces and fixed `--workspaces` inventories are unaffected, and
`OUTPUT-ENSURE-EMPTY-AHEAD` remains the single place that chooses the ahead workspace.
