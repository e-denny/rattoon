# D301 — A shadow switch, negotiated/forced title bar modes and title alignment

**Date:** 2026-12-23
**Status:** accepted; unit and headless pixel tests only, no hardware needed.
**Slice:** appearance shadow and title bar settings (`rattoon/src/config-support.lisp`,
`rattoon/src/decoration.lisp`, `rattoon/src/compositor.lisp`,
`rattoon/src/package.lisp`)

**Context.** Umbriel's `[appearance.shadow]` block has an `enabled` switch and calls the
falloff `softness`, while rattoon exposed only `:shadow-blur`, `:shadow-colour`,
`:shadow-x` and `:shadow-y`: a session could turn a shadow off only by setting its blur to
zero, and a configuration written with Umbriel's name needed a translation.  Umbriel's
`[appearance.title_bar] mode` has four values (`off`, `negotiated`, `on`, `forced`),
while rattoon's `:bar` had `:auto`, `:always` and `:never`: `:always` already forced a
bar over a client-side preference, but there was no mode that required negotiation to
select server-side decorations, and the Umbriel names were not accepted.  The bar's title
was always left-aligned and the alignment was not configurable.  This is Phase 2.3 of
the Umbriel plan; title bar buttons and their colour set still wait on a decoration node
model that can draw and hit-test them.

**Decision.**

1. **Shadow has a master switch and a softness alias.** `DECORATION` gains
   `SHADOW-ENABLED` (default `T`), with exported accessor `DECORATION-SHADOW-ENABLED`.
   `SYNC-FRAME-DECORATION` draws the shadow only when that switch, the existing
   positive-blur test and the existing visible-colour test all pass, so `:shadow-enabled
   NIL` hides a shadow configured by `:shadow-blur` or `:shadow-softness`.  The default
   `T` with the existing zero blur preserves rattoon's picture when the option is
   omitted: no shadow until one is asked for, and the shipped `:shadow-blur 20` keeps
   drawing.  `:shadow-softness` is another name for `:shadow-blur`; both are accepted by
   `SET-DECORATION` and a window rule's `:decoration` plist, normalized by
   `CANONICAL-DECORATION-PLIST`, and when both are written `:shadow-blur` wins, as
   `CONFIGURE-OUTPUT`'s `:vrr` does over `:adaptive-sync`.  `CONFIG-DECORATION-PLIST`
   refuses a negative softness for either spelling with a message naming the alias, and
   `DECORATION-PLIST` includes `:shadow-enabled` so `DECORATION-OVER` carries a rule's
   switch into the frame.
2. **`:bar` gains `:negotiated`, and Umbriel's mode names are aliases.** The canonical
   values stay `:auto`, `:always` and `:never`, plus the new `:negotiated`.
   `PARSE-TITLE-BAR-MODE-VALUE` accepts `:on` as `:auto`, `:forced` as `:always` and
   `:off` as `:never`, and accepts the string spellings; `CONFIG-DECORATION-PLIST`
   validates the value for both `SET-DECORATION` and rule decoration plists.  `:auto`
   keeps its rule: hide only when the client's decoration preference is client-side, and
   draw when it never asked (Umbriel's `on`).  `:always` keeps ignoring the client and
   drawing the bar (Umbriel's `forced`).  `:negotiated` asks
   `CLIENT-NEGOTIATED-SERVER-SIDE-DECORATION-P`: the bar is drawn only when the client's
   xdg-decoration negotiation actually configured `:server-side`, so a client that never
   bound the manager, or was answered `:client-side`, gets no bar.  No bar mode consults
   the client for `:never`.
3. **`:title-align` places the title in its bar or tab slot.** `DECORATION` gains
   `TITLE-ALIGN`, defaulting to `:left` to preserve the existing left-aligned drawing;
   the exported accessor is `DECORATION-TITLE-ALIGN`.  `:left`, `:center` and `:right`
   (keywords or strings) are validated by `CONFIG-DECORATION-PLIST`.
   `ALIGNED-TITLE-OFFSET` computes the horizontal offset within the slot's inner width
   after the text node has been measured, and the drawing uses it for both a single
   client's title and each tab's title.  Umbriel's tab bar defaults to center alignment;
   rattoon keeps `:left` as its default so a configuration that names nothing is
   unchanged, and the docs call out the difference.
4. **Reload and exports.** Both settings live on `DECORATION`, which
   `BEGIN-CONFIGURATION` already resets to `+PLAIN-DECORATION+`, so a reload that omits
   them returns to shadow enabled, blur zero, `:bar :auto` and `:title-align :left`
   without new reset state.  The two accessors are exported from `rattoon` and documented
   in the `defstruct` documentation block, as the other decoration accessors are.
   `SET-DECORATION`'s docstring names the new keys and aliases.

**Consequences.** A configuration can turn shadows off independently of their blur,
write either `:shadow-blur` or `:shadow-softness`, use Umbriel's `:on`, `:forced` and
`:off` title bar names, ask for a bar only after real server-side negotiation, and align
titles in single-client bars and tab slots.  Nothing changes when the new keys are
omitted: the shadow still defaults off through zero blur, the bar still defaults to
`:auto`, and titles still start at the left padding.  A `:negotiated` rule or session bar
hides for a Wayland client that never created a decoration object, which is the point of
the mode; an empty frame slot has no client to negotiate and therefore draws no bar in
that mode.  Known limits: title bar buttons (`:button-position`, `:buttons`,
`:button-size`, `:button-gap`, `:button-padding`, `:button-corner-radius`,
`:button-glyph`, `:button-glyph-size`, `:button-glyph-stroke`, `:button-background`)
and a separate full title-bar colour set remain deferred until the decoration node model
draws and hit-tests buttons; no live renderer/VT/hardware gate was run.

**Evidence.** `wayland.test.config` adds
`shadow-title-bar-modes-and-title-align-are-validated-and-reset`, covering stored
`:shadow-enabled`, the `:shadow-softness` alias, the `:forced`, `:negotiated`, `:on` and
`:off` title bar modes, `:title-align`, canonical-key precedence, refusal of an unknown
bar mode, title alignment and negative softness, rule decoration normalization, and reset
on reload (31 tests).  `wayland.test.rattoon` adds three tests:
`shadow-enabled-gates-the-shadow-and-softness-is-an-alias` draws the reference shadow
with the alias and then hides it with the switch;
`title-bar-modes-follow-negotiation-and-force-a-bar` covers `:negotiated` before and
after `:server-side`, `:forced` against a client-side mode, `:on` against client-side and
with no preference; and `title-align-places-the-bar-title-and-tab-text` checks left,
center and right placement of a title and right alignment of a tab's text (355 tests).
The targeted run reports 2 suites, 386 tests, 0 failed, 0 skipped.  The full suite reports
58 suites, 1685 tests, 0 failed, 0 skipped.  `./scripts/check-loads.sh` loads all six
systems and reports `purity: no libwayland or libwlroots in the image`;
`./scripts/purity-check.sh` reports `purity: ok`;
`./scripts/rattoon.sh --check-config rattoon/config/init.lisp` reports
`config: rattoon/config/init.lisp: loaded`; `git diff --check` is clean.  No live
renderer/VT/hardware gate was run.
