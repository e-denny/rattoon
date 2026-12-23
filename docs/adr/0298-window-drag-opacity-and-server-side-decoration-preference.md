# D298 — Window drag opacity and asking clients for server-side decorations

**Date:** 2026-12-22
**Status:** accepted; unit tests only, no hardware needed.
**Slice:** appearance window chrome (`rattoon/src/config-support.lisp`,
`rattoon/src/decoration.lisp`, `rattoon/src/compositor.lisp`,
`rattoon/src/drag.lisp`, `rattoon/src/config.lisp`, `rattoon/src/package.lisp`)

**Context.** `SET-DECORATION` configured the decoration every frame starts from but had
no opacity for a window being moved, and its only client-decoration policy was
`:client-side t`, which asks clients to draw their own chrome.  Umbriel's `[appearance]`
section has `drag_opacity` and `prefer_no_csd`; rattoon needed the same two options
without adding a setter, a rule vocabulary or a schema (D11, D14, D222).  The rest of
Phase 2.1 — `outer_border_width`, `corner_shape` and `opaque_fullscreen` — needs
renderer or fullscreen-layout work that is not present in rattoon, so this slice takes
the config/behaviour subset the user selected on 2026-12-22.

**Decision.**

1. **`:drag-opacity` is a decoration value with a default of one.** `DECORATION` gains
   `DRAG-OPACITY` (default `1D0`), parsed by `PARSE-OPACITY-VALUE` as a real number in
   `0..1`; anything else is refused by `CONFIG-DECORATION-PLIST` with a message naming
   the option, for both `SET-DECORATION` and a window rule's `:decoration` plist.  The
   value is part of `DECORATION-PLIST`, so `DECORATION-OVER` copies it into a frame's
   resolved decoration.  One leaves the frame exactly as before, which preserves
   rattoon's existing behaviour and deliberately differs from Umbriel's `0.75` default.
2. **Only a move grab fades the frame, and only while it is active.**
   `BEGIN-FRAME-DRAG-OPACITY` multiplies the frame's resting opacity (`opacity-target`,
   from a window rule's `:opacity` or one) by `:drag-opacity` on the visual nodes
   `FRAME-VISUAL-NODES` lists, except the unfocused shade, which is separate dimming.
   A focus opacity animation already running for the frame is cancelled first so it
   cannot write the unfaded value back during the drag.  `END-FRAME-DRAG-OPACITY` puts
   the same nodes back to the resting target.  Both are called for the two move-grab
   paths: `FLOATING-GRAB` in mode `:move` (a title-bar or modifier drag of a floating
   window) and the framework's `MOVE-GRAB` started by a client-requested
   `xdg_toplevel.move`, through the rattoon `:after` method on
   `TOPLEVEL-MOVE-REQUESTED`.  Resize drags do not fade, and the grab's existing
   `GRAB-ENDED :after` methods restore opacity even when a grab is superseded or
   cancelled.  The fade follows the drag's existing grab lifetime rather than a second
   drag state; no animation table is involved.
3. **`:prefer-no-csd` asks every negotiation for server-side decorations.**
   `RATTOON-COMPOSITOR` gains a `PREFER-NO-CSD` slot (`COMPOSITOR-PREFER-NO-CSD`) set by
   `SET-DECORATION`'s `:prefer-no-csd`, defaulting to NIL so a session that does not name
   it keeps agreeing with each client's request.  When true,
   `TOPLEVEL-DECORATION-MODE-ANSWER` answers `:server-side` whatever the client asked
   for; a client that never bound the manager still gets the compositor bar through the
   existing path.  `:client-side t` wins when both are set, preserving the existing
   forced client-side policy.  The option is a `SET-DECORATION` key and not a rule key,
   because it is the protocol answer every client receives, and `SET-DECORATION` already
   re-answers windows already on screen through `ANSWER-DECORATION-MODES`.
4. **Reload restores defaults.** `BEGIN-CONFIGURATION` resets the decoration (and with
   it `:drag-opacity` to `1D0`) and clears `PREFER-NO-CSD` beside the existing
   `:client-side` reset.  A reload whose `SET-DECORATION` omits either option therefore
   applies the behaviour-preserving default again and re-answers negotiation.

**Consequences.** A configuration can fade a floating window while it is moved, with
the fade multiplying any window-rule opacity, and can ask decoration-capable clients to
leave chrome to the compositor.  Omitting both options changes nothing; the shipped
configuration documents them without enabling them.  `:prefer-no-csd t` only reaches
clients that negotiate `zxdg_decoration_manager_v1`, and a client that negotiates after
the option is set reads the current compositor policy; one already running is re-answered
by `SET-DECORATION` and by a reload that calls it.  Known limits: `:outer-border-width`,
`:corner-shape` and `:opaque-fullscreen` remain deferred; drag opacity is not applied to
overview ghost drags or resize grabs; no live renderer/VT gate was run.

**Evidence.** `wayland.test.config` adds `decoration-drag-opacity-is-checked-and-prefer-no-csd-is-stored`
covering the stored value, validation refusal outside `0..1`, the `:prefer-no-csd` reset
on reload and the default `1D0` (29 tests).  `wayland.test.rattoon` adds three tests:
`prefer-no-csd-asks-clients-for-server-side-decorations` for the default, the
`:server-side` answer, `:client-side` precedence and reset;
`drag-opacity-fades-a-floating-window-while-it-moves` for the client and chrome nodes
fading on a bar move, staying faded during motion, restoring on release and staying
unfaded on a resize drag; and
`drag-opacity-multiplies-the-rule-opacity-and-restores-after-a-client-move` for the
framework move-grab path (348 tests).  The targeted run reports 2 suites, 377 tests,
0 failed, 0 skipped.  The full suite reports 58 suites, 1676 tests, 0 failed, 0 skipped;
`./scripts/check-loads.sh` loads all six systems and reports
`purity: no libwayland or libwlroots in the image`; `./scripts/purity-check.sh` reports
`purity: ok`; `git diff --check` is clean.  No live renderer/VT/hardware gate was run.
