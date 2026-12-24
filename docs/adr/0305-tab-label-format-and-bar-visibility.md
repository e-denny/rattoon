# D305 — Tab labels from a format template, and bar visibility gates

**Date:** 2026-12-23
**Status:** accepted; unit and headless pixel tests only, no hardware needed.
**Slice:** appearance tab-bar label and visibility settings (`rattoon/src/decoration.lisp`,
`rattoon/src/compositor.lisp`, `rattoon/src/package.lisp`)

**Context.** Umbriel's `[appearance.tab_bar]` has a `title_format` template for a tab's
label, a global `visible` switch and a `hide_when_single` switch for a tab group that
holds one window. Rattoon's bar showed each tab's raw title and had no way to format
it or hide the bar without changing `:bar`, which also carries the client decoration
negotiation and per-frame overrides. This is the config-only part of Phase 2.4 of the
Umbriel plan; the remaining tab-bar options (`:attach`, `:gap`, `:max-tabs`, `:overflow`
with scrolling, and the tab-bar colour table) need rendering work.

**Decision.**

1. **`:title-format` composes tab labels.** `DECORATION` gains `TITLE-FORMAT`, defaulting
   to `"{title}"`, with exported accessor `DECORATION-TITLE-FORMAT`. `TAB-LABEL` walks
   the template and replaces `{title}`, `{app_id}` and 1-based `{index}`; `{title}` is
   the client's title with the existing application-id fallback (`CF:WINDOW-TITLE`),
   `{app_id}` is the application id alone, and any other text or braces are copied
   through unchanged. An empty template draws the slots without text. The format applies
   to a multi-client frame's tab strip; a single-client frame's bar is the title bar and
   still shows the window title. `CONFIG-DECORATION-PLIST` refuses a non-string value
   with a message naming the option, and `DECORATION-PLIST` carries the key so a window
   rule's `:decoration` plist can override it.
2. **`:visible` gates every bar.** `DECORATION` gains `VISIBLE`, defaulting to true, with
   exported accessor `DECORATION-VISIBLE`. `DECORATION-BAR-DRAWN-P` now requires it, so
   nil hides every frame's bar regardless of `:bar` or a rule's bar mode and the content
   inset and bar rectangle reserve no space. Because the nodes are not drawn, a press
   cannot land on a hidden strip; tabs still switch through the keyboard and commands.
3. **`:hide-when-single` hides a one-client frame's bar.** `DECORATION` gains
   `HIDE-WHEN-SINGLE`, defaulting to nil, with exported accessor
   `DECORATION-HIDE-WHEN-SINGLE`. `FRAME-DRAWING-DECORATION` folds it into a `:never`
   bar mode when the frame holds fewer than two clients, so an empty slot or a single
   window draws no bar and its content takes the bar's space; a frame with two or more
   clients draws its tab strip. Rattoon keeps no persistent tab-group flag and draws one
   bar for both readings, so this also hides a single-client frame's title bar; the rule
   is evaluated from the frame's current stack, and adding a second client brings the
   strip back. Both switches are decoration keys a rule can override.
4. **Reload and exports.** All three values live on `DECORATION`, which
   `BEGIN-CONFIGURATION` already resets to `+PLAIN-DECORATION+`, so a reload that omits
   them restores `"{title}"`, visible true and hide-when-single nil without new reset
   state. The three accessors are exported from `rattoon` and documented in the
   `defstruct` documentation block and `SET-DECORATION`'s docstring.

**Consequences.** A configuration can format each tab's label with the window title,
application id and position, hide the bar globally, or show the bar only when a frame
actually holds tabs, all from `SET-DECORATION` or a window rule with no schema or new
setter. Nothing changes when the keys are omitted: `"{title}"` reproduces the previous
labels, and both visibility defaults keep the bar drawn. Known limits: a single-client
frame with `:hide-when-single` loses its title bar as well as a tab-strip space, there
is no persistent tab-group flag separate from the frame's client count, and no live
renderer/VT/hardware gate was run.

**Evidence.** `wayland.test.config` adds
`tab-bar-label-and-visibility-settings-are-validated-and-reset`, covering stored
`:title-format`, `:visible` and `:hide-when-single`, refusal of a non-string template,
rule decoration overrides and reset on reload (35 tests). `wayland.test.rattoon` adds
`title-format-renders-tab-labels`, which checks `{index}`, `{title}`, `{app_id}`, the
application-id fallback when a window has no title, the rendered text node and an empty
template drawing no text, and `visible-and-hide-when-single-gate-the-bar`, which checks
the bar-hidden content inset, a second client restoring the strip, a client leaving
hiding it again, `:visible nil` hiding the strip and its hit target while rotating tabs
still works (362 tests). The targeted run reports 2 suites, 397 tests, 0 failed, 0
skipped. The full suite reports 58 suites, 1699 tests, 0 failed, 0 skipped.
`./scripts/check-loads.sh` loads all six systems and reports
`purity: no libwayland or libwlroots in the image`; `./scripts/purity-check.sh` reports
`purity: ok`; `./scripts/rattoon.sh --check-config rattoon/config/init.lisp` reports
`config: rattoon/config/init.lisp: loaded`; `git diff --check` is clean. No live
renderer/VT/hardware gate was run.
