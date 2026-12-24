# D304 — Fullscreen frames fill the usable area under an opaque-fullscreen policy

**Date:** 2026-12-23
**Status:** accepted; unit and headless pixel tests only, no live compositor/VT gate.
**Slice:** appearance window chrome and fullscreen layout (`rattoon/src/decoration.lisp`,
`rattoon/src/motion.lisp`, `rattoon/src/workspace.lisp`,
`rattoon/src/membership.lisp`, `rattoon/src/settle.lisp`, `rattoon/src/region.lisp`,
`rattoon/src/compositor.lisp`, `rattoon/src/config.lisp`, `rattoon/src/package.lisp`,
`cl-compositor-framework/src/package.lisp`)

**Context.** Umbriel's `[appearance]` has `opaque_fullscreen`, defaulting true: draw
fullscreen windows over the backdrop and ignore window rule opacity; with it false a
translucent fullscreen window shows the desktop behind it and can be blurred.  The
Umbriel plan deferred this key because rattoon had no fullscreen layout policy: the
framework's `toplevel-fullscreen-requested` moved and configured the surface, but the
next layout pass put it back into its normal frame slot with its ordinary border, bar
and shadow.  D304 therefore lands the fullscreen layout the key needs together with the
appearance policy, which completes Phase 2.1.

**Decision.**

1. **Fullscreen is a frame layout state, not a floating exception.** `CLIENT-FULLSCREEN-P`
   reads the xdg_toplevel state the compositor set, and `FRAME-FULLSCREEN-P` reads the
   frame's shown client.  `WORKSPACE-FULLSCREEN-FRAME` picks the fullscreen frame,
   preferring the focused client's frame when more than one holds a fullscreen client;
   `WORKSPACE-VISIBLE-CLIENTS` then shows only that frame's client, committing the same
   one-frame rule to `SHOWN-FRAMES` and `REFRESH-GROUP`.  `WORKSPACE-FRAME-RECTS` gives
   that frame the group's region rectangle exactly, ignoring the layout's gaps and
   margin, while the other frames keep their layout rectangles and are hidden.  A
   fullscreen frame is not recorded as its own rectangle when a layout is replaced, and
   it is not a movable floating frame: its rectangle is the group's area, not a place
   to drag.  `refresh-layer-layout`, already called after a fullscreen request or end,
   runs the settle pass so the client is configured at the fullscreen rectangle with the
   fullscreen state, and leaving fullscreen recomputes the ordinary arrangement.
2. **A fullscreen frame draws no chrome.** `FRAME-DRAWING-DECORATION` overrides a
   fullscreen frame to zero border widths, `:bar :never`, radius zero and shadow off, so
   the content inset, bar, client clip, tabs, shadow node and drag hit tests all read the
   same answer.  The client is configured at the frame's full content rectangle.  This
   applies to tiled and floating frames alike and is independent of the appearance
   policy.
3. **`:opaque-fullscreen` is a session decoration key, not a rule key.** `SET-DECORATION`
   accepts `:opaque-fullscreen` and stores it in the compositor's
   `OPAQUE-FULLSCREEN` slot (accessor `COMPOSITOR-OPAQUE-FULLSCREEN`); it is excluded
   from `CONFIG-DECORATION-PLIST` like `:client-side` and `:prefer-no-csd`, so a window
   rule cannot set it.  The default is NIL, preserving rattoon's previous sample of
   applying rule opacity and letting the desktop show behind a translucent window;
   Umbriel defaults true and the docs call out the difference.  `BEGIN-CONFIGURATION`
   resets the slot beside the other session chrome flags, and a reload that omits the
   key restores NIL.
4. **The backdrop follows the policy.** In `SYNC-FRAME-DECORATION`, a fullscreen frame's
   background node is not the ordinary decoration fill:
   - With `:opaque-fullscreen t`, it paints the screen background colour
     (`CF:COMPOSITOR-BACKGROUND`, the same colour the compositor clears to, exported for
     this) as an opaque full-area backdrop with no blur; the frame's client and chrome
     are drawn over it.  When the shown client's buffer is itself opaque (XRGB8888 or an
     opaque dma-buf), the backdrop node is hidden instead, so the opaque fullscreen
     buffer remains the scene's only non-cursor item and the existing one-item direct
     scanout path is not blocked by a redundant rect.
   - With `:opaque-fullscreen nil` (the default), the frame paints no tinted background
     in fullscreen: a fully transparent fill with the configured blur radius frosts the
     desktop behind the client without tinting it, and a zero blur hides the node.
   `WINDOW-RULE-OPACITY` answers 1.0 for a fullscreen client while the session's
   `:opaque-fullscreen` is true, so rule opacity is ignored and the transition to and
   from fullscreen updates the existing opacity target and animation.  Shadow is already
   off through the fullscreen decoration, and the fullscreen background's blur radius is
   zero under the opaque policy; the black-on-green/blue headless pixel test pins both
   the show-through, the frost and the opaque backdrop.

**Consequences.** A fullscreen window now fills its Group's usable area (the area layer
exclusive zones leave, so a smart-hide bar is still hidden and returns its zone), hides
the other windows, and loses its border rings, title bar, corner radius and shadow.
With no key written, its rule opacity and the desktop behind a translucent client behave
as before; `(set-decoration :opaque-fullscreen t)` replaces that with an opaque screen
background backdrop and full opacity.  A configured blur (`SET-BLUR :radius` or a
decoration `:blur`) still softens the desktop behind a translucent fullscreen client when
the policy is off.  Known limits: client-requested surface blur is still Phase 2.2
follow-up; fullscreen fills the usable area rather than the whole output over a
reserved panel, consistent with D180/D189's layer contract; `:opaque-fullscreen` has no
per-window rule override (Umbriel exposes it only under `[appearance]`); no live
compositor/VT/hardware gate was run, and the direct-scanout preservation is checked only
by the hidden-backdrop condition rather than on a VT card.  Title-bar buttons and the
remaining tab-bar and colour-setter work stay in their own phases.

**Evidence.** `wayland.test.config` adds `opaque-fullscreen-is-stored-and-reset`:
the stored true value, the exported accessor, turning it off and a reload that omits it
restoring the false default (34 tests).  `wayland.test.rattoon` adds two tests:
`a-fullscreen-window-fills-the-usable-area-without-chrome` checks the full region rect
ignoring gaps/margin, all chrome overrides and hidden decoration nodes, the client at
the origin, the hidden other frame, the fullscreen configure and state, and the chrome
and other frame returning on exit; and
`opaque-fullscreen-covers-the-desktop-and-ignores-rule-opacity` checks the rule opacity
kept and wallpaper visible with the default, the configured blur softening that
wallpaper, then the opaque backdrop colour, opacity ignored and background node hidden
for an opaque buffer under `:opaque-fullscreen t` (360 tests).  The targeted run reports
`2 suites, 394 tests, 0 failed, 0 skipped`; the full suite reports
`58 suites, 1696 tests, 0 failed, 0 skipped`.  `./scripts/check-loads.sh` loads all six
systems and reports `purity: no libwayland or libwlroots in the image`;
`./scripts/purity-check.sh` reports `purity: ok`;
`./scripts/rattoon.sh --check-config rattoon/config/init.lisp` reports
`config: rattoon/config/init.lisp: loaded`; `git diff --check` is clean.
