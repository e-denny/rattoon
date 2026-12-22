# D291 — The settle pass is the only placement path

**Date:** 2026-12-22
**Status:** accepted; unit tests only, no hardware needed.
**Slice:** the Screen settle module (`rattoon/src/settle.lisp`) and the region visibility operation (`rattoon/src/region.lisp`)

**Context.** D289 made `apply-layout` the one screen settle pass and put the placement
order in `settle-group`.  A second placement path survived: `select-group` called
`show-workspace`, which reached `region-show` and then `apply-workspace-layout` before
`focus-change` settled, so a group switch placed and configured its clients twice.  The
first copy read `frame-drawing-decoration` without resolving the Decoration from the
Window rule, and painted no chrome.  `region-apply-layout` was exported but had no
caller in the source or the tests.  The two loops had already drifted, and the shadow
path made a group switch depend on statement order again.

**Decision.** `settle-group` is the only place that places and configures clients.

1. **Visibility is not placement.** `region-show` stays exported and both it and
   `show-workspace` change client node visibility only: a selected, visible group shows
   each frame's tab from `workspace-visible-clients` and hides the other members; a
   hidden or unselected group hides its clients.  They move no node, compute no content
   rectangle and send no configure.  `show-workspace` keeps the region-less branch for a
   group that has no region yet.
2. **The shadow pass goes.** `apply-workspace-layout` in `rattoon/src/workspace.lisp` is
   deleted and the unused `region-apply-layout` export is retired from `rattoon`'s
   package.  Every group switch continues to settle through `focus-change` and
   `apply-layout`; a caller that changes visibility alone must settle before it expects
   placement.
3. **Restore settles too.** `restore-state` is the one caller that shows a group without
   a following focus change.  When it changes a selection it calls `apply-layout` at the
   end, so restoring state on a live compositor still places the remembered group; at
   startup the frames are empty and the settle pass only requests a frame.
4. **D289's decoration fallback stays.** `resync-frame-decoration` and the content-rect
   fallback in `decoration.lisp` remain for the standalone chrome resync; this decision
   only removes the second placement path.

**Consequences.** A group switch places and configures each client once, in
`settle-group`, after the Decoration is resolved.  `region-show` and `show-workspace`
have one job -- the scene node's visibility -- and the settle pass has one job -- resolve
Decoration, compute the content rectangle, place and configure, paint chrome, request a
frame.  `region-apply-layout` leaves the public control surface, and the settle pass's
arrangement is the screen's only placement answer.  **Screen settle** in
`docs/GLOSSARY.md` now names placing and configuring clients among what the pass does,
and D289 records that this completes its single placement order.

**Evidence.** `wayland.test.rattoon` gains
`showing-a-group-only-toggles-visibility-until-settle-places`, which hides a group,
changes its layout to monocle, calls `region-select` and `region-show`, and checks that
the focused client becomes visible without moving and that `apply-layout` then places it
in the monocle slot.  The rattoon suite reports 1 suite, 322 tests, 0 failed, 0 skipped;
the full suite reports 58 suites, 1,647 tests, 0 failed, 0 skipped.
`scripts/check-loads.sh` loads all six systems and reports
`purity: no libwayland or libwlroots in the image`, and `scripts/purity-check.sh`
reports `purity: ok`.
