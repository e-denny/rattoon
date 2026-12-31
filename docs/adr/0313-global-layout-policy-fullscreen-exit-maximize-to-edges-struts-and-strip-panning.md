# D313 — Global layout policy: fullscreen exit, maximize to edges, struts and strip panning

**Date:** 2026-12-27
**Status:** accepted; unit and headless tests only, no hardware needed.
**Slice:** the remaining Phase 3.1 layout keys (`rattoon/src/layout.lisp`,
`rattoon/src/config-support.lisp`, `rattoon/src/config.lisp`,
`rattoon/src/compositor.lisp`, `rattoon/src/frame.lisp`, `rattoon/src/decoration.lisp`,
`rattoon/src/workspace.lisp`, `rattoon/src/maximize.lisp`,
`rattoon/src/window-commands.lisp`, `rattoon/src/focus.lisp`,
`rattoon/src/layouts/scrolling.lisp`, `rattoon/src/groups.lisp`,
`rattoon/src/package.lisp`, `tests/unit/config.lisp`, `tests/unit/windows.lisp`,
`tests/unit/rattoon.lisp`, `docs/`)

**Context.** D312 added the layout-policy options that change a policy's own geometry and
insertion order.  The three session-wide `layout.*` keys the Umbriel configuration calls
`new_exits_fullscreen`, `client_maximize` and `struts` describe behaviour rather than one
policy's arithmetic: they decide when a fullscreen window gives way to an arriving one,
what a client's own maximize request fills, and how far the region every layout divides
is inset from the layer-shell exclusive zones.  The scrolling layout's
`center_on_overview_select` and `scroll_step` keys likewise need the overview and a pan
action, not more offset arithmetic in one policy object.  Every default has to preserve
the picture before this slice: fullscreen stays fullscreen on arrival, client maximize
keeps the layout margin, no strut insets anything, an overview pick keeps the normal focus
alignment, and the strip has no manual pan.

**Decision.**

1. **Session-wide layout keys are validated on `SET-DEFAULT-LAYOUT`.**  The setter strips
   `:new-exits-fullscreen`, `:client-maximize` and `:struts` from its options, stores them
   on the `RATTOON-COMPOSITOR` (`COMPOSITOR-NEW-EXITS-FULLSCREEN`,
   `COMPOSITOR-CLIENT-MAXIMIZE`, `COMPOSITOR-STRUTS`), and keeps them for every group and
   every policy.  They are session-wide rather than per-region or per-workspace keys, so
   they live only on `SET-DEFAULT-LAYOUT`; a later call that omits one keeps its value and
   `BEGIN-CONFIGURATION` resets all three before a reload.  The parsers
   `PARSE-NEW-EXITS-FULLSCREEN-VALUE`, `PARSE-CLIENT-MAXIMIZE-VALUE`,
   `PARSE-LAYOUT-STRUTS-VALUE` and `PARSE-SCROLL-STEP-VALUE` accept keyword and string
   spellings and refuse an unknown choice naming the option, so `--check-config` fails at
   the offending form.
2. **`:new-exits-fullscreen` is a list of arriving-window kinds.**  `nil` (the default)
   disables it; `:tiled`, `:floating` or `:all`, a single kind or a list of them, selects
   the arrivals that make a workspace's fullscreen window leave fullscreen.  An arriving
   window is classified after it joins its frame: a frame in a floating list or a layout
   that floats is `:floating`, a tiled frame in a scrolling layout is ignored because the
   newcomer opens as a column beside the fullscreen one, and any other tiled frame is
   `:tiled`.  `:pinned` is refused because rattoon has no pinned window state.  The
   fullscreen client is taken out through `SRV:UNSET-TOPLEVEL-FULLSCREEN` and
   `SRV:TOPLEVEL-FULLSCREEN-ENDED` -- the same protocol state and hook a client's own
   unset request reaches -- and the policy runs on opening (`ASSIGN-CLIENT`), on a move or
   overview drag (`ASSIGN-CLIENT`), and when a minimized or scratchpad window returns to a
   group (`RESTORE-MINIMIZED-WINDOW`, `SHOW-SCRATCHPAD-WINDOW`).
