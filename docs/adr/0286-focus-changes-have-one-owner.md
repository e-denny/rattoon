# D286 — Focus changes have one owner

**Date:** 2026-12-21
**Status:** accepted; unit tests only, no hardware needed.
**Slice:** the Focus change module (`rattoon/src/focus.lisp`)

**Context.** D215 and D226 put Decoration resolution after Keyboard focus at each
caller that moved focus without a command, and D247 made a focus change lay the Layout
out because a scrolling strip's rectangles depend on the focused Window.  Each new path
restated that order: Group switches, Overview selection, maximize, minimize, restore,
scratchpad, drag, click-to-focus, follow-the-mouse, activation, a mapped window and the
session's output prune.  D226's "why not reorder" argument kept the explicit sync at the
call sites so the colours would not depend on statement order; the cost was that every
new focus path could get the order wrong, and several called `sync-decorations` twice or
laid out before the keyboard moved.

**Decision.** `rattoon/src/focus.lisp` owns the ordering, behind two exported operations.
`focus-change` is a requested focus: it takes a Group and a Window or NIL, updates the
Group's focused Window and shown tab, the focused Output and the seat's Keyboard focus,
then runs `apply-layout` (which resolves the Decoration); NIL clears the Keyboard focus
and still lays the Group out, and a Window not in the Group is refused.  `reconcile-focus`
is the inbound half: it reads the seat's Keyboard focus; a Window in a Frame updates the
Group focus, focused Output, Layout and Decoration, while any other Surface leaves the
model and focused Output alone and resolves only the Decoration.  Raising a Window stays
outside a Focus change (D45).  Every rattoon direct focus caller uses one of the two
operations; Group switch and Overview keep hiding, showing and animating their Groups but
delegate the focus tail.  Framework-internal focus and the `*focus-changed-hook*` advice
stay unchanged.  `sync-decorations` remained exported for non-focus callers at the
time; D289 later makes `apply-layout` the one Screen settle pass and replaces it with
an internal `refresh-chrome`, leaving the focus ownership here unchanged.  The old
internal helpers `focus-client` and `sync-focused-window` are gone.

**Consequences.** The order "model and seat focus, then Layout, then Decoration" is
stated once, and a new focus path calls the module instead of copying the sequence.
D226's rule stands; this supersedes only its placement rationale that left enforcement at
the callers.  The two operations are exported from `rattoon` and listed in
`docs/config-and-control.md`, and **Focus change** is in `GLOSSARY.md`.  D215's advice
seam remains for plugins that call `cf:focus-surface` themselves; a non-Window Keyboard
focus still changes no Group focus or focused Output and only re-resolves Decoration.

**Evidence.** `wayland.test.rattoon` grows by four tests -- requested focus with a Window,
requested focus with NIL in an empty Group, reconcile following a Window on the seat, and
reconcile leaving the model alone for a non-Window Surface -- and reports 318 tests, 0
failed; the existing D226 and D247 rendered-pixel tests are unchanged.  The full suite
reports 57 suites, 1,638 tests, 0 failed, 0 skipped.
