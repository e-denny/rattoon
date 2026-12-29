# D319 — Window rules match more selectors and place with the full placement key set

**Date:** 2026-12-28
**Status:** accepted; headless and unit tests only, no hardware needed.
**Slice:** Phase 4.1 and 4.2 of the Umbriel configuration plan
(`rattoon/src/config-support.lisp`, `rattoon/src/compositor.lisp`,
`rattoon/src/frame.lisp`, `rattoon/src/layouts/scrolling.lisp`,
`cl-wayland-server/src/xdg-toplevel-tag.lisp`, `cl-wayland-server/src/content-type.lisp`,
`cl-wayland-server/src/objects.lisp`, `cl-wayland-server/src/surface.lisp`,
`cl-wayland-server/src/surface-teardown.lisp`, `cl-wayland-server/src/package.lisp`,
`cl-compositor-framework/src/compositor.lisp`, `cl-wayland-protocols/cl-wayland-protocols.asd`,
`tests/unit/config.lisp`, `tests/unit/rattoon.lisp`, `tests/unit/server.lisp`,
`tests/unit/compositor.lisp`, `docs/`)

**Context.** Rattoon's window rules matched only an exact case-insensitive `:app-id` or
`:title` and could name an output, region, group, layout, floating flag and pixel size.
The plan's Phase 4.1 and 4.2 called for regex/array matching, the remaining identity and
live state selectors, and the placement keys in the same assignment path; it also left
the Phase 0 rule combination decision open.  The user chose **keep first-match-wins** and
asked for the 4.1 + 4.2 slice together.

**Decision.**

1. **First-match-wins stays.**  Rules are tried in file order and the first matching rule
   is the one that acts; later rules never merge into it.  This preserves existing
   configurations and is documented as the deliberate difference from Umbriel's
   accumulate/later-wins combination.
2. **Selectors and matcher forms.**  Top-level `:app-id` and `:title` remain shorthands;
   new selectors live in a `:match` plist so they do not collide with the placement keys
   of the same names (`:output`, `:workspace`, `:layout`).  A matcher value is a string
   (exact, case-insensitive for app id/title/output and case-sensitive for tag/workspace),
   an array of strings or regex forms where any entry matches (an empty array places no
   constraint), or `(:regex PATTERN [:case-insensitive BOOL])`.  The regex reader is
   built in so the offline build takes no new dependency; it supports literals, `.`,
   `^`, `$`, character classes with ranges and negation, `*`, `+`, `?`, grouping and
   alternation, and matches any part unless anchored.  A rule with no selector still
   matches nothing.
3. **All identity and state selectors the plan names.**  `:output` matches a connector
   name or output description; `:workspace` matches an exact group name or one-based
   position on the output; `:layout` matches a layout name or list of names;
   `:content-type` matches `:none`/`:photo`/`:video`/`:game`; `:xdg-tag` matches the
   client-set tag; `:is-dialog` means the toplevel named a parent; `:at-startup` is the
   session's first sixty seconds; `:is-focused`, `:is-floating`, `:is-fullscreen`,
   `:is-maximized`, `:is-maximized-to-edges`, `:is-scratchpad`, `:is-alone` and
   `:is-only-window` read live state.  `:is-pinned` and `:is-cast-target` are refused
   by name because rattoon has neither pinned nor cast-target state.  For an opening
   window the placement keys' destination is previewed before `:output`, `:workspace`
   and `:layout` selectors are tested, so a rule that moves the window matches where it
   lands.
4. **Two small protocol modules carry the metadata.**  `xdg_toplevel_tag_manager_v1`
   (version 1) stores the tag and description on the `xdg_toplevel`;
   `wp_content_type_manager_v1` (version 1) attaches one `wp_content_type_v1` object to
   a surface, with double-buffered pending/current content type applied at commit and a
   revert to `:none` scheduled when the object is destroyed.  A second content-type
   object for one surface raises `already_constructed`; both globals are always offered
   by the framework compositor.
5. **Placement keys.**  `:workspace` accepts a one-based position as well as a name;
   `:size` stays logical pixels and `:size-fraction` takes a pair or plist of fractions
   (pixel size wins when both are given); `:position` anchors a floating frame with the
   nine named anchors and integer offsets, right/bottom anchors measuring inward;
   `:scrolling-extent` (0.1 to 1, the existing cap), `:scrolling-extent-px` (new
   per-frame pixel extent), `:scrolling-column`/`:scrolling-column-order` (named columns
   sorted by order, tabbed columns joining the column's frame when `:column-display` is
   `:tabbed`) and `:column-display` map to the scrolling layout; `:fullscreen`,
   `:maximize`, `:maximize-to-edges`, `:focused` and `:attach-to-parent` map to the
   existing assignment/maximize/fullscreen/focus path.  `:attach-to-parent` is
   rattoon's default NIL (preserving previous behaviour), unlike Umbriel's true, and
   attaches a child with a live parent to the parent's group on open/reapply.  `:pinned`
   is refused by name.  Placement keys apply once at open; `:reapply t` re-applies all of
   them to existing windows with focus left alone.
6. **Live state selectors re-resolve.**  Decoration and opacity already ask
   `matching-rule` when the screen settles, and state changes (focus, maximize,
   fullscreen, floating, scratchpad, workspace, layout) settle the screen; the selector
   tests therefore follow the live state without a new notification table.  Placement
   keys do not follow later state changes except when `:reapply` asks for them.

**Consequences.** A configuration can match windows by regex/array identity, xdg tag,
content type, parent dialog, startup time, output/workspace/layout and live state, and
can open them with fractional/pixel floating size, anchored position, a named scrolling
column/width/display, maximize/fullscreen/focus choice or parent attachment.  Existing
exact-string rules and first-match-wins order keep working.  Known limits: pinned and
cast-target rules are refused until those states exist; `:attach-to-parent` does not
follow later parent moves and does not distinguish modal/Xwayland tools; scrolling
extent fractions remain capped at 1; the regex engine is the built-in subset; layer
rules are unchanged.

**Evidence.** `wayland.test.config` adds `window-rule-match-and-placement-keys-validate`
covering every new selector/placement key, regex/array normalization, canonical
fractions/positions, and refusals.  `wayland.test.rattoon` adds tests for regex/array and
destination preview matching, tag/content-type/dialog/startup selectors, live state
selectors and focus-driven opacity, fractional/anchor sizes and parent attachment,
fullscreen/maximize/focused placement, `:reapply`, and scrolling extent/named
column/tabbed display.  `wayland.test.server` adds
`toplevel-tags-and-content-type-are-recorded-and-double-buffered`;
`wayland.test.compositor` adds `the-tag-and-content-type-managers-are-offered`.  The
targeted `server compositor config rattoon` run reports 4 suites, 556 tests, 0 failed, 0
skipped.  The full suite reports 59 suites, 1782 tests, 0 failed, 0 skipped.
`./scripts/check-loads.sh` loads all six systems and reports
`purity: no libwayland or libwlroots in the image`; `./scripts/purity-check.sh` reports
`purity: ok`; `./scripts/rattoon.sh --check-config` reports `loaded` for both
`rattoon/config/init.lisp` and the user's `~/.config/rattoon/init.lisp`; `git diff
--check` is clean.  No live VT/DRM/nested/hardware session was run.
