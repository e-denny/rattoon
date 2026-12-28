# D312 — Layout policy options place new frames and centre the strip

**Date:** 2026-12-27
**Status:** accepted; unit and headless tests only, no hardware needed.
**Slice:** layout policy options (`rattoon/src/layout.lisp`,
`rattoon/src/config-support.lisp`, `rattoon/src/frame.lisp`,
`rattoon/src/workspace.lisp`, `rattoon/src/drag.lisp`,
`rattoon/src/layouts/master-stack.lisp`, `rattoon/src/layouts/dwindle.lisp`,
`rattoon/src/layouts/scrolling.lisp`, `rattoon/src/package.lisp`,
`tests/unit/config.lisp`, `tests/unit/windows.lisp`, `tests/unit/rattoon.lisp`, `docs/`)

**Context.** Phase 3.1 of the Umbriel configuration plan asks for layout options, and
the plan's first suggested slice is the arithmetic-only subset: the master column's
position and how a newcomer joins it, dwindle's split axis and side, and the scrolling
strip's alignment.  Rattoon already had master count/ratio and scrolling extent
presets; the remaining options change geometry or insertion order rather than adding a
policy language.  Every default must preserve the existing picture when the option is
omitted, including the master column on the left and the strip's left-then-right-edge
alignment.

**Decision.**

1. **The master column can sit left, right or centred, and new frames can choose their
   end.** `MAKE-MASTER-STACK-LAYOUT` and `(set-default-layout :master ...)` accept
   `:position` (`:left`, the default; `:right`; `:center`), `:new-on-top` and
   `:new-becomes-master`.  `:center` splits the stack into equal side columns with the
   first `floor(stacked/2)` stack frames on the left and the rest on the right, so a
   single stack frame sits on the right and the master column stays centred.
   `:new-on-top` inserts a frame immediately after the masters (top of the stack);
   `:new-becomes-master` inserts it at the front of the master column, pushing the old
   last master into the stack and winning when both are set.  The master dividers for
   right and centre are returned by `LAYOUT-BOUNDARIES` too, using the existing
   `:master-ratio` drag target; a boundary plist may carry `:ratio-base` and
   `:ratio-scale` so an inverted or split relation between pointer coordinate and
   ratio still lands on the drawn line.
2. **Dwindle can preserve a split's axis and open toward the pointer.**
   `MAKE-DWINDLE-LAYOUT` and the `:dwindle` layout accept `:preserve-split` and
   `:new-toward-cursor`.  `:preserve-split t` keeps the parent split's axis when a leaf
   is split again (a root leaf still splits `:row`) instead of alternating axes.
   `:new-toward-cursor t` puts the new frame before the anchor when the pointer lies in
   the anchor frame's left half (`:row`) or top half (`:column`), and after it otherwise;
   with no compositor or no current frame rectangle the old after-placement remains.
3. **The scrolling strip can centre itself or its focused column.**
   `MAKE-SCROLLING-LAYOUT` and the `:scrolling` layout accept
   `:center-underfull-strip` (default NIL) and `:center-focused` (`:never`, the default;
   `:always`; `:on-overflow`).  `:center-underfull-strip t` centres a strip narrower
   than the region instead of leaving it against the left edge.  `:always` centres the
   focused column even when the strip fits; `:on-overflow` centres it only once the
   strip is wider than the region and clamps the offset to `[0, total - region-width]`
   so no edge is uncovered.  The same offset arithmetic feeds `LAYOUT-BOUNDARIES`.
   `:default-extent-fraction` is accepted as an alias for `:default-extent`; the range
   stays capped at 1 because a column wider than the region is clamped to the region,
   which is an intentional difference from Umbriel's wider range.
4. **Two protocol generics carry the new insertion questions.**
   `LAYOUT-INSERTION-INDEX (layout group)` answers where a new `:column` frame goes
   (`NIL` keeps appending; master-stack answers 0 for `:new-becomes-master` and the end
   of the master column for `:new-on-top`), and `LAYOUT-SPLIT-PLACEMENT (layout group
   frame)` returns the split direction and whether the new frame goes before the anchor.
   `CONTAINER-INSERT-FRAME` and `WORKSPACE-INSERT-FRAME` gained `:before` to build that
   order without touching the tree's split ratios or existing frame identities.
5. **Validation and compatibility.** Key values accept keywords and strings through
   `parse-master-position-value` and `parse-scrolling-center-value`; an unknown position
   or centring policy signals an error naming the option so a configuration load fails
   at `--check-config`.  All new defaults reproduce the pre-existing geometry,
   insertion and strip alignment.

**Consequences.** A user can place the master column on either side or in the middle,
choose whether a new window joins the stack top or becomes a master, keep a dwindle
split's axis or open toward the pointer, and centre a scrolling strip or its focused
column.  Existing configurations draw exactly as before.  The remaining Phase 3.1
pieces are the global layout keys (`:new-exits-fullscreen`, `:client-maximize`,
`:struts`), scrolling `:center-on-overview-select`/`:scroll-step` and the wider extent
range; stacking drop zones remain a feature gap until rattoon gains region placement.

**Evidence.** New tests by D312: 2 in `wayland.test.config` (options reach the policy and
unknown choices are refused by name), 5 in `wayland.test.windows` (dwindle
preserve-split, master insertion order, underfull-strip centring, focused-column
centring, on-overflow centring and the default-extent alias) and 5 in
`wayland.test.rattoon` (master position arithmetic, the centred one-stack case, centred
dividers, right-divider drag and cursor-side dwindle insertion; the existing layout
refusal test also gained the two validation cases).  Targeted run:
`3 suites, 473 tests, 0 failed, 0 skipped`; full suite:
`58 suites, 1727 tests, 0 failed, 0 skipped`; `check-loads` and `purity-check` green.
Docs updated in `docs/config-and-control.md` §5.7, `docs/GLOSSARY.md`,
`docs/rattoon-architecture.html` and `docs/umbriel-config-plan.md`.
