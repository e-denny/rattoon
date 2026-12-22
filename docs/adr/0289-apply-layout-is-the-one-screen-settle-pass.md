# D289 — apply-layout is the one screen settle pass

**Date:** 2026-12-22
**Status:** accepted; unit tests only, no hardware needed.
**Slice:** the Screen settle module (`rattoon/src/settle.lisp`)

**Context.** `apply-layout` and `sync-decorations` were two independently callable
passes over the same frame rectangles.  Both walked every output, region, group and
frame, and both computed `workspace-frame-rects`; callers chose the order — `set-decoration`
synced before layout because the decoration changes the content inset, `set-frame-maximized`
called layout and then synced again, and `assign-client` poked `frame-decoration` ahead
of layout to get a correct first frame.  A frame's border and bar are the client's inset,
so the split could place a client from a stale decoration and draw chrome from a stale
rectangle.  The inset arithmetic (`frame-content-insets`, `frame-content-rect`,
`frame-bar-rect`) also lived in `decoration.lisp` beside the node painter, so the
geometry was public while its ordering was every caller's business.

**Decision.** `rattoon/src/settle.lisp` owns the Screen settle pass, behind one exported
operation.

1. **One exported pass.** `apply-layout` resolves every visible Frame's Decoration from
   its shown client's Window rule, computes its frame, content and bar rectangles once,
   places and configures its clients, paints its chrome from those same rectangles, hides
   non-selected Groups' chrome unless a workspace transition owns them, and requests one
   frame.  It returns `(values compositor arrangement)`, where the arrangement is an
   ordered list of per-Frame plists `(:frame :rect :content :bar :active :visible)`.
   Callers that command the screen take the first value; the property test reads the
   second instead of recomputing geometry.  Layout-change animation stays a wrapper:
   capture the old rectangles, call the settle pass, animate the difference.
2. **Chrome-only is internal.** `refresh-chrome` is the private branch for a Keyboard
   focus that is not a Window in a Frame and the finish of a workspace transition:
   it resolves Decorations and repaints chrome from frame rectangles without placing
   clients or sending configures.  `sync-decorations` is retired from `rattoon`'s
   exports and no longer exists as a separate pass; `set-decoration`, `set-frame-maximized`
   and `begin-configuration` no longer call it.
3. **Geometry has one home.** `frame-content-insets`, `frame-content-rect` and
   `frame-bar-rect` move from `decoration.lisp` to `settle.lisp` and are internal:
   `frame-content-rect` and `frame-bar-rect` are removed from `rattoon`'s exports.
   Decoration keeps the values and the node painter (`sync-frame-decoration` accepts the
   content rectangle from the settle pass, falling back to the same arithmetic for a
   standalone resync), and `frame-drawing-decoration` stays in `decoration.lisp`.
4. **The workaround goes.** `assign-client` no longer pokes `frame-decoration` before
   layout; the settle pass resolves it before the content rectangle that places the
   client, so a newly mapped window is inset on the first frame without a special case.

**Consequences.** The order "resolve Decoration, compute frame/content rectangles,
place clients, paint chrome, request one frame" is stated once in one module, and a new
change path calls `apply-layout` instead of copying the sequence.  A frame's chrome and
client content cannot disagree about its rectangle, and the first frame after a map no
longer needs `assign-client` to anticipate the layout.  `sync-decorations`,
`frame-content-rect` and `frame-bar-rect` leave the public control surface; internal code
and tests use the internal helpers or the arrangement.  **Screen settle** is in
`docs/GLOSSARY.md`; D286's focus ownership stands, with its note about the exported
`sync-decorations` updated.  D291 later removes the residual `apply-workspace-layout`
path that still placed clients before the settle pass, completing the single placement
order this decision states.

**Evidence.** `wayland.test.rattoon` gains
`apply-layout-returns-the-arrangement-it-settled`, which checks the second value and that
the client sits in the content rectangle the decoration resolves to; the suite reports
319 tests, 0 failed, 0 skipped.  The existing decoration, focus, maximize, animation and
pixel tests pass unchanged under the single pass.  The full suite reports 58 suites,
1,644 tests, 0 failed, 0 skipped; `scripts/check-loads.sh` loads all six systems and
reports `purity: no libwayland or libwlroots in the image`, and `scripts/purity-check.sh`
reports `purity: ok`.
