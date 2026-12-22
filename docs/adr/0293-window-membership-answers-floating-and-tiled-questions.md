# D293 — Window membership answers the floating and tiled questions

**Date:** 2026-12-22
**Status:** accepted; unit tests only, no hardware needed.
**Slice:** the Window membership module (`rattoon/src/membership.lisp`) and its drag callers

**Context.** D290 made `window-membership` the one lookup for where a window is, but two
location questions still lived in `rattoon/src/drag.lisp`: `floating-frame-of-client`
walked output → region → group → frame again to find the non-maximized floating frame a
drag or nudge moves, and `tiled-window-p` called both `window-frame` and that walk to
answer one yes/no for a client-requested move or resize. The two walks also disagreed
about what "floating" means: `window-membership`'s floating slot tested membership in
`workspace-floating-frames`, while the drag walk tested `workspace-floating-frame-p`,
which also counts a frame held by a `:floating` layout. So the same question had two
answers, and a `:size` rule could not reach a `:floating`-layout frame.

**Decision.** `rattoon/src/membership.lisp` owns the floating and tiled location queries,
behind the same internal interface and with no new export.

1. **One definition of floating.** `window-membership`'s first floating slot and the new
   movable query both test `workspace-floating-frame-p`, so an explicit floating frame
   and a `:floating`-layout leaf are both floating memberships. This changes
   `window-floating-slot` for `:floating`-layout frames: it now finds them, and
   `size-floating-window` reaches their rectangle; drag behavior is unchanged because
   it already treated those frames as floating.
2. **Two slot queries.** `window-floating-slot` remains the first floating
   `(REGION GROUP FRAME)` slot, including a maximized frame, because a maximized floating
   frame still has a rectangle a size rule writes. `window-movable-floating-slot` is the
   first slot whose frame is floating and not maximized, as `(REGION GROUP FRAME)`,
   derived once from `window-membership`'s slot list; both share the internal
   `movable-floating-slot-p` filter. A drag or nudge asks this query and a maximized
   floating frame has no movable slot.
3. **The tiled predicate moves.** `tiled-window-p` moves from `drag.lisp` to membership
   with the same answers from one `window-membership` lookup: a client the model does not
   hold is not tiled, a framed tile is tiled, an ordinary floating frame is not tiled, a
   tagged client with a movable floating slot is not tiled, and a maximized floating
   frame is arrangement-owned like a tile. `floating-frame-of-client` is deleted rather
   than kept as an alias (D287 style); `focused-floating-frame` and the grab-ended move
   and resize writers use `window-movable-floating-slot`, and `commit-floating-rect`
   takes the slot the caller already found instead of looking it up a second time.
4. **The rest of the walks stay put.** The coordinate hit tests (`floating-frame-at`,
   `tab-at`, `frame-chrome-hit`) and the rendering walks in `settle.lisp` and
   `overview.lisp` are untouched; this slice is the window-location questions, not the
   selected-group hit-test traversal D290 explicitly left alone.

**Consequences.** Every floating and tiled window-location question is answered by
`membership.lisp` with one definition of floating and one traversal, so a caller cannot
disagree with another about whether a frame is floating or movable. The public surface
does not change; the module stays internal. A `:size` rule now resizes a frame whose
group runs the `:floating` layout, which is the visible correction from aligning the
floating rule. Direct callers inside rattoon use one slot lookup per gesture, and
`tiled-window-p` no longer performs two lookups.

**Evidence.** `wayland.test.rattoon` gains
`a-floating-layout-frame-is-a-floating-membership` and
`a-maximized-floating-frame-is-not-movable`, checks the movable and tiled answers in
`one-membership-lookup-answers-tags-and-floating-together`, and adds
`a-size-rule-resizes-a-window-in-a-floating-layout` for the end-to-end correction. The
rattoon suite reports 1 suite, 328 tests, 0 failed, 0 skipped; the full suite reports 58
suites, 1,653 tests, 0 failed, 0 skipped. `scripts/check-loads.sh` loads all six systems
and reports `purity: no libwayland or libwlroots in the image`, and
`scripts/purity-check.sh` reports `purity: ok`.
