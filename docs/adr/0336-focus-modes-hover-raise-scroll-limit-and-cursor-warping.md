# D336 — Focus modes, hover raise, scroll limits and cursor warping

**Date:** 2026-12-29
**Status:** accepted; unit and headless checks only, no live pointer session.
**Slice:** Phase 5.4 of the Umbriel configuration plan
(`cl-compositor-framework/src/compositor.lisp`,
`cl-compositor-framework/src/package.lisp`,
`rattoon/src/compositor.lisp`, `rattoon/src/focus.lisp`,
`rattoon/src/pointer.lisp`, `rattoon/src/cursor.lisp`,
`rattoon/src/config.lisp`, `rattoon/src/init.lisp`,
`rattoon/src/settle.lisp`, `rattoon/src/maximize.lisp`,
`rattoon/src/gestures.lisp`, `rattoon/src/drag.lisp`,
`rattoon/src/package.lisp`, `rattoon/config/init.lisp`,
`tests/unit/config.lisp`, `tests/unit/rattoon.lisp`, `docs/`)

**Context.** Rattoon's follow-the-mouse setting was a boolean plus a rest delay: a
pointer entering another window gave it the keyboard and nothing else.  Umbriel's
`[input.focus]` section has three modes (`off`, `sloppy`, `always`), caps how far a
scrolling layout may scroll to reveal a hovered column, raises a hovered window after
an optional dwell, and raises a refocused window.  Its cursor section separately moves
the pointer to a window focused from the keyboard or to a newly opened focused window.
Rattoon had no pointer-warp seam in the framework and no notion of a focus reason, so
those settings could not be added correctly by a motion hook alone.

**Decision.**

1. **Focus modes replace the boolean while keeping it compatible.**  `set-pointer`
   accepts `:focus-mode` (`:off`, `:sloppy` or `:always`); `:focus-follows-mouse` still
   accepts a boolean or the mode keyword and maps true to `:sloppy`, while
   `compositor-focus-follows-mouse` stays true for any non-`:off` mode.  Giving both
   keys in one call is refused.  `:sloppy` focuses the window the pointer enters and
   leaves focus given elsewhere alone while the pointer rests; `:always` does the same
   and also calls the focus-under-pointer policy at the end of `apply-layout`, so a
   layout that moves another window under a stationary pointer refocuses it.  A focus
   mode other than `:off` is cancelled by a grab, data drag, overview or locked
   session.
2. **A scroll limit gates hover focus before any side effect.**  `:follows-mouse-max-scroll`
   takes NIL (no limit) or a non-negative number of viewport widths.  A tiled window in
   a scrolling group computes how far its column would need to move to be fully inside
   its region divided by the region width; a value above the limit refuses the hover
   without changing focus or raising the window.  A fully visible column needs zero
   scroll, so a limit of `0.0` admits only columns already fully visible.  Floating
   windows and non-scrolling layouts have no scroll limit.  A pointer over a dialog's
   parent also leaves the dialog focused while the pointer remains over that parent.
3. **Hover raising is a dwell timer separate from focus.**  `:hover-raises` defaults NIL
   (focus-only hovering, unlike Umbriel's true) and `:hover-raise-delay-ms` is an
   integer 0..10000 defaulting to 0.  When enabled, moving onto a window records it and
   either raises it at once or arms a reactor timer; moving onto another window
   replaces the timer, leaving cancels it, and the dwell callback raises the window
   with its popups only if it is still hovered and still has focus.  Staying on a
   window whose raise already fired does not arm again until the pointer leaves.
   `hover-raise-fired` is callable by tests instead of waiting on the clock.
4. **Refocus raising is a focus reason.**  `focus-change` takes `:reason` (`:command`,
   `:workspace`, `:activation`, `:system`, `:pointer`, `:hover` or `:open`), defaulting
   to `:command`.  With `:refocus-raises t` (default NIL, unlike Umbriel's true) a
   command, workspace/output switch, activation or system focus change raises the
   focused window; hover and pointer presses already have their own raise paths and
   opening windows are raised by placement.  The `cf:focus-surface` advice raises for
   framework-driven focus changes (close replacement, layer release) without repeating
   work done by `focus-change`.
5. **Cursor warping is a framework seam, not an injected device event.**  `cf:warp-pointer`
   moves the cursor node, updates pointer focus and marks the output dirty, but does not
   count as device activity: it does not wake a cursor hidden by typing or idle, send a
   relative-pointer delta, or move the idle clock.  It is a no-op during a grab, locked
   pointer or locked session, and respects a confined pointer and a window rule's
   confinement rectangle.  Rattoon binds `*pointer-warping*` around it so its motion
   policy does not treat the carried pointer as a new hover or corner entry.
6. **`set-cursor` owns `:follows-focus` and `:warp-on-open`.**  Both default NIL and an
   omitted key resets them like the rest of the cursor section.  `:follows-focus` moves
   the pointer to the visible centre of a window on a keyboard focus change, keyboard
   window move or desktop activation; pointer-driven focus, gestures, new windows and
   replacement focus after a close do not move it (a swipe gesture binds
   `*suppress-focus-warp*`).  `:warp-on-open` moves the pointer to a new window that
   takes focus as it opens, but not when it opens without focus, is an attached dialog,
   or opens while a pointer button is held.  The target is the centre of the frame's
   visible rectangle intersected with its output.

**Consequences.**  A file can choose sloppy or always focus, bound how far a scrolls
strip may be pulled by hover, make hover and refocus raise windows, and carry the
pointer to keyboard-focused or newly opened windows.  All defaults preserve rattoon's
previous focus-only, no-raise, no-warp behaviour; the differences from Umbriel's true
defaults for hover/refocus raising are documented in the setter docstrings and config
comments.  A compositor warp is no longer confused with device input: it does not
unhide a hidden pointer or deliver relative motion.  Scroll-limit refusal is tested by
arithmetic on the frame rectangle, not by a live scroll animation.  No real pointer,
touchpad or nested session was exercised.

**Evidence.**  `wayland.test.config` adds
`set-pointer-accepts-focus-modes-and-raise-options` and
`set-cursor-accepts-follows-focus-and-warp-on-open`.  `wayland.test.rattoon` adds
`focus-modes-sloppy-always-and-scroll-limit`,
`hover-raise-waits-for-the-dwell-and-cancels-on-leave`,
`refocus-raises-on-a-workspace-switch` and `cursor-follows-focus-and-warps-on-open`.
The `config rattoon` suites pass (522 tests, 0 failed).  The full suite reports 59
suites, 1866 tests, 0 failed, 0 skipped.  `./scripts/check-loads.sh` loads all six
systems with `purity: no libwayland or libwlroots in the image`;
`./scripts/purity-check.sh` reports `purity: ok`; `./scripts/rattoon.sh --check-config`
reports `loaded` for both `rattoon/config/init.lisp` and the user's
`~/.config/rattoon/init.lisp`; `git diff --check` is clean.  No live hardware or
nested session was exercised.
