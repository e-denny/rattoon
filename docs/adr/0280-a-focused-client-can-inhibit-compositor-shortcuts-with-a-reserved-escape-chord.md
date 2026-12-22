# D280 — A focused client can inhibit compositor shortcuts, with a reserved escape chord

**Context.**  The Phase 6 protocol row for `keyboard-shortcuts-inhibit` had only
its XML vendored.  A fullscreen game, remote-desktop viewer or presentation
client that needs Alt+Tab, Super bindings or the switcher to reach it had no way
to ask; conversely a client must not be able to take away the one chord that
lets a person leave a wedged VT session.  The protocol allows the compositor to
keep reserved shortcuts, so rattoon's VT chord needs to remain reachable while
an inhibitor is active.

**Decision.**  Implement `keyboard-shortcuts-inhibit-unstable-v1` at version 1.

1. **Server state machine** (`cl-wayland-server/src/keyboard-shortcuts-inhibit.lisp`,
   resources in `objects.lisp`, events in `events.lisp`):
   `zwp_keyboard_shortcuts_inhibit_manager_v1.inhibit_shortcuts` validates that
   surface and seat belong to the manager's client, refuses a second live
   inhibitor on the same surface and underlying seat with
   `already_inhibited`, creates a `zwp_keyboard_shortcuts_inhibitor_v1` linked
   from the surface and manager, and sends `active` immediately.  Destroying the
   inhibitor unlinks it and clears its state; destroying the manager only drops
   its pointer to the inhibitors, leaving them active; destroying the surface
   makes its inhibitors inert but keeps their ids alive and sends no `inactive`,
   as the protocol specifies.  `surface-keyboard-shortcuts-inhibited-p` asks
   whether a mapped surface holds a live active inhibitor (optionally for a
   given seat).
2. **Framework key path** (`cl-compositor-framework/src/headless.lisp`):
   `make-headless-compositor` advertises the manager global and exports
   `cf:keyboard-shortcuts-inhibited-p`, true when the seat's keyboard-focused
   surface has an active inhibitor.  `handle-key` keeps the lock, drag-escape
   and active-grab paths first, then, while shortcuts are inhibited, sends the
   key to the focused client and skips the switcher and normal bindings; a
   binding marked `:reserved t` still runs (and its release stays consumed).
   The keybinding structure and `add-keybinding` accept `:reserved`.
3. **Rattoon's escape hatch**: `install-vt-bindings` marks Ctrl+Alt+F1..F12
   reserved, so a stuck inhibited client cannot take away the console chord.

**Consequences.**  A focused client can bind the manager, inhibit shortcuts on
its surface and seat, receive its keys directly, and still has the compositor's
reserved VT chord available.  An unfocused or unmapped surface's inhibitor has
no effect and produces no event when focus or mapping changes, matching the
protocol.  Known limits: there is no user-facing mechanism to deactivate an
inhibitor and therefore `inactive` is never sent after creation; the server does
not re-send `active` on a later focus change (the inhibitor remains active in
the state machine); one seat is assumed by rattoon though the protocol API
carries the seat; and no real game or fullscreen client has been exercised
against it.

**Evidence.**  New suite `wayland.test.keyboard-shortcuts-inhibit` (9 tests):
manager global, active on creation and linkage, `already_inhibited` even across
two client seat bindings, destroy restoring shortcuts, unmap/remap without
`inactive`, surface destruction leaving a destroyable inert inhibitor, manager
destruction leaving inhibitors in force, and the framework key path suppressing
an ordinary binding while delivering `wl_keyboard.key` to the client and still
running a `:reserved` binding.  `wayland.test.input` gains
`function-keys-and-the-keypad-can-be-bound`, and `wayland.test.server` gains
`invalid-surface-scale-and-transform-are-refused`.  The targeted
`input input-method server client io keyboard-shortcuts-inhibit` run reports 6
suites, 173 tests, 0 failed, 0 skipped; the full suite reports 55 suites, 1,593
tests, 0 failed, 0 skipped; and `./scripts/purity-check.sh` reports `purity: ok`.
