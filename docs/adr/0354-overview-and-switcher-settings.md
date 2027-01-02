# D354 — Overview and switcher settings, with missing views split off

**Date:** 2027-01-01
**Status:** accepted; unit and configuration tests only, no hardware, VT, GPU or
real-client gate needed (no renderer/backend change).
**Slice:** Umbriel configuration Phase 7.2 (`rattoon/src/overview.lisp`,
`rattoon/src/compositor.lisp`, `rattoon/src/config.lisp`, `rattoon/src/package.lisp`,
`rattoon/config/init.lisp`, `cl-compositor-framework/src/compositor.lisp`,
`cl-compositor-framework/src/switcher.lisp`,
`cl-compositor-framework/src/package.lisp`, `tests/unit/config.lisp`,
`tests/unit/rattoon.lisp`, `tests/unit/switcher.lisp`, `docs/`).

**Context.**  The overview is drawn from fixed geometry constants and the framework's
window switcher had no configuration at all, while Umbriel exposes one `[overview]` table
and one `[overview.switcher]` table (gap matrix rows in
`docs/umbriel-config-plan.md`).  Some of those keys describe behaviour rattoon already
has — fitting each workspace preview into its tile, drawing window titles and close
boxes, ordering entries by focus history, captions per row, and limiting a list — while
others describe views rattoon does not draw: a blurred desktop behind the overview,
wallpaper mirroring, shortcut badges and key sequences, wheel/touchpad/pan navigation,
style variants, a position counter and application icons.  The plan's standing rule is
that options whose behaviour does not exist are flagged as feature work, not added as
ignored keywords; existing setters are extended rather than a schema is introduced.

**Decision.**

1. **`SET-OVERVIEW` owns the overview's look in `overview.lisp`.**  It stores an
   `overview-settings` structure on `compositor-overview-settings`, resets it in
   `BEGIN-CONFIGURATION`, and updates an overview already on screen through
   `overview-refresh`.  `:ZOOM` is NIL (the default, preserving rattoon's fit-to-tile
   scale) or a number from 0.1 to 0.75 that caps the preview scale passed to
   `overview-fit`; `:TITLES` (default T) draws the window titles and tab labels inside
   tiles while workspace labels remain, and `:CLOSE-BUTTONS` (default T) both draws and
   hit-tests each frame's close box.  An omitted key keeps its previous value within a
   load; an unknown key or out-of-range zoom is refused by name.
2. **The unimplemented overview keys are refused by name, with their no-op values
   accepted.**  `:BACKGROUND-BLUR T`, `:WORKSPACE-WALLPAPER T`, `:SHORTCUTS T`,
   `:SHORTCUT-KEYS` non-NIL, nonzero `:SCROLL-FACTOR-HORIZONTAL`/`-VERTICAL` and
   `:RIGHT-BUTTON-PAN T` signal a configuration error saying which view rattoon does not
   draw yet; NIL and 1.0 are accepted as the already-current behaviour.  This keeps a
   file that copies Umbriel's defaults loadable without pretending a blur, wallpaper,
   badge or pan exists.  The spread overview and its options remain a separate feature
   and are not added here.
3. **`SET-SWITCHER` configures the framework switcher through a settings slot.**  The
   framework `compositor` gained `compositor-switcher-settings` (NIL means the previous
   defaults), read by `cf.switcher`: `:MRU` NIL keeps the focus stack's tail-to-head
   order so one Tab chooses the next window in the existing cycle, while T lists the
   most recently focused first; `:SHOW-CAPTION` (default T) draws each row's title and
   NIL omits the text nodes and gutter gap; `:SHOW-ALL-OUTPUTS` (default T) lists every
   output, while NIL limits entries to the output under the pointer (falling back to the
   primary one); `:CURRENT-WORKSPACE-ONLY` (default NIL) asks the new generic
   `cf:switcher-window-in-current-workspace-p` for each window.  The framework generic
   answers true; rattoon answers whether any workspace holding the surface is currently
   selected on its output, which keeps a group workspace shared across tags working.
   `SET-SWITCHER` validates and stores those four keys and resets them on reload.
4. **The unimplemented switcher keys are refused by name too.**  `:STYLE` (rattoon has
   one row-with-thumbnail layout, not carousel/grid/compact/icons), `:SHOW-COUNT`,
   `:SHOW-APP-ICON T` and `:COLORIZE-ICONS T` signal a configuration error; their NIL
   values are accepted.  The switcher remains opt-in through the framework's
   `cf:start-switcher` binding; this slice configures it rather than changing rattoon's
   default key map.

**Consequences.**  A configuration can set the overview's preview scale cap, window
titles and close boxes, and the switcher's MRU order, caption visibility, output scope and
active-workspace filter, with live overview refresh and reload resets.  Every other
Umbriel overview/switcher key fails loudly by name until its view or navigation exists,
so the remaining feature work is explicit: blurred overview backdrop, wallpaper
mirroring, shortcut badges/key sequences, wheel/touchpad/right-button navigation, spread
overview, switcher styles, count display and application icons.  The framework gains one
settings slot and one workspace-scope generic; `cl-tinywl` and a compositor that never
calls `SET-SWITCHER` keep the switcher they had.

**Evidence.**  `wayland.test.config` adds
`set-overview-and-switcher-apply-validate-and-reset` (applies the keys, partial update
within a load, reload reset, validation and refusal messages, default no-op values).
`wayland.test.rattoon` adds
`set-overview-toggles-overview-titles-and-close-boxes` (titles and close boxes off, live
refresh with the overview open), `set-overview-zoom-caps-the-preview-scale` and
`set-switcher-current-workspace-only-filters-the-list`.
`wayland.test.switcher` adds `configured-mru-order-and-hidden-captions` and
`configured-output-scope-limits-the-switcher`.  Targeted `config switcher rattoon`:
**3 suites, 597 tests, 0 failed, 0 skipped**.  Full suite:
**62 suites, 1973 tests, 0 failed, 0 skipped — PASSED**.  `./scripts/check-loads.sh`:
all six systems loaded and `purity: no libwayland or libwlroots in the image`; `./scripts/purity-check.sh`: `purity: ok`;
`--check-config` on a file exercising the new setters: `loaded` for a file exercising both setters, the shipped `rattoon/config/init.lisp` and the user file;
`git diff --check`: clean.  No hardware, VT, GPU or real-client gate was run; the changes
are configuration, overlay drawing and focus-list filtering, exercised headless with
fake windows and a fake second output.
