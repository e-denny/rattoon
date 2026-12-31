# D344 — Named submaps, mouse/wheel and modifier-only chords, and layout-aware ASCII fallback

**Date:** 2026-12-31
**Status:** accepted; unit, configuration and headless tests only, no hardware, VT or GPU gate needed (no renderer change).
**Slice:** Umbriel configuration Phase 6.2 (`cl-compositor-framework/src/keybindings.lisp`,
`cl-compositor-framework/src/xkb.lisp`, `cl-compositor-framework/src/compositor.lisp`,
`cl-compositor-framework/src/package.lisp`, `rattoon/src/config-support.lisp`,
`rattoon/src/config.lisp`, `rattoon/src/pointer.lisp`, `rattoon/src/package.lisp`,
`rattoon/config/init.lisp`, `tests/unit/config.lisp`, `tests/unit/input.lisp`,
`docs/`)

**Context.** D339 gave the binding table a table-form plist with release, repeat,
cooldown and lock/inhibit flags, but left Phase 6.2's four gaps: there was no named-submap
context, no mouse-button chords (mouse buttons never reached the binding table), no
modifier-only tap, and shortcut lookup used only the name supplied with a key event.
On a multi-layout keymap that name is the layout-0 unshifted name while the person's
active layout can be Cyrillic or a swapped Latin layout, so a Cyrillic layout could not
use ASCII-letter bindings and a German layout matched the us layout's letter instead of
the symbol actually typed.

**Decision.**

1. **Submaps are a stack on the keybinding table.**  A chord spec may start with
   `submap[NAME],` (the comma is optional); the binding stores that membership.  The
   table owns an active-submap stack (`enter-submap`, `reset-submap`, `clear-submaps`,
   `active-submap`): entering a name pushes, `:reset` pops one level, and lookup uses
   the top of the stack.  A binding's table-form `:submap NAME|:reset` records a
   post-action transition on the binding; the exported `SUBMAP` command, written
   `(submap "resize")` or `(submap :reset)` in Lisp actions, changes the stack
   directly.  A default-context binding is normally skipped while a submap is active,
   except a binding whose action is literally `(submap :reset)` or `(submap "reset")`,
   which is marked `submap-reset` and remains reachable from any depth as an emergency
   exit (Umbriel's `submap reset` fallback).  The transition applies only after the
   action actually ran, so a cooldown-suppressed action does not change the active
   submap; repeat is disabled on bindings that carry a transition or are modifier-only
   or wheel chords, matching Umbriel.  `:unbind` is scoped to the prefix's submap;
   configuration reload records the four-field chord (key, modifiers, submap,
   modifier-only) and clears the stack to the default context before the new file runs.
   A helper function that happens to call `SUBMAP` is not recognized as the literal reset
   fallback — the check is syntactic like Umbriel's action-string check.
2. **Mouse and wheel chords are names in the same table and require a modifier.**
   `MouseLeft`, `MouseRight`, `MouseMiddle`, `MouseBack` and `MouseForward` join the
   wheel names; `WheelUp`/`WheelDown`/`WheelLeft`/`WheelRight` are accepted as aliases
   and normalized to rattoon's existing `ScrollUp`/`ScrollDown`/`ScrollLeft`/
   `ScrollRight` names so the pointer path and configuration reload see one binding.
   Parsing refuses an unmodified mouse or wheel chord, so a file cannot swallow ordinary
   pointer input.  The framework resolves pointer-button chords in
   `INJECT-POINTER-BUTTON` before the switcher, grabs and pointer policy: a matched
   press is consumed, its release is consumed too, and the binding's press/release
   actions, cooldown, submap and policy flags work as for a key.  Both the backend
   keywords (`:side`, `:extra`) and `BTN_BACK`/`BTN_FORWARD` codes map to the same
   `MouseBack`/`MouseForward` names; the `:side`/`:extra` keywords now carry their
   evdev codes when sent to a client.  A locked session admits only a mouse chord with
   `:allow-when-locked`; keyboard-shortcuts inhibition does not suppress mouse chords,
   matching Umbriel.  Wheel chords keep the existing pointer-axis path (now also
   applying a post-action submap transition) and its 150 ms one-gesture cooldown.
3. **A modifier-only chord is a clean tap on one modifier.**  A chord consisting of one
   modifier name (`Super`, `Alt`, `Ctrl`, `Shift`, with the existing aliases) is stored
   as a modifier-only binding with that modifier's mask and a canonical key name.
   Pressing exactly that modifier alone arms a pending tap; any fresh key press, pointer
   button or scroll cancels it, so holding Super to form Super+h never also fires the
   Super tap.  When the modifier is released with the tap still armed, and the binding
   is still allowed by lock/inhibit policy, its press action runs after the release is
   delivered.  A modifier-only binding cannot have `:release`; repeat is disabled; its
   submap membership and transitions behave like any other binding.
4. **Layout-aware ASCII fallback uses the active layout and configured siblings.**
   `CF.INPUT:KEY-SHORTCUT-NAMES-FOR-CODE` asks the keymap for the active layout's
   level-zero symbol; when that symbol is not printable ASCII it returns the first
   printable ASCII symbol the same physical code carries in another configured layout
   as well.  An ASCII active symbol is authoritative (a German `z` does not match the
   us layout's `y` on the same code), and a single Russian layout does not invent a us
   fallback.  `HANDLE-KEY`, when given a device code, uses those names for binding
   lookup, so the newest binding still wins across the active and fallback names;
   without a code (injected names and scripts) the explicit keysym name is matched as
   before.  The existing exact-modifier matching and Caps/Num lock exclusion (locked
   modifiers are not in the depressed mask) are unchanged.

**Consequences.** A configuration can now express modal key maps with stacked named
submaps and an emergency reset, bind mouse and wheel gestures that require a modifier,
tap a modifier alone, and use ASCII-letter shortcuts on non-ASCII or swapped Latin
layouts.  Actions remain Lisp forms rather than Umbriel action strings; the table form's
`:repeat` still defaults NIL unlike Umbriel; repeat is disabled for modifier-only,
wheel and transition bindings; a default-context reset exit is recognized only when the
action is literally a `SUBMAP` reset form; and programmatic `CF:ADD-KEYBINDING` callers
can still add an unmodified mouse chord even though configuration parsing refuses it.
Wheel bindings run on the pointer-axis policy path (unchanged for lock handling), and no
real-hardware multi-layout client, mouse device or VT gate was exercised; the tests
drive synthetic keys, mouse buttons, axes and compiled us/de/ru keymaps.

**Evidence.** `wayland.test.config` adds
`define-key-parses-submaps-mouse-wheel-and-modifier-only-chords`,
`define-key-refuses-bad-submap-and-chord-specs`,
`submaps-switch-matching-and-reset`, `submaps-unbind-and-reload-are-scoped`,
`mouse-and-wheel-bindings-run-with-their-modifier`,
`modifier-only-chords-fire-on-a-clean-tap` and
`layout-aware-ascii-fallback-matches-shortcuts`; `wayland.test.input` adds
`shortcut-key-names-use-active-layout-and-ascii-fallback`.  The full suite reports
59 suites, 1894 tests, 0 failed, 0 skipped.  `./scripts/check-loads.sh` loads all six
systems and reports `purity: no libwayland or libwlroots in the image`;
`./scripts/purity-check.sh` reports `purity: ok`; `--check-config` reports `loaded` for
both `rattoon/config/init.lisp` and `~/.config/rattoon/init.lisp`; `git diff --check`
is clean.
