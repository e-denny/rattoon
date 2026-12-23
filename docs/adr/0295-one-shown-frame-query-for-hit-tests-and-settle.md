# D295 — One Shown-frame query for hit tests and settle

**Date:** 2026-12-22
**Status:** accepted; unit tests only, no hardware needed.
**Slice:** the Shown-frame query (`rattoon/src/membership.lisp`) and its hit-test, capture and settle callers

**Context.** Five paths repeated the same selected-group walk over the model:
`floating-frame-at` and `frame-chrome-hit` (`rattoon/src/drag.lisp`), `tab-at`
(`rattoon/src/compositor.lisp`), `capture-visible-frame-rects`
(`rattoon/src/motion.lisp`), and `settle-screen`/`settle-group`
(`rattoon/src/settle.lisp`). Each walked output -> leaf region -> selected group ->
`workspace-frame-rects` and destructured `(frame x y width height)` itself. D293's
floating-and-not-maximized rule was re-inlined in both pointer hit tests, a press called
`tab-at`, `floating-frame-at` and `frame-chrome-hit` separately so each recomputed the
screen's layout, and `settle-group` computed `workspace-frame-rects` again for the same
selected group. D290 and D293 had left the hit-test traversal alone. The names the
glossary lacked were **Shown frame** and the topmost frame rule.

**Decision.** `rattoon/src/membership.lisp` owns one internal Shown-frame query, with
one hit-test pick and one record shape read by hit tests, layout capture and settle.

1. **One query.** The internal `shown-frames (&optional compositor)` returns a fresh
   flat list of plists `(:frame :rect :group :region :visible)` in output, region and
   frame order. It covers every Frame of each leaf Region's selected Group, uses the
   Layout rectangle `workspace-frame-rects` reports, and sets `:visible` NIL when another
   maximized Frame in the same Group hides this one; the Frame is still listed because
   `settle-group` places and configures it. Unselected groups are omitted, and a group
   with no Frame contributes nothing. `group-maximized-frame` moves from `settle.lisp`
   to the membership module so the query and `refresh-group` share it.
   `movable-floating-frame-p (group frame)` is the one definition of the
   floating-and-not-maximized rule; `movable-floating-slot-p` delegates to it and the
   pointer hit tests ask it directly. The query stays stateless over the existing model
   and computes no second index.
2. **One topmost pick.** The internal `topmost-shown-frame (compositor frames
   predicate)` calls `predicate` with each record, skips records whose `:visible` is NIL
   and frames without a visible Scene node `frame-stack-index`, and returns the match
   with the highest stack index. `floating-frame-at`, `frame-chrome-hit`, `tab-at` and
   `cursor-shape-at` accept an optional `:frames` list defaulting to
   `(shown-frames compositor)`; the first three answer through
   `topmost-shown-frame`, and `tab-at` now chooses the topmost frame's tab when frames
   overlap. `floating-frame-at` and `frame-chrome-hit` use the Layout rectangle and
   `movable-floating-frame-p`, so the two inlined floating rules are gone. `tab-at`
   keeps its exported name and existing arguments work; no symbols are added or retired.
3. **Once per event.** `cf:on-pointer-button` and `update-cursor-shape` call
   `shown-frames` once per press or motion and pass that list to the hit tests and
   `cursor-shape-at`, so one event computes the layout once. A caller that does not pass
   `:frames` still gets the same answer from the query.
4. **Capture and settle consume it.** `capture-visible-frame-rects` iterates
   `shown-frames` and still prefers the drawn decoration rectangle when one exists,
   falling back to the Layout rectangle. `settle-screen` groups the query's records by
   region and passes the selected Group's records to `settle-group`, which no longer
   calls `workspace-frame-rects` and takes the rectangle and visibility from the record;
   `settle-screen` keeps its region-group walk for hiding non-selected Groups and
   respecting transition groups. The `apply-layout` arrangement keeps its shape and
   order. `refresh-chrome` and `refresh-group` remain as D289 left them.
5. **Scope and terms.** `boundary-at`, `frame-in-direction`, `floating-neighbours`,
   `floating-frame-current-rect`, `frame-visual-rect` and `overview`/`overview-frames`
   keep their own group-local walks. **Shown frame** is added to `docs/GLOSSARY.md`;
   `docs/rattoon-architecture.html` lists the query and its callers. D145 (only
   `assign-client` mutates memberships), D249 (hit only what is drawn), D158 (press
   modes), D289/D291 (settle order and arrangement), D290 and D293 stand.

**Consequences.** Hit tests, layout capture and the settle pass read one selection walk
and one rectangle computation, so a change to what a Region shows, to a Frame's Layout
rectangle or to the floating rule reaches every gesture and the screen together.
`tab-at` changes behavior only when frames overlap: the topmost frame's tab takes the
press instead of the first frame in group order. A press or motion computes the layout
once instead of once per hit test. `settle-group`'s interface now names the records it
settles; no export or control-surface symbol changes, and the query adds no state to
invalidate.

**Evidence.** `wayland.test.rattoon` gains
`shown-frames-answer-selected-groups-and-maximize-visibility` (selected versus
unselected group, floating and tiled records, Layout rectangles, maximize visibility,
split regions and screen order),
`shown-frames-match-the-settle-arrangement-and-hit-tests` (records against the
`apply-layout` arrangement, the floating and chrome hit tests with and without
`:frames`, and the tab hit test), and `tab-hit-prefers-the-topmost-shown-frame`
(overlapping frames choose the raised frame's tab). The rattoon suite reports 1 suite,
335 tests, 0 failed, 0 skipped. The full suite reports 58 suites, 1,660 tests, 0 failed,
0 skipped. `scripts/check-loads.sh` loads all six systems and reports
`purity: no libwayland or libwlroots in the image`; `scripts/purity-check.sh` reports
`purity: ok`. No hardware, VT or nested gate was run; this slice is unit-tested only.