3. **`:client-maximize` :COLUMN keeps layout maximize; :EDGES adds a borderless edges
   state.**  `:column` is the default and the existing maximize inside the layout margin.
   `:edges` makes a client's own maximize request (including a taskbar's) use a new
   `FRAME-MAXIMIZE-TO-EDGES-P` state on the frame: the frame takes the output's
   `OUTPUT-USABLE-AREA` without the session's struts or the layout margin, draws no
   border, outer ring, rounding or shadow, and keeps an enabled title bar at the top of
   that area with its height reserved above the content.  The output's usable area is the
   layer-shell area before struts; a region inside a split keeps its own rectangle because
   the whole output's area is not its area.  A floating window keeps normal floating
   maximize, and the compositor's own `TOGGLE-MAXIMIZED-WINDOW` key keeps normal layout
   maximize even when the policy is `:edges`.  Unmaximizing clears both flags, and
   `FRAME-DRAWING-DECORATION` and `WORKSPACE-FRAME-RECTS` read the same state so the
   drawn chrome and the rectangle cannot disagree.
4. **`:struts` insets the region tree inside the layer-shell exclusive area.**  The value
   is a plist of signed integer `:left`, `:right`, `:top` and `:bottom` logical pixels;
   missing edges are zero, and a non-integer value, unknown edge or malformed list is
   refused naming `:struts`.  `SYNC-USABLE-AREA` keeps `OUTPUT-USABLE-AREA` at the
   layer-shell rectangle (what `CF:ARRANGE-LAYER-SURFACES` records and what edges
   maximize fills) and resizes the region tree by the struts through `APPLY-LAYOUT-STRUTS`:
   positive edges reserve space inside the exclusive zones and negative edges let the
   layout extend beneath a panel or past the output edge, with at least one pixel in each
   dimension.  Because the region tree is inset, every placement that fills the region --
   tiling, a maximized frame, a floating frame and fullscreen -- inherits the struts in
   rattoon, which is a documented difference from Umbriel's rule that floating windows and
   popups ignore layout struts.
5. **Scrolling can centre an overview pick and pan by pixels.**  `:center-on-overview-select`
   (default NIL) stores the frame of the column picked in `OVERVIEW-SELECT` in the group's
   `:centered-frame` layout setting and `SCROLLING-EFFECTIVE-CENTER` treats that focused
   column as `:always` whatever `:center-focused` says; a focus move to another frame
   clears it so the normal rule returns.  `:scroll-step` is 1 to 1000 logical pixels
   (60 by default) and a new exported `SCROLL-LAYOUT` command takes `:direction :left` or
   `:right`: it moves the strip's manual `:scroll-offset` by that step, clamped to
   `[0, total-width]` so a strip no wider than the region has nowhere to pan and the pan
   never uncovers the region past the strip.  A manual pan and an overview-centred column
   are per-group state, cleared when focus moves to another frame (a tab switch inside the
   same column keeps them), and the pan is what `LAYOUT-FRAME-RECTS` and
   `LAYOUT-BOUNDARIES` both read.  This slice adds panning actions only; there is no
   free-pixel touchpad or drag-edge scroll in rattoon.

**Consequences.** A configuration can make arriving windows pull a fullscreen window back
to its tile, make a client's own maximize button fill the usable area to the edges while
keeping its title bar, reserve signed per-edge space for a panel that is not a layer
surface, and pan or overview-centre a scrolling strip.  Existing configurations draw and
behave exactly as before because every new default is inert.  The remaining Phase 3.1
items are the stacking drop zones, which wait for region placement, and the scrolling
extent range above 1, which stays refused because a column wider than the region is
clamped.

**Evidence.** New tests by D313: 2 in `wayland.test.windows` (the edges-maximized
rectangle ignoring the layout margin, and the `:scroll-step` range), 3 in
`wayland.test.config` (the session-wide keys, their reset on reload and the refusal of
unknown choices), and 7 in `wayland.test.rattoon` (positive and negative struts, struts
inside a layer exclusive zone, fullscreen exit on a tiled arrival and its default,
scrolling tiled arrival keeping fullscreen, client maximize to edges versus the
compositor key, strip panning by `:scroll-step`, and overview-select centring until a
focus move).  Targeted run: `3 suites, 485 tests, 0 failed, 0 skipped`; full suite:
`58 suites, 1739 tests, 0 failed, 0 skipped`; `check-loads`, `purity-check` and
`rattoon.sh --check-config rattoon/config/init.lisp` green.  Docs updated in `docs/config-and-control.md` §5.1 and
§5.7, `docs/GLOSSARY.md`, `docs/rattoon-architecture.html` and
`docs/umbriel-config-plan.md`.

**Amended by D342.** Struts still inset the layout area; the inset is applied to each workspace's area, not a region tree.
