# D309 — One palette colours the chrome, the overview and the backdrop

**Date:** 2026-12-23
**Status:** accepted; unit and headless pixel tests only, no hardware needed.
**Slice:** shared colour setter (`rattoon/src/decoration.lisp`,
`rattoon/src/overview.lisp`, `rattoon/src/compositor.lisp`, `rattoon/src/config.lisp`,
`rattoon/src/package.lisp`, `tests/unit/config.lisp`, `tests/unit/rattoon.lisp`,
`docs/`)

**Context.** Phase 2.5 of the Umbriel plan asks for one setter for the shared colour
palette and for the hard-coded overview constants and decoration defaults to read it.
Umbriel's `[colors]` table names a top-level palette, border colours, overview
colours, title-bar colours and tab-bar colours; rattoon had the border, shadow,
title-bar, tab-bar and overview colours spread between `DECORATION` defaults and nine
`DEFPARAMETER` overview constants.

**Decision.**

1. **`SET-COLORS`, a `COLOUR-PALETTE` and one vocabulary.** `RATTOON-COMPOSITOR` keeps
   a `COLOUR-PALETTE` (`COMPOSITOR-COLOURS`, created with rattoon-preserving defaults
   on first use; exported `COLOUR-PALETTE-*` accessors). `SET-COLORS` accepts keyword
   pairs named after Umbriel's tables: top-level `:BACKGROUND`, `:TEXT-PRIMARY`,
   `:TEXT-MUTED`, `:ACCENT-PRIMARY`, `:ACCENT-SECONDARY`, `:WARNING`, `:ERROR`,
   `:INSERT-HINT`, `:BACKDROP` and `:SHADOW`; border `:BORDER-FOCUSED`,
   `:BORDER-UNFOCUSED` and `:BORDER-OUTER`; overview `:OVERVIEW-BACKGROUND-TINT`,
   `:OVERVIEW-WORKSPACE-BACKGROUND`, `:OVERVIEW-BADGE` and rattoon's own
   `:OVERVIEW-FRAME`; title-bar `:TITLE-BAR-BACKGROUND`,
   `:TITLE-BAR-BACKGROUND-UNFOCUSED`, `:TITLE-BAR-TEXT` and
   `:TITLE-BAR-TEXT-UNFOCUSED`; and tab-bar `:TAB-BAR-BACKGROUND`, `:TAB-BAR-TEXT`,
   `:TAB-BAR-ACTIVE`, `:TAB-BAR-ACTIVE-TEXT`, `:TAB-BAR-ACTIVE-UNFOCUSED`,
   `:TAB-BAR-ACTIVE-UNFOCUSED-TEXT` and `:TAB-BAR-GAP`. A value is a CSS-order colour
   string or a premultiplied integer; `:BACKDROP` and the tab-bar entries also accept
   NIL. An omitted key keeps its previous value and `BEGIN-CONFIGURATION` resets the
   palette before a reload.
2. **Decoration defaults follow the palette, with explicit keys and rules above it.**
   The border, shadow, title-bar and tab-bar palette entries are the defaults a
   decoration starts from: `:BORDER-FOCUSED` and `:BORDER-UNFOCUSED` feed
   `:border-active` and `:border-inactive`; `:BORDER-OUTER` feeds
   `:outer-border-colour`; `:SHADOW` feeds `:shadow-colour`; the title-bar background
   and text entries feed `:background-active`/`:background-inactive` and
   `:title-colour-active`/`:title-colour-inactive`; and the tab-bar entries feed the
   matching `:tab-bar-*` defaults. `SET-DECORATION` records the keys it named, and
   `SET-COLORS` rebuilds the base decoration from the new palette over those explicit
   keys, so a key named by `SET-DECORATION` keeps winning while an unset key follows
   the palette whatever order the file calls the two setters in; a window rule's
   `:decoration` plist still overrides the resolved base last. The built-in
   `+PLAIN-DECORATION+` (no chrome) stays untouched when a file never calls
   `SET-DECORATION`. The defaults are rattoon's previous colours (`#4a90d9`,
   `#2a2a2a`, `#1e1e1e`, `#181818`, `#ffffff`, `#a0a0a0`, `#80000000` and NIL for the
   tab-bar table), so omitting `SET-COLORS` draws exactly what it drew before.
