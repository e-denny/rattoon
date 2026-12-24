# D306 — A tab strip can cap and scroll its run

**Date:** 2026-12-23
**Status:** accepted; unit and headless pixel tests only, no hardware needed.
**Slice:** appearance tab-bar overflow settings (`rattoon/src/decoration.lisp`,
`rattoon/src/compositor.lisp`, `rattoon/src/config-support.lisp`,
`rattoon/src/animation.lisp`, `rattoon/src/motion.lisp`, `rattoon/src/package.lisp`)

**Context.** Umbriel's `[appearance.tab_bar]` has `max_tabs` and `overflow`: a strip with
more tabs than `max_tabs` either scrolls a run following the active tab with `‹` and `›`
cycle buttons, or shrinks every slot to fit. Rattoon drew every tab and always narrowed
the slots equally to fit, with no cap and no way to reach a strip that was not drawn.
This is the next part of Phase 2.4; `:attach`, `:gap` and the tab-bar colour table remain.

**Decision.**

1. **`:max-tabs` and `:overflow` on `DECORATION`.** `DECORATION` gains `MAX-TABS`
   (default 0, meaning every tab) and `OVERFLOW` (default `:shrink`, rattoon's previous
   behaviour; Umbriel defaults to `:scroll`), with exported accessors
   `DECORATION-MAX-TABS` and `DECORATION-OVERFLOW`. `CONFIG-DECORATION-PLIST` accepts
   an integer from 0 to 64 and `:shrink`/`:scroll` (keywords or strings), refusing
   anything else with a message naming the option; `DECORATION-PLIST` carries both so a
   window rule's `:decoration` plist can override them.
2. **Shrink keeps every tab, scroll shows a run.** `TAB-STRIP-BOUNDS` returns the
   visible run: a `:shrink` strip, a zero cap or a count that fits shows every tab from
   zero; a `:scroll` strip with a positive cap shows at most `MAX-TABS` slots and moves
   only as far as needed to keep the shown tab in view, using the run start remembered
   by the frame's decoration nodes so stepping through tabs shifts the strip one slot at
   a time. `:shrink` ignores `:max-tabs`, matching Umbriel's own split.
3. **Cycle buttons are part of the bar and its hit test.** `FRAME-TAB-LAYOUT` leaves a
   cycle button and `TAB-GAP` at each end of a scrolling bar and lays the visible run
   out between them; a non-scrolling strip keeps the previous geometry exactly.
   `FRAME-TAB-CONTROLS` returns the `:previous` and `:next` button rectangles, and
   `SYNC-FRAME-DECORATION` draws each button's `‹`/`›` glyph in a reused text node with
   the active/inactive title colour and hides it when the strip does not scroll.
   `FRAME-TAB-AT` answers the neighbour client for a press on either button (wrapping at
   the ends), so `TAB-AT`/`SELECT-TAB` cycle tabs through the same path a tab-slot press
   uses; the buttons are not hit-testable scene nodes of their own.
4. **Node lifecycle and reset.** The two button text nodes are created with a frame's
   decoration, placed beneath its client with the other chrome, included in the chrome
   node lists that hide, remove, animate and fade a frame, and hidden by default. The
   remembered run start lives on the frame's decoration nodes. Both settings live on
   `DECORATION`, which `BEGIN-CONFIGURATION` resets to `+PLAIN-DECORATION+`, so a reload
   that omits them restores 0 and `:shrink`.

**Consequences.** A configuration can cap a tab strip and turn overflow into a scrolling
run with clickable cycle buttons, or keep the previous shrink-to-fit picture. Nothing
changes when the keys are omitted: `:shrink` with `:max-tabs 0` lays out all tabs exactly
as before and draws no buttons. Hidden tabs off the run are not drawn and not pressable
until the run reaches them, while keyboard tab switching still reaches every tab and
moves the run. Known limits: `:attach`, `:gap` and the tab-bar colour table are not in
this slice; the cycle buttons draw text on the frame background with the title colours
and have no hover/press tint yet; no live renderer/VT/hardware gate was run.

**Evidence.** `wayland.test.config` adds
`tab-overflow-settings-are-validated-and-reset`, covering stored cap and mode, the string
spelling, refusal of 65, -1 and an unknown mode, rule overrides and reset on reload (36
tests). `wayland.test.rattoon` adds `max-tabs-scrolls-or-shrinks-the-strip`, covering the
run ending at the shown tab, the cycle button texts, previous/next button hit tests with
wrap, a click selecting the previous tab, the run staying when the selected tab is
already visible, stepping before the run shifting it one slot back, and `:shrink`
ignoring `:max-tabs` and drawing no buttons (363 tests). The existing raised-window
stacking test now includes the two button nodes in a frame's chrome block. The targeted
run reports 2 suites, 399 tests, 0 failed, 0 skipped. The full suite reports 58 suites,
1701 tests, 0 failed, 0 skipped. `./scripts/check-loads.sh` loads all six systems and
reports `purity: no libwayland or libwlroots in the image`; `./scripts/purity-check.sh`
reports `purity: ok`; `./scripts/rattoon.sh --check-config rattoon/config/init.lisp`
reports `config: rattoon/config/init.lisp: loaded`; `git diff --check` is clean. No live
renderer/VT/hardware gate was run.
