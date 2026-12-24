# D308 — A tab bar pads, rounds and runs down a side

**Date:** 2026-12-23
**Status:** accepted; unit and headless pixel tests only, no hardware needed.
**Slice:** appearance tab-bar remaining options (`rattoon/src/decoration.lisp`,
`rattoon/src/settle.lisp`, `rattoon/src/workspace.lisp`, `rattoon/src/compositor.lisp`,
`rattoon/src/config-support.lisp`, `rattoon/src/package.lisp`, `tests/unit/config.lisp`,
`tests/unit/rattoon.lisp`, `docs/`)

**Context.** Phase 2.4 of the Umbriel configuration plan had three keys left in its
matrix after D307: `appearance.tab_bar.padding` (`:tab-bar-padding`),
`appearance.tab_bar.corner_radius` (`:tab-bar-corner-radius`) and the side bar
positions `:left` and `:right`. Rattoon's bar was top or bottom only, every label kept
a fixed four-pixel end padding, and every tab slot was a square rectangle.

**Decision.**

1. **`:bar-position` accepts `:left` and `:right`.** `CONFIG-DECORATION-PLIST` now
   validates `:bar-position` with `PARSE-BAR-POSITION-VALUE` (`:top`, `:bottom`,
   `:left` or `:right`, keywords or strings) and refuses an unknown side naming the
   option. `FRAME-BAR-RECT` puts a framed side bar inside the border rings, spanning
   the frame's inner height, and a joined or unattached side bar on the frame's outer
   edge at its full height; `FRAME-CONTENT-INSETS` and `FRAME-CONTENT-RECT` take the
   bar thickness and, for `:attach :none`, its gap from that side; `FRAME-WINDOW-RECT`
   leaves the window the rest of the frame. `WINDOW-CLIP-RADII` (D257) keeps the two
   content corners on the bar side square for a framed side bar and rounds all four for
   a bar outside the border.
2. **Side tab strips stack vertically.** `DECORATION-BAR-VERTICAL-P` tells the layout
   which axis to partition: `FRAME-TAB-LAYOUT` applies the existing slot arithmetic
   along the bar's height, each slot's along-axis extent capped by `:tab-max-width` and
   its width the bar's thickness. The tab rectangles are still the one geometry used
   by drawing, hit testing (`FRAME-TAB-AT`) and the overview. A scrolling side strip
   puts its previous button at the top and its next button at the bottom, and the
   button glyphs become `▴` and `▾`. The shown tab's accent moves to the edge facing
   the window — the right edge of a left slot or the left edge of a right slot — via
   `TAB-ACCENT-RECT`. A joined side bar extends its strip behind the window's rounded
   seam corners on the left or right just as the top and bottom bars do, and the
   single-client title and tab labels are centred within the bar thickness as before.
3. **`:tab-bar-padding` on `DECORATION`.** New field, default 4, range 0 to 64; the
   default preserves the four pixels rattoon always gave a label (`+bar-text-padding+`,
   still used for the cycle button room), while Umbriel's `padding` defaults to 8.
   `FRAME-TAB-LAYOUT` uses it for the strip's end padding and the room between slots,
   and `SYNC-FRAME-DECORATION` uses it for each tab label and the single-client title.
4. **`:tab-bar-corner-radius` on `DECORATION`.** New field, default -1, range -1 to
   100. A negative value follows the frame's `:RADIUS`, so a configuration that sets
   only the window radius keeps detached slots matching it. A detached (`:attach :none`)
   slot fill and its strip fill round by the resolved radius clamped to half the
   shorter side; a joined or framed bar keeps square slot fills because its outer
   corners follow the window's instead, as Umbriel does. Both new keys are decoration
   keys a rule's `:decoration` plist can override and a reload restores their defaults.

**Consequences.** Every `appearance.tab_bar` option in the plan's matrix is now
configurable except the urgent colours (refused until urgency exists) and the title-bar
button colours, which are outside the tab bar. Omitting the new keys preserves the
previous drawing exactly: top bar, four-pixel padding, square slots. A side bar reserves
its thickness from the chosen side instead of its height from top or bottom, and its
tabs read across while stacking down. Known limits: no live renderer/VT/hardware gate
was run; a side bar is as thick as `:bar-height` says and has no separate width key
(Umbriel uses the same `height` for both orientations); the joined seam remains an
approximation made by extending the bar fill behind the window corners; urgent
colours and title-bar buttons are still not implemented.

**Evidence.** `wayland.test.config` adds
`tab-bar-padding-radius-and-side-positions-are-validated-and-reset`, covering keyword
and string side positions, padding and corner-radius storage, refusal of an unknown
position and out-of-range padding or radius, rule overrides, and the restored defaults
on reload (38 tests). `wayland.test.rattoon` adds
`side-bars-place-the-bar-window-and-content-on-their-edge` (framed, joined and none
rectangles at left and right plus live client placement beside a left bar),
`side-bar-clip-radii-keep-the-bar-side-square`, `a-side-tab-strip-stacks-slots-with-padding-and-accent`
(vertical slot arithmetic, padding, hit test, selection and the right-edge accent),
`a-side-scrolling-strip-cycles-with-up-and-down-glyphs` (side cycle buttons, `▴`/`▾`
glyphs and their hit targets), and
`a-detached-tab-bar-honours-padding-and-slot-corner-radius` (detached padding and
slot/strip radii) (369 tests). The targeted run reports 2 suites, 407 tests, 0 failed,
0 skipped. After both slices of this batch landed, the full suite reports 58 suites,
1714 tests, 0 failed, 0 skipped; `./scripts/check-loads.sh` loads all six systems and
reports `purity: no libwayland or libwlroots in the image`;
`./scripts/purity-check.sh` reports `purity: ok`;
`./scripts/rattoon.sh --check-config rattoon/config/init.lisp` reports
`config: rattoon/config/init.lisp: loaded`; `git diff --check` is clean. No live
renderer/VT/hardware gate was run.
