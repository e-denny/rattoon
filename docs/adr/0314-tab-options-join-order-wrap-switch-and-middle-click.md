# D314 — Tab options join, order, wrap, switch and close tabs

**Date:** 2026-12-27
**Status:** accepted; unit and headless tests only, no hardware needed.
**Slice:** Phase 3.2 tabs options (`rattoon/src/config-support.lisp`,
`rattoon/src/frame.lisp`, `rattoon/src/workspace.lisp`, `rattoon/src/compositor.lisp`,
`rattoon/src/decoration.lisp`, `rattoon/src/drag.lisp`, `rattoon/src/pointer.lisp`,
`rattoon/src/config.lisp`, `rattoon/src/maximize.lisp`, `rattoon/src/package.lisp`,
`rattoon/config/init.lisp`, `tests/unit/config.lisp`, `tests/unit/rattoon.lisp`, `docs/`)

**Context.** Phase 3.2 of the Umbriel configuration plan asks for the `[layout.tabs]`
table: `default_display`, `new_tab_position`, `wrap_focus`, `scroll_switches_tabs` and
`middle_click_closes`. Rattoon already had frames that hold a stack of clients with one
shown, tab strips with clickable slots and cycle buttons, and `ROTATE-FRAME` to step
through tabs, but none of the five choices was configurable. Every default must preserve
the previous picture and behaviour when a key is omitted, including the wheel over a bar
going to the client and middle clicks reaching the window.

**Decision.**

1. **`SET-TABS` owns the five session-wide tab choices.** New accessors
   `COMPOSITOR-DEFAULT-DISPLAY`, `COMPOSITOR-NEW-TAB-POSITION`, `COMPOSITOR-WRAP-FOCUS`,
   `COMPOSITOR-SCROLL-SWITCHES-TABS` and `COMPOSITOR-MIDDLE-CLICK-CLOSES` live on
   `RATTOON-COMPOSITOR`; `SET-TABS` validates and changes them, refuses an unknown key or
   value by name, and leaves omitted keys at their current values. The defaults are
   `:normal`, `:end`, true, NIL and NIL: `:default-display` and `:new-tab-position`
   accept keyword and string spellings (`:after-active`, `after_active`), and
   `:scroll-switches-tabs` is NIL here because that preserves rattoon's previous
   behaviour where Umbriel defaults it to true. `BEGIN-CONFIGURATION` resets all five
   before a reload.
2. **`:default-display :tabbed` joins a newcomer to the active frame.** When a tiled window
   would otherwise start a new frame by the layout's insertion rule, `:tabbed` puts it in
   the target or focused frame as a tab (WORKSPACE-ADD-WINDOW's existing anchor order).
   An explicitly focused empty slot is still filled, a `:float` rule and the scratchpad
   still make floating frames, and the choice applies under every layout even though
   Umbriel says dwindle tiles cannot be tabbed. `ASSIGN-CLIENT` passes the session's
   display and position choices, and `RESTORE-MINIMIZED-WINDOW` counts as an arrival too.
3. **`:new-tab-position :after-active` places a joined tab beside the shown one.**
   `FRAME-ADD-CLIENT` gains `:after-active`: true inserts a new client immediately after
   the shown tab's index instead of appending it, and the newcomer is shown either way.
   `ASSIGN-CLIENT` (rules, overview moves and explicit moves) and `WORKSPACE-ADD-WINDOW`
   pass the session's position; the model default remains `:end` so direct callers and
   tests keep the old order.
4. **`:wrap-focus` decides whether tab cycling wraps at the ends.** `FRAME-ROTATE` and
   `WORKSPACE-ROTATE-FRAME` gain `:wrap`; NIL stops at the first or last tab and returns
   the client already shown (a no-op that still answers the current tab). `ROTATE-FRAME`
   reads the session setting, and `FRAME-TAB-AT`'s overflow cycle buttons clamp to the
   shown tab at the ends instead of wrapping. `FOCUS-NEXT-WINDOW`/`FOCUS-PREVIOUS-WINDOW`
   are unchanged: they walk the group's window order rather than tab order.
5. **`:scroll-switches-tabs` makes the wheel over a bar step through its tabs.**
   `CF:ON-POINTER-AXIS` still gives a modifier scroll binding first; when no binding
   matched and the switch is on, `TAB-BAR-FRAME-AT` finds the topmost Shown frame whose
   drawn bar contains the pointer (a hidden bar from `:visible`, `:hide-when-single`,
   fullscreen or client-side decoration is not a target). A positive notch (down or
   right) shows the next tab and a negative one the previous, the frame's group focuses
   the newly shown client as a tab click does, and the existing scroll-binding cooldown
   makes one gesture one step. The event is consumed; a pointer over no drawn bar leaves
   the scroll to the client.
6. **`:middle-click-closes` closes the tab slot under a middle press.** In
   `CF:ON-POINTER-BUTTON`, when the setting is on, a middle press uses
   `TAB-AT ... :slots-only t` so cycle buttons are not mistaken for slots, then asks that
   client to close through `CLOSE-WINDOW` and consumes the press. With the default NIL
   the framework's path runs and the window's client hears the middle click.

**Consequences.** A configuration can start new windows as tabs, choose where a joined tab
sits, stop or wrap tab cycling, cycle tabs with the wheel over a bar and close tabs with a
middle click on their slots. Omitting every key preserves rattoon's previous behaviour
exactly (including ordinary scrolling and middle clicks reaching the window).
Known limits: a `[[workspace]]` `layout.tabs` override for one workspace is not part of
this slice and waits for the per-workspace layout-options slice; `:scroll-switches-tabs`
defaults to NIL unlike Umbriel's true; `:default-display :tabbed` can tab windows in
dwindle/floating layouts because rattoon frames support tabs everywhere; no live
renderer/VT/hardware gate was run.

**Evidence.** `wayland.test.config` adds
`tab-behaviour-settings-are-validated-and-reset` (string spellings, an omitted key keeping
its value within a load, and all five defaults restored on reload) and
`tab-behaviour-options-refuse-unknown-values-and-keys` (unknown display, unknown tab
position and unknown option key refused by name). `wayland.test.rattoon` adds
`default-display-tabbed-joins-new-windows-as-tabs`,
`new-tab-position-places-a-joined-tab-after-the-active-one`,
`wrap-focus-stops-tab-cycling-at-the-ends` (including the overflow cycle button),
`scroll-over-a-bar-switches-tabs-when-configured` (cooldown included, and the default off
case) and `middle-click-on-a-tab-closes-when-configured` (accepted and default off case).
The targeted run reports `3 suites, 492 tests, 0 failed, 0 skipped`; the full suite reports
`58 suites, 1746 tests, 0 failed, 0 skipped`. `./scripts/check-loads.sh` loads all six systems and reports
`purity: no libwayland or libwlroots in the image`; `./scripts/purity-check.sh` reports
`purity: ok`; `./scripts/rattoon.sh --check-config rattoon/config/init.lisp` reports
`config: rattoon/config/init.lisp: loaded`; `git diff --check` is clean. No live
renderer/VT/hardware gate was run.
