# D316 — Title-bar buttons lay out, hit-test and take their palette colours

**Date:** 2026-12-28
**Status:** accepted; unit and headless pixel tests only, no hardware needed.
**Slice:** Phase 2.3 title-bar buttons and colours (`rattoon/src/config-support.lisp`,
`rattoon/src/decoration.lisp`, `rattoon/src/compositor.lisp`, `rattoon/src/drag.lisp`,
`rattoon/src/config.lisp`, `rattoon/src/package.lisp`, `rattoon/config/init.lisp`,
`tests/unit/config.lisp`, `tests/unit/rattoon.lisp`, `docs/`)

**Context.** D301 completed the shadow switch and title-bar modes/alignment, but left
title-bar buttons deferred until the decoration node model could draw and hit-test
them: `:button-position`, `:buttons`, `:button-size`, `:button-gap`,
`:button-padding`, `:button-corner-radius`, `:button-glyph`, `:button-glyph-size`,
`:button-glyph-stroke` and `:button-background`, along with the nine button fill and
symbol colours that D309 refused by name. The frame decoration already owns rounded
rectangles for its background and tab slots and text nodes for its titles, but it had
no glyph primitives or per-button scene nodes for a title bar.

**Decision.**

1. **The ten button parameters live on `DECORATION` and validate through
   `CONFIG-DECORATION-PLIST`.** `BUTTON-POSITION` accepts `:left` or `:right`;
   `BUTTONS` is a duplicate-free list of `:minimize`, `:maximize` and `:close` (strings
   accepted) ordered from the title outward, and defaults to NIL so omitting the key
   keeps rattoon's previous buttonless bar where Umbriel's default lists all three.
   `BUTTON-SIZE` is -1 (derive from the bar's thickness) or 1..128; `BUTTON-GAP` is
   0..100; `BUTTON-PADDING` and `BUTTON-CORNER-RADIUS` are -1 (derive) or 0..100;
   `BUTTON-GLYPH` is `:always`, `:hover` (the default) or `:never`; `BUTTON-GLYPH-SIZE`
   is -1 or 1..128; `BUTTON-GLYPH-STROKE` is -1 or 0.5..16; `BUTTON-BACKGROUND` is a
   boolean defaulting true.  All are accepted by `SET-DECORATION` and a window rule's
   `:decoration` plist, included in `DECORATION-PLIST` so `DECORATION-OVER` carries
   them, and reset when `BEGIN-CONFIGURATION` restores `+PLAIN-DECORATION+`.
2. **Layout belongs to the frame's bar and never to a tab strip.** A single-client
   frame with a drawn horizontal bar places the buttons from the title outward; the
   last list entry sits at the bar's outer edge, so `:button-position :right` puts
   close at the right edge and `:left` puts it at the left edge while the list order
   still reads from the title.  `FRAME-BAR-BUTTON-LAYOUT` returns the same
   `(KIND X Y WIDTH HEIGHT)` list to the drawing and the hit test.  On a narrow bar the
   padding shrinks first, then the gap, and the innermost buttons that still do not fit
   are dropped, matching Umbriel's narrow-window behaviour.  A bar whose background is
   off and whose glyph is `:never` reserves no button row.  `FRAME-TITLE-AREA`
   subtracts the row's block width from the title's room beside the bar label padding,
   so left, center and right aligned titles clear the buttons.  A tab group keeps its
   tab strip; side bars (`:left`/`:right` bar positions) draw no window buttons.
3. **Buttons are decoration nodes with rasterized symbols.** `FRAME-DECORATION-NODES`
   gains button fill rectangles and image nodes for the three kinds, cached by raster
   parameters so an unchanged sync does not allocate a new image.  The fills use
   `:title-bar-close`/`-maximize`/`-minimize`, the resolved corner radius (-1 follows
   the frame radius) and the frame's corner shape.  The symbols are drawn into
   premultiplied ARGB8888 image nodes: an X for close, an outlined square for maximize
   and an underscore for minimize, at the configured glyph size and stroke.  Their
   colour is the kind's `-glyph` or `-glyph-hover` entry; `:button-glyph :hover` draws
   them only while the pointer is over the button or a press is held on it.  Existing
   node-hiding, raising, drag-opacity and removal lists include the button nodes.
4. **One hit test consumes presses and acts on release over the same button.**
   `FRAME-TITLE-BAR-BUTTON-AT` reads the last drawing's rectangle and decoration, and
   `TITLE-BAR-BUTTON-AT` picks the topmost Shown frame like `TAB-AT`.  A left press on
   a button is consumed and records the `(FRAME . KIND)` press; the release is
   consumed too, and runs the action only when the pointer is over the same frame and
   kind (otherwise it cancels).  Close asks the client to close, minimize removes the
   window into its group's minimized list, and maximize toggles the frame's maximized
   state.  A fixed-size window (both maximum size hints positive) has a disabled
   maximize button.  Pointer motion updates the hovered button on the two affected
   frames only, and the cursor stays an arrow over a button rather than the floating
   bar's move arrow.  No button scene node is hit-testable, so presses never leak to
   a client or start a drag.
5. **`SET-COLORS` owns the nine title-bar button colours.** `:title-bar-close`,
   `:title-bar-close-glyph`, `:title-bar-close-glyph-hover`,
   `:title-bar-maximize`, `:title-bar-maximize-glyph`,
   `:title-bar-maximize-glyph-hover`, `:title-bar-minimize`,
   `:title-bar-minimize-glyph` and `:title-bar-minimize-glyph-hover` are accepted with
   colour strings or premultiplied integers, default to Umbriel's colours, feed the
   matching `DECORATION` defaults, and remain overridable by an explicit
   `SET-DECORATION` key or a window rule.  Malformed values are refused naming the
   option; `BEGIN-CONFIGURATION` restores the palette and the transient hover/press
   state before a reload.

**Consequences.** A configuration can enable and arrange title-bar buttons on
single-client horizontal bars, choose their fills, shapes, hover visibility and symbol
colours, and click close, minimize and maximize/restore without the press reaching the
client.  Omitting `:buttons` preserves the previous buttonless picture; the palette
adds the nine colours with Umbriel defaults.  Known limits: side bars draw no window
buttons; a disabled maximize button on a fixed-size window is still drawn without a
special dimming; double-clicking an empty bar to maximize is not added by this slice.  The shipped
`rattoon/config/init.lisp` enables all three buttons on its `set-decoration`, while the
built-in `DECORATION` default for `:buttons` stays NIL so a configuration that omits the
key remains buttonless.  No live renderer/VT/hardware gate was run.

**Evidence.** `wayland.test.config` adds
`title-bar-buttons-and-colours-are-validated-and-reset`, covering every button parameter,
string/keyword normalization, the button list, rule overrides, out-of-range and unknown
refusals, palette-fed button colours and reset on reload (51 tests), and extends
`set-colors-parses-validates-and-feeds-decoration-defaults` with the nine button colour
keys and a malformed-colour refusal.  `wayland.test.rattoon` adds three tests:
`title-bar-buttons-lay-out-fit-and-yield-to-tab-strips` checks right/left placement,
title room, narrow-bar shrinking and dropping, tab strips and hidden symbol/background
behaviour; `title-bar-buttons-draw-hover-colours-and-palette` checks node fills, radius,
palette feed, hover-only symbols, hover colour and the rendered fill pixel;
`title-bar-buttons-maximize-minimize-close-and-cancel` checks maximize/restore,
minimize, close, release cancellation, disabled maximize and consumed presses; and the
existing raised-window node-order test now includes the button nodes.  The targeted run
reports 2 suites, 450 tests, 0 failed, 0 skipped.  The full suite reports 58 suites,
1759 tests, 0 failed, 0 skipped.  `./scripts/check-loads.sh` loads all six systems and
reports `purity: no libwayland or libwlroots in the image`;
`./scripts/purity-check.sh` reports `purity: ok`;
`./scripts/rattoon.sh --check-config rattoon/config/init.lisp` reports
`config: rattoon/config/init.lisp: loaded`; `git diff --check` is clean.  No live
renderer/VT/hardware gate was run.
