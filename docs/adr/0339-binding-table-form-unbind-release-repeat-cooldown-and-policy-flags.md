# D339 — Key binding table form: `:unbind`, `:release`, `:repeat`, `:cooldown-ms` and lock/inhibit flags

**Date:** 2026-12-30
**Status:** accepted; unit, config, framework, protocol-suite and headless session tests only, no hardware or VT gate, no GPU gate needed (no renderer change).
**Slice:** Phase 6.1 binding table form and its Phase 6.3 policy integration in the Umbriel
configuration plan (`cl-compositor-framework/src/keybindings.lisp`,
`cl-compositor-framework/src/compositor.lisp`,
`cl-compositor-framework/src/package.lisp`, `rattoon/src/config.lisp`,
`rattoon/src/compositor.lisp`, `rattoon/src/pointer.lisp`,
`rattoon/config/init.lisp`, `tests/unit/config.lisp`, `tests/unit/scene.lisp`,
`tests/unit/keyboard-shortcuts-inhibit.lisp`, `tests/unit/session-lock.lisp`,
`docs/`)

**Context.** Rattoon's `DEFINE-KEY` bound one key and modifier mask to a single press
action: a Consumed press never reached the client, its release was swallowed, and the
action ran once per physical press.  A focused client holding a keyboard-shortcuts
inhibitor suppressed every binding except a framework `:reserved` binding such as the
console VT chord, and a locked session sent every key to the lock client.  Phase 6.1 of
the Umbriel plan asks for the binding table's per-entry shape: an explicit unbind, an
optional release action paired with the press, a repeat flag, a per-entry cooldown and the
two policy flags that let a binding run while locked or while shortcuts are inhibited.
The framework had no release action storage, no repeat source for bindings, no per-binding
clock and no way for one configured binding to opt into the reserved/lock escape hatches.
The Phase 0 `Mod` alias question was settled in the same session as "no alias, keep chords
explicit", so the table form keeps rattoon's explicit modifier spelling.

**Decision.**

1. **`DEFINE-KEY` keeps its plain body form and adds a table-form plist.** A form whose
   first body element is a keyword is a plist of `:action`, `:release`, `:repeat`,
   `:cooldown-ms`, `:allow-when-locked` and `:allow-when-inhibited`, or `:unbind` on its
   own.  `:action` and `:release` each take one Lisp form, wrapped in a lambda by the
   macro so it evaluates in `RATTOON-USER` at press or release time (use `progn` for
   several forms); the boolean flags and cooldown evaluate at load time like any other
   setter argument.  At least one of `:action` and `:release` is required; the action is
   optional for a release-only binding.  A non-negative integer cooldown is required;
   unknown, duplicate, odd-length or combined-`:unbind` options are refused while the
   configuration loads and become a `CONFIG-ERROR` with the offending option in the
   message.  A plain body is unchanged: it is still the press action.
2. **A binding has an optional release action paired with its press.** `add-keybinding`
   takes `:release`; the internal `keybinding` stores a release function, repeat flag,
   cooldown in milliseconds, `allow-when-locked` and `allow-when-inhibited` flags, and
   separate press/release last-fired times.  On a matched press the key path records the
   key in `compositor-consumed-keys`, remembers the binding in
   `compositor-armed-releases`, runs its press action and starts repeat when asked.  On
   the matching release the stored binding's release action runs if it is allowed in the
   state at release time, and the release is consumed either way because the client never
   saw the press.  Remembering the binding, rather than looking the chord up again, keeps
   an armed release across a configuration reload that replaces the binding; an explicit
   `:unbind` calls `forget-key-release`, which drops both the armed release and any active
   repeat for that key.  Release actions are just Lisp closures, so they have no
   confirmation-dialog exception of Umbriel's action language.
3. **`:repeat t` drives the framework's own binding repeat timer.** The press action runs
   once immediately and, when the binding has a press action and `:repeat t`, a reactor
   timer re-runs it after the seat's repeat delay and then at its repeat rate (the same
   repeat-info values `SET-KEYBOARD` sends to clients).  One key repeats at a time: a new
   non-modifier key press or the repeating key's release cancels the timer, and the key
   path still forwards the releases of unconsumed keys.  Repeats are suppressed while the
   session is locked or shortcuts are inhibited unless the binding is allowed in that
   state, and stop for good on release.  Omitting `:repeat` means NIL, preserving
   rattoon's existing one-action-per-press behaviour and deliberately differing from
   Umbriel's default of repeating press bindings; a release action never repeats.
