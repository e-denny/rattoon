# D345 — Named scratchpads with options, per-output visibility and restore metadata

**Date:** 2026-12-31
**Status:** accepted; unit, configuration and headless tests only, no hardware, VT, GPU or
real-client gate needed (no renderer or backend change).
**Slice:** Umbriel configuration Phase 7.1 (`rattoon/src/compositor.lisp`,
`rattoon/src/membership.lisp`, `rattoon/src/window-commands.lisp`, `rattoon/src/groups.lisp`,
`rattoon/src/config.lisp`, `rattoon/src/init.lisp`, `rattoon/src/motion.lisp`,
`rattoon/src/drag.lisp`, `rattoon/src/package.lisp`, `rattoon/config/init.lisp`,
`tests/unit/config.lisp`, `tests/unit/rattoon.lisp`, `docs/`)

**Context.** D187 modelled the scratchpad as one unnamed list of windows on the
compositor: any number of windows could be stored, but the toggle showed the first live
member, there was no way to keep several independent pads, and nothing remembered where a
member came from.  Phase 7.1 asks for Umbriel's named pads with `name`,
`spawn-when-empty`, `hide-when-empty`, `proportional-size`, `modal` and `sticky`,
per-output visibility rules and restore metadata, with `compositor-scratchpad` becoming a
collection keyed by name while keeping the implicit `default` pad and old commands
compatible.

**Decision.**

1. **Scratchpads are a collection keyed by name.**  `COMPOSITOR-SCRATCHPAD` is now a
   hash table keyed case-insensitively by pad name, always holding the implicit
   `"default"` pad; `SCRATCHPAD-NAMED`, `SCRATCHPAD-WINDOWS` and the pad accessors are
   exported.  A pad is a `SCRATCHPAD` structure with its member list, option flags,
   declaration flag, visible output and remembered focused window.  A member is a
   `SCRATCHPAD-MEMBER` structure holding the window, its remembered source output and
   workspace, its floating flag, its original floating rectangle and its last display
   rectangle and usable area.  `DEFINE-SCRATCHPAD` declares a pad (positionally or with
   `:name`), validates every key and value by name, refuses an empty name, a bad command
   or a duplicate declaration in one load, and configures `"default"` by its name too.
   Unlike Umbriel, declaring a named pad never removes the implicit `"default"` pad, so
   every pre-D345 command keeps its meaning.  `(scratchpad-toggle)`,
   `(move-window-to-scratchpad)` and `(scratchpad-shown-window)` accept an optional pad
   name, and still accept a positional compositor for old callers; a positional
   compositor and `:name`/`:compositor` options are parsed by one helper.
2. **Options are real behaviour when the seam exists.**  `:spawn-when-empty` takes a
   command string (split on whitespace) or a non-empty word list; toggling an empty pad
   open records `(output . pad)` as the pending launch destination and runs the command
   through `SPAWN`, and `PLACE-NEW-WINDOW` consumes that destination for the next window
   on that output unless a rule names an explicit `:output` or `:workspace` destination.
   `:hide-when-empty` hides a visible pad when pruning drops its last member.
   `:proportional-size` scales a member's width, height and relative position when the
   usable area changes, while without it the member keeps its logical pixel size and is
   recentred.  `:modal` (default true) lets the pad draw the scratchpad dim/blur backdrop
   and own focus; `:modal nil` draws no backdrop and leaves the pad shown when focus moves
   to a window behind it.  `:sticky` moves a shown pad's members into the new selected
   workspace when the output switches workspace; a non-sticky pad hides on the switch.
   The backdrop is refreshed centrally for the focused output's visible modal pad, so an
   empty modal pad still draws it while its spawn command starts.
3. **Visibility is per output.**  A pad names at most one visible output; only one pad is
   visible on an output at a time, and different outputs can show different pads.
   Showing a pad on another output moves it there; opening another pad on the same output
   hides the first.  Showing an empty pad without `:spawn-when-empty` does nothing, while
   a pad opened empty with the option stays visible until the launched window arrives or
   the pad is toggled shut.  `REMOVE-OUTPUT` retargets pads visible on the departing
   output to the surviving output whose workspaces carry their windows.
4. **Members remember where they came from.**  Moving a window to a pad records its
   source output, workspace, floating state and floating rectangle before removing it from
   its workspace.  Showing places members as floating frames in the selected workspace of
   the pad's visible output; hiding takes them out and records their current rectangles.
   `RESTORE-WINDOW-FROM-SCRATCHPAD` returns a window to its remembered output, workspace
   and float state (falling back to the pad's visible output selection or the current
   workspace when the remembered workspace is gone) and hides the pad when its last member
   is restored.  `MOVE-WINDOW-TO-WORKSPACE` on a shown scratchpad member leaves the pad
   and restores the saved floating state and rectangle into the requested workspace, even
   when that is the workspace already displayed.  A configuration reload resets pad
   declarations and options without removing members; `SYNC-SCRATCHPADS` after the load
   drops named pads the new file no longer declares and restores their live windows.

**Consequences.**  A configuration can declare several independent scratchpads with
per-pad launch, empty-hide, proportional-size, modal and sticky behaviour, inspect them
through the exported collection and pad accessors, and restore members to their remembered
destinations.  The implicit `default` pad is always present and configurable, unlike
Umbriel's implicit pad being removed by any declaration.  The implementation deliberately
does not add Umbriel's `default_scratchpad` window-rule placement key, launch-token or
`capture_launches` destination propagation, the 10-second duplicate-launch suppression,
tiling layout configuration for scratchpads, one-window-at-a-time cycling, or
backdrop-click dismissal: a `:modal nil` pad simply skips the backdrop and stays shown,
and `:spawn-when-empty` captures only the next new window on the launching output.
`:proportional-size` also scales on any usable-area change (including an output resize or
mode change), not only on a transfer between monitors.  Pad names compare
case-insensitively in the collection while keeping their declared spelling for display.

**Evidence.**  `wayland.test.config` adds
`define-scratchpad-declares-options-and-validates` (options, default pad configuration,
reload reset and named-pad removal, and refused bad names/commands/unknown keys/duplicate
declarations).  `wayland.test.rattoon` adds six tests:
`named-scratchpads-keep-their-own-windows-and-toggles`,
`named-scratchpad-options-hide-when-empty-and-sticky`,
`scratchpad-spawn-when-empty-launches-and-joins-pad`,
`scratchpad-proportional-size-scales-across-outputs`,
`scratchpad-restores-to-remembered-workspace-state-and-reload` and
`scratchpad-visibility-is-per-output`; the existing scratchpad tests now read the pad
through `scratchpad-windows`/`scratchpad-named` and still pass.  Targeted
`wayland.test.config` + `wayland.test.init`: 2 suites, 132 tests, 0 failed, 0 skipped;
`wayland.test.rattoon`: 1 suite, 450 tests, 0 failed, 0 skipped; full suite:
**59 suites, 1901 tests, 0 failed, 0 skipped**.  `./scripts/check-loads.sh` loads all
six systems and reports `purity: no libwayland or libwlroots in the image`;
`./scripts/purity-check.sh` reports `purity: ok`; `--check-config` reports `loaded` for
both `rattoon/config/init.lisp` and `~/.config/rattoon/init.lisp`; `git diff --check` is
clean.  No real client, multi-monitor hardware or live session gate was run; multi-output
behaviour is exercised with headless fake outputs and fake windows.
