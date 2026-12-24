# D302 — An outer border ring is a second ring in the frame's inset

**Date:** 2026-12-23
**Status:** accepted; unit and headless pixel tests only, no hardware needed.
**Slice:** appearance window chrome (`rattoon/src/decoration.lisp`,
`rattoon/src/settle.lisp`, `rattoon/src/workspace.lisp`, `rattoon/src/drag.lisp`,
`rattoon/src/motion.lisp`, `rattoon/src/compositor.lisp`, `rattoon/src/package.lisp`)

**Context.** Umbriel's `[appearance]` block has `outer_border_width`, a second border
ring drawn outside the inner border and coloured separately by `colors.border.outer`.
Rattoon had one border ring with active and inactive colours.  Phase 2.1 of the Umbriel
plan names the outer border, corner shape and opaque fullscreen as the remaining window
chrome items; the outer border is the part that extends the existing decoration and
layout arithmetic without changing the renderer's corner or fullscreen policy, so it is
taken first.  Keep corner shape and opaque fullscreen as their own slices.

**Decision.**

1. **Two keys on the decoration, defaulting to no outer ring.** `DECORATION` gains
   `OUTER-BORDER-WIDTH` (default `0`) and `OUTER-BORDER-COLOUR` (default `#xFF2A2A2A`),
   with exported accessors `DECORATION-OUTER-BORDER-WIDTH` and
   `DECORATION-OUTER-BORDER-COLOUR`.  `CONFIG-DECORATION-PLIST` refuses a negative or
   non-integer `:outer-border-width` with a message naming the option, and converts a
   colour string through the existing colour parser.  Both keys are in `DECORATION-PLIST`,
   so a window rule's `:decoration` plist can override them through `DECORATION-OVER`,
   and `BEGIN-CONFIGURATION`'s reset of the decoration returns both to zero and the
   default colour on reload.  Width zero draws nothing, preserving rattoon's previous
   picture when the key is omitted; the outer colour is one colour for both focused and
   unfocused frames, as Umbriel's `colors.border.outer` is, rather than a second active
   pair.
2. **Both rings are the client's inset.** `DECORATION-TOTAL-BORDER-WIDTH` is the sum of
   the inner and outer widths.  `FRAME-CONTENT-INSETS` and `FRAME-BAR-RECT` use it, so
   the client rectangle and the bar sit inside both rings and a rule that widens the
   outer ring changes the content slot without changing the layout's frame rectangle.
   `WINDOW-CLIP-RADII` subtracts the total from the corner radius, and the drag hit test
   counts either ring as chrome, so a floating frame with only an outer ring still has a
   resize edge.  The inner ring's drawing radius is reduced by the outer width and the
   inner ring node is inset by it, keeping the two rings concentric inside the frame's
   full corner radius.
3. **The outer ring is a scene node of the frame.** `FRAME-DECORATION-NODES` gains an
   `OUTER-BORDER` rect node, drawn at the frame's outer rectangle with the frame radius
   and the outer width, with the inner `BORDER` node drawn inside it.  Both rings are
   placed above the shown client (the content rectangle is square at the corners), with
   the inner ring above the outer; when the unfocused shade is present the order is
   shade, outer ring, inner ring.  The node is included in the shadow/background list
   construction, hide/remove, drag opacity and `FRAME-DECORATION-NODE-LIST` so a drag
   fade and a hidden group take it with the rest of the chrome.  The focus `:border`
   animation still runs on the inner border colour; the outer colour is static.

**Consequences.** A configuration can add an outer border ring and give a window rule
its own outer width or colour, and both rings are part of the space the client and bar
leave around the content.  Omitting the new keys changes nothing: the outer node stays
hidden and the content inset is the inner border alone.  Known limits: corner shape
(`:corner-shape`, `:smooth`/`:circular`) still needs renderer corner-distance work in
GLES2 and pixman, and `:opaque-fullscreen` still needs rattoon fullscreen-layout and
backdrop semantics; neither is implemented here.  The outer ring does not animate on
focus change because it has one colour; no live renderer/VT/hardware gate was run.

**Evidence.** `wayland.test.config` adds `outer-border-is-validated-and-reset`, covering
the stored width and parsed colour, refusal of a negative and a non-integer width, a
rule decoration's outer width and colour, and reload restoring the zero-width default
and default colour (32 tests).  `wayland.test.rattoon` adds two tests:
`a-configured-outer-border-is-a-second-ring` draws the reference border at the frame
edge in the outer colour and the inner ring inside it, and
`an-outer-border-insets-the-content-and-a-rule-overrides-it` checks a rule's override,
the client inset by both rings and the bar, and the bar spanning the width inside both
rings; the existing stack-order test now includes the outer-border node (357 tests).
The targeted run reports 2 suites, 389 tests, 0 failed, 0 skipped.  The full suite
reports 58 suites, 1688 tests, 0 failed, 0 skipped.  `./scripts/check-loads.sh` loads all
six systems and reports `purity: no libwayland or libwlroots in the image`;
`./scripts/purity-check.sh` reports `purity: ok`;
`./scripts/rattoon.sh --check-config rattoon/config/init.lisp` reports
`config: rattoon/config/init.lisp: loaded`; `git diff --check` is clean.  No live
renderer/VT/hardware gate was run.
