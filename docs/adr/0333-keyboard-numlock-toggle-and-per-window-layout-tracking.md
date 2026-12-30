# D333 — Keyboard `:numlock-toggle` and per-window `:track-layout`

**Date:** 2026-12-29
**Status:** accepted; headless and unit checks only, no hardware or VT gate.
**Slice:** Phase 5.1 of the Umbriel configuration plan
(`cl-compositor-framework/src/xkb.lisp`,
`cl-compositor-framework/src/compositor.lisp`,
`cl-compositor-framework/src/libinput.lisp`,
`cl-compositor-framework/src/package.lisp`,
`cl-wayland-server/src/seat.lisp`, `cl-wayland-server/src/package.lisp`,
`rattoon/src/session.lisp`, `rattoon/src/config.lisp`,
`rattoon/config/init.lisp`, `tests/unit/input.lisp`,
`tests/unit/config.lisp`, `tests/unit/rattoon.lisp`,
`tests/unit/server.lisp`, `docs/`)

**Context.** Phase 5.1 of the Umbriel configuration plan names two keyboard keys
beyond the XKB names `SET-KEYBOARD` already owns: `numlock_toggle`, which turns
Num Lock on for the first keyboard, and `track_layout`, a choice between one layout
for the session (`global`) and remembering a layout per focused window (`window`).
Rattoon compiled one keymap for its single seat and updated an xkb state per key,
but had no operation for setting a lock modifier or an explicit layout group, kept
one global xkb state without rebuilding it when a configured keymap replaced the
default, and did not track layout groups across window focus.  Both keys describe
existing keyboard state, so the work extends `SET-KEYBOARD` and the framework's
keyboard seam rather than adding a new configuration object.

**Decision.**

1. **`SET-KEYBOARD` accepts `:numlock-toggle` and `:track-layout`.**  Both are part
   of the keyboard section: an omitted `:numlock-toggle` resets to NIL and an
   omitted `:track-layout` resets to `:global`.  Unknown keys and a
   `:track-layout` other than `:global` or `:window` are refused by name.
   `BEGIN-CONFIGURATION` resets the keyboard policy before a reload evaluates the
   file, without touching the installed keymap or the shared lock state.  A keymap
   that fails to compile still leaves the previous keyboard and policy in place.
2. **The initial Num Lock state is settled once and lock keys stay shared.**
   `:numlock-toggle` defaults to NIL in rattoon, unlike Umbriel's `true`, so an
   existing configuration with no new key keeps Num Lock untouched.  When it is
   true, `cf:set-keyboard-policy` seeds Num Lock through
   `cf.input:set-lock-key`, and `cf:note-keyboard-device` — called from the libinput
   device-added path for a keyboard — settles the initial state when the first
   physical keyboard appears first.  Once settled, reloads and later keyboards do
   not change the lock: lock keys are shared by every keyboard and survive reloads
   and hotplug.  The lock bit is discovered by tapping the key in a throwaway
   `xkb_state`, so the code does not hard-code which modifier is Num Lock.
3. **The xkb state gains explicit mask and layout operations.**  `cf.input` now
   wraps `xkb_state_update_mask` and `xkb_keymap_num_layouts`, exporting
   `keymap-layout-count`, `set-modifiers-state`, `set-modifiers-layout` and
   `set-lock-key`.  `set-modifiers-state` validates the layout index against the
   state's keymap and preserves omitted masks.  `UPDATE-MODIFIERS` resolves a key
   name's keycode through the state's own keymap rather than the session default,
   so a configured layout can move a keysym without every later key still using
   the default map's keycode.
4. **A new keymap rebuilds the modifier state over it.**  `cf:install-keymap`
   creates a fresh modifiers state for the new keymap and copies the held, latched
   and locked masks and the current layout across, clamped to the new keymap's
   layout count, before unreffing the old state and keymap.  The old state
   referenced the old keymap, so this also closes a use-after-free when a
   configuration replaced its keymap, and keeps Num Lock and the active layout
   through a reload.
