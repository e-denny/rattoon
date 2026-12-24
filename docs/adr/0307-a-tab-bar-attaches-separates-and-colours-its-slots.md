# D307 — A tab bar attaches, separates and colours its slots

**Date:** 2026-12-23
**Status:** accepted; unit and headless pixel tests only, no hardware needed.
**Slice:** appearance tab-bar attach/gap and colour table (`rattoon/src/decoration.lisp`,
`rattoon/src/settle.lisp`, `rattoon/src/workspace.lisp`, `rattoon/src/compositor.lisp`,
`rattoon/src/config-support.lisp`, `rattoon/src/motion.lisp`,
`rattoon/src/animation.lisp`, `rattoon/src/package.lisp`)

**Context.** Umbriel's `[appearance.tab_bar]` has `attach` (`none`, `joined` or
`framed`) and `gap` to say how the bar meets its window, and `[colors.tab_bar]` colours
tab slots and labels by state. Rattoon's bar had always been drawn inside the frame's
border on the frame background, with the active tab marked by a two-pixel accent line
and no separate slot fills. This finishes the Phase 2.4 tab-bar options; the shared
palette setter is Phase 2.5.

**Decision.**

1. **`:attach` and `:gap` on `DECORATION`.** `DECORATION` gains `ATTACH` (default
   `:framed`, preserving rattoon's previous picture; Umbriel defaults to `:none`) and
   `GAP` (default `-1`, writing `:none` only; -1 follows the group's layout gap), with
   exported accessors `DECORATION-ATTACH` and `DECORATION-GAP`. `:framed` keeps the bar
   inside the border rings and the window rectangle as the whole frame. `:joined` and
   `:none` put the bar outside the border rings, spanning the frame's full width at its
   outer edge; `:joined` has no gap and `:none` separates the bar from the window by the
   gap. `FRAME-WINDOW-RECT` is the rectangle the window background, border rings and
   shadow follow; `FRAME-CONTENT-INSETS` and `FRAME-CONTENT-RECT` add the bar height and
   the `:none` gap on the bar's side, and `FRAME-BAR-RECT` answers the outer bar rectangle
   for those modes. `RESOLVE-FRAME-DECORATION` replaces a -1 gap with the group's
   effective layout gap before geometry is computed; a decoration measured on its own
   treats a negative gap as zero. The client's rounded corner clip keeps the two bar-side
   corners square for a `:framed` bar but rounds all four for a bar outside the border.
2. **The bar fill and slot fills are ordinary decoration nodes.** A `BAR-FILL` rectangle
   is created with the rest of the frame's chrome and included in the one decoration node
   list used by hiding, removal and animations. When the bar is outside the window
   background it always draws the strip behind the bar, in `:tab-bar-gap` when set or the
   frame's active/inactive background colour otherwise; when the bar is framed it draws
   only if `:tab-bar-gap` paints the space between slots. `:joined` extends the fill one
   radius behind the window's rounded seam corners so the seam reads straight with the
   single-radius rectangle node rattoon draws. Per-tab slot fills are rectangle nodes
   created beside the tab text nodes and pruned with them when a scrolling run moves.
3. **The tab-bar colour table on `DECORATION`.** `DECORATION` gains
   `:tab-bar-background`, `:tab-bar-text`, `:tab-bar-active`, `:tab-bar-active-text`,
   `:tab-bar-active-unfocused`, `:tab-bar-active-unfocused-text` and `:tab-bar-gap`,
   all defaulting to `NIL` with exported `DECORATION-TAB-BAR-*` accessors. A multi-client
   strip fills the shown tab with the active colour in the focused frame or the
   active-unfocused colour in another frame, fills other tabs with the background colour,
   and colours labels with the matching text entry; each `NIL` leaves the previous frame
   or title colour showing and draws no slot fill, so an omitted table reproduces the
   previous picture. A coloured active slot replaces the two-pixel accent line under the
   shown tab. A single-client frame's title bar keeps the existing title colours and
   frame background; the cycle buttons use `:tab-bar-text` when set and the active or
   inactive title colour otherwise. `CONFIG-DECORATION-PLIST` accepts a colour string,
   an integer or `NIL` for each table entry and refuses a malformed colour naming the
   option; `:tab-bar-urgent` and `:tab-bar-urgent-text` are refused by name because
   rattoon has no urgency state for hidden tabs.
4. **Validation, rules and reset.** `:attach` accepts `:framed`, `:joined` and `:none`
   (keywords or strings), `:gap` an integer from -1 to 500, and every value lives on
   `DECORATION`, so a window rule's `:decoration` plist can override it and a reload that
   omits the keys restores the defaults through the existing decoration reset.

**Consequences.** A configuration can set the bar's attachment and spacing and paint the
tab-bar colour table from `SET-DECORATION` or a window rule with no schema or new
setter. Nothing changes when the keys are omitted: `:framed` keeps the bar inside the
border, no bar fill or slot fill is drawn, and the accent line and existing title colours
remain. Known limits: `:joined`'s straight seam is approximated by extending the bar
fill behind the window corners because rectangle nodes have one corner radius; a `:none`
bar still paints a strip background (the frame background when no gap colour is given);
urgent colours are refused until hidden tabs can be urgent; slot corner radius, side tab
bars and title-bar buttons are not in this slice; no live renderer/VT/hardware gate was
run.

**Evidence.** `wayland.test.config` adds
`tab-bar-attach-gap-and-colour-settings-are-validated-and-reset`, covering stored attach,
gap and all seven colours, string attach spelling, refusal of an unknown attach, an
out-of-range gap, a malformed colour and the urgent keys, a window-rule override and
reset on reload (37 tests). `wayland.test.rattoon` adds
`tab-bar-attach-and-gap-place-the-bar-and-window`, covering framed, joined and none
rectangle geometry at top and bottom, resolution of -1 to the group layout gap, a rule's
attach override and the outside bar fill node, and
`tab-bar-colours-fill-slots-and-colour-labels`, covering the gap pixel, active and
background slot pixels, active and normal text colours, the slot fill matching its tab,
the accent line giving way to the fill, and the active-unfocused slot and text colours
for an unfocused frame (365 tests). The existing raised-window stack test includes the
new bar-fill node in a frame's chrome block. The targeted run reports 2 suites, 402 tests,
0 failed, 0 skipped. The full suite reports 58 suites, 1704 tests, 0 failed, 0
skipped. `./scripts/check-loads.sh` loads all six systems and reports
`purity: no libwayland or libwlroots in the image`; `./scripts/purity-check.sh` reports
`purity: ok`; `./scripts/rattoon.sh --check-config rattoon/config/init.lisp` reports
`config: rattoon/config/init.lisp: loaded`; `git diff --check` is clean. No live
renderer/VT/hardware gate was run.
