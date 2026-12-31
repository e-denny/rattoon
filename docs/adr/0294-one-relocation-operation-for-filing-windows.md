# D294 — One relocation operation for filing windows

**Date:** 2026-12-22
**Status:** accepted; unit tests only, no hardware needed.
**Slice:** filing and relocation in `rattoon/src/compositor.lisp`

**Context.** Four paths move windows between region trees: remembering a departing
output, restoring one that returns (D205), replacing an output's tree with the
configuration's (D192), and removing an output. They repeated the same nested
leaf → group → window walk in `region-tree-clients` and `remember-output-windows`,
the same fallback from a recorded region and group name to the target's primary
region and selection in `install-region-tree-object`, `restore-output-windows` and
`remove-output`, and two different chrome cleanups: replacing a tree called
`remove-frame-decoration`, while removing an output called `hide-frame-decoration`
and left invisible nodes in the scene. `remove-output` also took its target from the
first output even when that was the output being removed, filing the windows back
into the tree that was about to disappear.

**Decision.** `rattoon/src/compositor.lisp` owns one relocation operation, with
`assign-client` still the only thing that mutates a membership (D145).

1. **One collector.** `region-tree-clients` remains the internal single walk over a
   region tree and returns `(CLIENT REGION-NAME GROUP-NAME)` records.
   `remember-output-windows`, `install-region-tree-object` and `remove-output` all
   call it instead of repeating the loop.
2. **One relocation operation.** The new internal
   `relocate-clients (compositor clients target &key discard-tree)` takes those
   records and a target that is either a `rattoon-output` or a `region-node` tree.
   For each record it finds the leaf matching the recorded region name in the target
   (falling back to the target's primary leaf), then the group matching the recorded
   group name in that leaf (falling back to the leaf's selection), and moves the
   client with `assign-client :focus nil :compositor compositor`. A record whose
   destination has no group is skipped; the return value is the number moved.
   Filtering non-live windows stays with the caller, because restoring a vanished
   output skips closed clients while the live-tree paths move what the tree holds.
3. **One chrome teardown, after the moves.** When `:discard-tree` is given, the
   operation snapshots the discarded tree's frames and calls
   `remove-frame-decoration` after the assignments. Removing after the moves matters
   because an output still in the compositor settles during `assign-client` and would
   draw the old frame's chrome again; snapshotting first matters because a dynamic
   group can be pruned during the moves. Both tree replacement and output removal now
   remove the old nodes rather than hiding them.
4. **Callers share the rule.** `restore-output-windows` selects the remembered shown
   group, filters its remembered records with `live-window-p`, and calls
   `relocate-clients` on the returning output. `install-region-tree-object` installs
   the new tree and its region outputs, then calls `relocate-clients` on the tree with
   `:discard-tree old`. `remove-output` chooses the first output other than the one
   being removed, remembers the departing output first, relocates its records through
   the same naming fallback with `:discard-tree old`, then removes the framework global
   and the model output and runs the usual usable-area and layout passes.
5. **No public surface change.** `relocate-clients` is internal; no exports are added
   or retired. The operation introduces no placement pass of its own: `assign-client`
   and the callers' existing settle calls remain the ordering (D289, D291).

**Consequences.** The region/group naming fallback and old-chrome cleanup have one
home for all four filing paths. A renamed region or group is resolved the same way on
restore, tree replacement and output removal, and `remove-output` now also matches a
region name on the remaining screen instead of always using its primary region. The
removed output's frame decoration nodes leave the scene instead of staying hidden,
and removing the first output files its windows onto the output that remains. The
remembered-output and restore behavior is otherwise unchanged; nothing is exported.

**Evidence.** `wayland.test.rattoon` gains
`relocating-recorded-clients-uses-the-named-region-and-group-fallbacks`,
`removing-the-first-output-files-its-windows-onto-the-next`,
`replacing-an-output-tree-removes-the-old-frames-chrome` and
`removing-an-output-removes-the-discarded-chromes-nodes`. The rattoon suite reports
1 suite, 332 tests, 0 failed, 0 skipped. The full suite reports 58 suites, 1,657
tests, 0 failed, 0 skipped. `scripts/check-loads.sh` loads all six systems and reports
`purity: no libwayland or libwlroots in the image`, and `scripts/purity-check.sh`
reports `purity: ok`.

**Amended by D342.** Relocation still shares one path for remembered windows and output removal; workspace removal/carrying moves whole workspaces together (D342).