5. **`:track-layout :window` remembers a layout group per toplevel.**
   `cf.compositor` stores a `:global`/`:window` mode, a per-toplevel layout-group
   hash table and the Num Lock policy.  In `:window` mode `focus-surface` asks
   `track-keyboard-layout-focus` to save the outgoing toplevel's group and restore
   the incoming toplevel's remembered group, or layout 0 for a window that has
   never had focus.  Popups, layer surfaces, lock surfaces and NIL focus are not
   tracked and keep the current layout, so panels and menus taking focus do not
   reset a window's layout.  Destroying or unmapping a surface removes its entry.
6. **Focus carries the restored layout to the client.**  `focus-surface` syncs the
   compositor's modifier state to the seat before calling
   `srv:set-keyboard-focus`, so the new client's `wl_keyboard.enter` and its
   following `wl_keyboard.modifiers` carry the restored group.  The server gains
   `srv:send-keyboard-modifiers`, which records the seat's masks and group even
   without focus and sends a modifier-only event to the focused client's keyboards;
   it is used when entering `:window` tracking resets a populated session to
   layout 0.  A reload in `:window` mode clears the remembered layouts and starts
   the active layout on layout 0, matching the documented "a reload clears the
   remembered layouts".
7. **Layout selection itself remains the XKB keymap's.**  Switching between the
   configured layouts uses an XKB option such as `grp:alt_shift_toggle`; the
   framework tracks whatever group the keymap's compatibility rules produce.  No
   `keyboard-layout-next`/`keyboard-layout-set` commands, layout-list query or
   systemd-localed fallback were added in this slice.

**Consequences.**  A configuration can ask for Num Lock to start on for the first
keyboard and can give each window its own remembered layout with the same
`SET-KEYBOARD` call it already uses for XKB names and repeat timing.  With no new
keys the behaviour is unchanged: Num Lock is untouched and one layout still serves
the whole session.  The keymap's modifier state now follows the configured keymap,
and replacing a keymap preserves locks and layout instead of resetting the state.
In `:window` mode a window's layout is remembered when focus leaves it and restored
on return; a panel or popup keeps the current layout, a fresh window starts on the
first layout, and a reload clears every remembered layout.  Physical keyboard LED
updates through libinput are not part of this slice because the tree has no LED
update path yet; the lock state is the compositor's xkb state that clients and
key handling see.  `:numlock-toggle` defaults to NIL rather than Umbriel's true, a
deliberate difference preserving previous behaviour.  No live VT/DRM/nested or
hardware keyboard session was exercised.

**Evidence.**  `wayland.test.input` adds
`a-modifier-state-can-switch-layouts-and-preserve-masks` and
`a-lock-key-can-be-set-without-touching-the-layout`.  `wayland.test.config` adds
`a-keyboard-section-sets-numlock-and-layout-tracking`,
`a-keyboard-section-after-the-first-keyboard-does-not-change-locks` and
`set-keyboard-refuses-unknown-options-and-bad-track-layout`.
`wayland.test.rattoon` adds `per-window-layout-tracking-restores-each-window`
(two windows keep separate groups, popups and panels keep the current layout, a
reload resets and clears the remembered layouts, and omitting `:track-layout`
returns to global).  `wayland.test.server` adds
`a-modifiers-resend-carries-the-seat-layout-without-a-key`.  Targeted suites
`input config server` report 6 suites, 235 tests, 0 failed, 0 skipped; `config
rattoon` reports 2 suites, 501 tests, 0 failed, 0 skipped; the full suite reports
59 suites, 1840 tests, 0 failed, 0 skipped.  `./scripts/check-loads.sh` loads all
six systems and reports `purity: no libwayland or libwlroots in the image`;
`./scripts/purity-check.sh` reports `purity: ok`;
`./scripts/rattoon.sh --check-config` reports `loaded` for both
`rattoon/config/init.lisp` and the user's `~/.config/rattoon/init.lisp`;
`git diff --check` is clean.  No live VT/DRM/nested/hardware session was run.