3. **The overview reads the palette.** The nine hard-coded overview colour
   `DEFPARAMETER`s are gone. `OVERVIEW-DRAW` takes the compositor's palette and draws
   the sheet in `:OVERVIEW-BACKGROUND-TINT` (`#101010`), a tile in
   `:OVERVIEW-WORKSPACE-BACKGROUND` (`#1c1c1c`), the frame outline in
   `:OVERVIEW-FRAME` (`#4a4a4a`, rattoon's own key because Umbriel has no equivalent
   frame-outline entry), labels in `:TEXT-MUTED` (`#b8b8b8`), frame titles in
   `:TEXT-PRIMARY` (`#e8e8e8`), the selection ring in `:OVERVIEW-BADGE` (`#3a5f8a`),
   the drop ring in `:WARNING` (`#8a6a2a`), a close box in `:ERROR` (`#b04040`) and the
   drag ghost in `:INSERT-HINT` (`#2e4a2e`). Each default equals the constant it
   replaced, so the overview picture is unchanged until the palette is set, and a
   `SET-COLORS` while the overview is open refreshes its nodes.
4. **`:BACKDROP` paints the opaque fullscreen backdrop.** When set to a colour,
   `SYNC-FRAME-DECORATION` paints it behind an opaque fullscreen window instead of
   `CF:COMPOSITOR-BACKGROUND`; NIL (the default) leaves the compositor's screen
   background in charge, so a session that never names `:BACKDROP` and a compositor
   built with its own background behave as before.
5. **Validation and refusals.** A malformed colour, a non-string/non-integer value or
   NIL on a required palette key is refused with a message naming the option; an
   unknown key is refused by name. `:TAB-BAR-URGENT` and `:TAB-BAR-URGENT-TEXT` are
   refused by name until rattoon tracks urgency, and the title-bar button and glyph
   colour keys are refused by name until the decoration node model draws title-bar
   buttons, following the D296/D299 convention rather than storing options that do
   nothing.
6. **Some palette entries are stored for future surfaces.** `:BACKGROUND`,
   `:ACCENT-PRIMARY` and `:ACCENT-SECONDARY` have no rattoon panel or emphasis surface
   yet; they are accepted, stored and readable from `COMPOSITOR-COLOURS` so the shared
   palette is one vocabulary, and the docs say which entries paint today.

**Consequences.** A configuration can set the shared palette once and let window
chrome, the overview and the opaque fullscreen backdrop follow it, with explicit
decoration keys and window rules keeping precedence. No schema or TOML is involved:
it is another Lisp setter whose omission and reload preserve rattoon's previous
picture. Known limits: the title-bar button and urgent tab-bar colours are refused by
name; the top-level background and accent entries are stored but do not paint a panel
or shell rattoon does not have; the palette has no live-preview or schema-inspection
command; no live renderer/VT/hardware gate was run.

**Evidence.** `wayland.test.config` adds
`set-colors-parses-validates-and-feeds-decoration-defaults`, covering every palette key
parsed from strings, alpha premultiplication, `SET-DECORATION` and later palette
changes' precedence, `NIL` for optional keys, refusal of malformed/required/unknown
values and the urgent and title-bar button keys, and reset on reload (39 tests).
`wayland.test.rattoon` adds `the-palette-colours-the-overview` (every overview node
colour and the rendered sheet pixel), `the-palette-feeds-decoration-defaults-and-a-rule-wins`
(palette defaults, explicit `SET-DECORATION` override, rule override) and
`set-colors-repaints-an-existing-frame-and-paints-the-backdrop` (a live `SET-COLORS`
repainting a visible border and `:BACKDROP` behind an opaque fullscreen window) (373
tests). The targeted run reports 2 suites, 412 tests, 0 failed, 0 skipped. The full
suite reports 58 suites, 1714 tests, 0 failed, 0 skipped; `./scripts/check-loads.sh`
loads all six systems and reports `purity: no libwayland or libwlroots in the image`;
`./scripts/purity-check.sh` reports `purity: ok`;
`./scripts/rattoon.sh --check-config rattoon/config/init.lisp` reports
`config: rattoon/config/init.lisp: loaded`; `git diff --check` is clean. No live
renderer/VT/hardware gate was run.