4. **`:cooldown-ms` is a per-binding, per-phase clock.** `fire-keybinding-press` and
   `fire-keybinding-release` suppress the action when the monotonic time is inside the
   cooldown from that phase's last fired time, while the key path still consumes the
   chord (and the switch and lock policy still apply).  Press and release cooldowns are
   independent because they have separate last-fired slots.  The framework accepts a
   monotonic `:time` on `handle-key` and `inject-key` (defaulting to the current clock) so
   tests can advance time without sleeping; `dispatch-keybinding` takes `:time` too.
   Rattoon's scroll-binding path routes its action through `fire-keybinding-press`, so a
   `ScrollUp`/`ScrollDown` binding honours its own cooldown on top of the session's
   existing 150 ms one-gesture cooldown.
5. **The policy flags extend the existing key path without changing its order.** A
   binding with `:allow-when-locked t` is found in the locked branch before the lock
   client short-circuit and consumes its press and release (with its release action
   subject to the same lock policy); ordinary bindings still go to the lock client, and
   the switcher and grabs stay suppressed behind a lock.  While a focused client inhibits
   shortcuts, `binding-for` with `:reserved-only t` now matches either a framework
   `:reserved` binding or a binding with `:allow-when-inhibited t`; an ordinary binding
   still passes the key to the client.  A release armed before a lock or inhibitor starts
   runs only if the stored binding is allowed in the state when the key comes up, but the
   release remains consumed.  `binding-allowed-p` is the shared predicate.
6. **`:unbind` removes both phases and inherited bindings come back on reload.** In a
   configuration, `(define-key SPEC :unbind)` parses the spec and removes the table entry
   without consuming future keys.  A binding the file itself defined is only removed from
   `compositor-config-bindings`; an inherited (built-in or runtime) binding removed by the
   unbind is recorded on `compositor-config-unbound-bindings`, and `begin-configuration`
   restores those entries (with all their fields) before the next file runs.  The recorded
   binding is only restored once per unbound chord, so a reload that omits the unbind
   returns to the pre-unbind state while a file that still unbinds keeps it gone.  An
   unbind also forgets an armed release or held repeat for the chord, including one from
   a binding the previous load installed.

**Consequences.** A configuration can now express push-to-talk press/release pairs, a
held binding that repeats at the keyboard's configured repeat rate, a cooldown that
consumes fast input without re-running the action, and bindings that stay usable while
locked or while a client inhibits shortcuts; it can also remove an inherited chord and
get it back when the file stops asking for that unbind.  Existing plain `DEFINE-KEY`
forms and framework callers keep their one-press behaviour and exact-modifier matching.
The deliberate differences from Umbriel are: `:repeat` defaults to NIL rather than true;
there is still no submap syntax (`submap[name],Chord`, `submap <name>`, `submap reset`),
no mouse-button or modifier-only chord parsing, and no layout-aware ASCII fallback —
those are the remaining Phase 6.2 slice; config actions are Lisp forms rather than action
strings; scroll bindings keep the session's 150 ms gesture cooldown on top of `:cooldown-ms`;
and a binding armed before an unrelated reload stays armed until its key is released or
explicitly unbound.  `:allow-when-locked` intentionally means one binding bypasses the
lock short-circuit; it does not make the switcher, grabs or ordinary bindings run behind a
lock.  No hardware, split-keyboard, VT, nested or real-client keyboard session was
exercised; the repeat timer was exercised by calling its tick directly rather than waiting
on a wall-clock reactor loop.

**Evidence.** `wayland.test.config` adds `define-key-table-form-stores-its-options`,
`define-key-table-form-runs-press-then-release-and-swallows-both`,
`a-scroll-binding-cooldown-suppresses-its-action-while-consuming`,
`define-key-unbind-forgets-an-armed-release-action`,
`define-key-unbind-removes-the-binding-and-a-reload-restores-it`,
`define-key-unbind-removes-a-binding-from-the-same-file` and
`define-key-table-form-refuses-invalid-options`.  `wayland.test.scene` adds
`a-release-binding-runs-on-release-and-consumes-both`,
`a-release-only-binding-consumes-the-press-and-runs-on-release`,
`a-cooldown-suppresses-an-action-while-consuming-the-input` and
`a-repeating-binding-runs-until-its-key-is-released`.
`wayland.test.keyboard-shortcuts-inhibit` adds
`a-binding-that-allows-it-still-runs-while-shortcuts-are-inhibited`, and
`wayland.test.session-lock` adds `a-binding-that-allows-it-runs-while-locked`.  The
targeted `config scene keyboard-shortcuts-inhibit session-lock rattoon` run reports 5
suites, 636 tests, 0 failed, 0 skipped.  The full suite reports 59 suites, 1887 tests, 0
failed, 0 skipped.  `./scripts/check-loads.sh` loads all six systems and reports
`purity: no libwayland or libwlroots in the image`; `./scripts/purity-check.sh` reports
`purity: ok`; `./scripts/rattoon.sh --check-config` reports `loaded` for both
`rattoon/config/init.lisp` and the user's `~/.config/rattoon/init.lisp`; `git diff
--check` is clean.
