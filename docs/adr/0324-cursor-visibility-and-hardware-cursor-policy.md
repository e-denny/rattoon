# D324 — Cursor visibility and hardware cursor policy

**Date:** 2026-12-29
**Status:** accepted; headless, unit and render checks only, no hardware or VT gate.
**Slice:** Phase 5.4 of the Umbriel configuration plan
(`cl-compositor-framework/src/compositor.lisp`,
`cl-compositor-framework/src/idle.lisp`,
`cl-compositor-framework/src/touch.lisp`,
`cl-compositor-framework/src/vt.lisp`,
`cl-compositor-framework/src/package.lisp`,
`rattoon/src/config.lisp`, `rattoon/src/cursor.lisp`,
`rattoon/config/init.lisp`, `tests/unit/config.lisp`, `tests/unit/idle.lisp`,
`tests/unit/scene.lisp`, `tests/unit/rattoon.lisp`, `docs/`)

**Context.** Phase 5.4 of the Umbriel configuration plan lists cursor policy keys that
the framework seams already mostly support: `hardware_cursor`, `hide_when_typing`,
`hide_timeout_ms` and `hide_on_touch`, alongside `follows_focus` and `warp_on_open`.
Rattoon had only `:size` and `:theme` on `SET-CURSOR`; the framework had cursor
visibility already governed by named reasons for blank and lock
(`compositor-cursor-hidden-by`) but no policy that hid the pointer on input, and a
hardware cursor plane was always used when the backend offered one.  A session can
reasonably want the pointer painted in the scene (a capture or a compositor whose
plane misbehaves), hidden while typing or after a touch, or hidden after resting
without blanking the screen.

**Decision.**

1. **`SET-CURSOR` owns the whole cursor section.**
   `SET-CURSOR` accepts `:size`, `:theme`, `:hardware-cursor` (default true),
   `:hide-when-typing` (default NIL), `:hide-on-touch` (default NIL) and
   `:hide-timeout` (seconds, default NIL).  An omitted key resets to its default
   because a configuration describes the cursor section rather than patching it;
   `BEGIN-CONFIGURATION` calls `cf:set-cursor-policy` with the defaults before a
   reload runs.  Unknown keys and a negative timeout are refused by name, and the
   setter returns the canonical plist now in force.
2. **The framework owns the mechanism and the named hide reasons.**
   `CF:SET-CURSOR-POLICY` stores `hardware-cursor-p`,
   `cursor-hide-when-typing-p`, `cursor-hide-on-touch-p` and `cursor-hide-timeout`
   on the compositor.  The pointer remains hidden for a list of reasons in
   `compositor-cursor-hidden-by`: `:blank` and `:lock` as before, now joined by
   `:typing`, `:touch` and `:timeout`.  The pointer returns only when the last
   reason ends, and the saved restore value (for a nested session whose parent draws
   the pointer) is still taken from the state before the first hide.
   `HIDE-CURSOR` and `SHOW-CURSOR` request a frame when visibility actually changes,
   so a key that hides the pointer repaints it away and pointer motion shows it
   again.  A reason that is not hiding the pointer changes nothing, keeping every
   pointer motion free of needless frame requests.
3. **Input hooks name the new reasons.**  A key press hides the pointer for
   `:typing` when the policy asks, and touch input hides it for `:touch`; both skip a
   locked session because the lock client owns the pointer and a policy hide recorded
   under the lock would outlive the unlock.  Pointer motion, button, scroll and
   gesture clear `:typing` and `:touch`.  Any input clears `:timeout` through
   `NOTE-INPUT-ACTIVITY`, which already restarts the idle clock; a key press that
   wakes a screen therefore shows the pointer and then hides it again for `:typing`
   in the same event, and typing never flashes the pointer.  An inhibitor keeps the
   session awake and does not start the cursor timeout.
4. **`:hide-timeout` is a third idle-clock delay in seconds.**  The idle clock owns
   the last-input timestamp and the one-second reactor tick; `idle-policy-p` now
   includes a cursor hide timeout, so a timeout alone starts the timer and a
   timeout cleared when no blank or lock delay remains stops it and clears the clock.
   Installing a cursor timeout while an idle policy is already running keeps the
   existing clock rather than extending it.  `IDLE-TICK` hides the pointer for
   `:timeout` once elapsed reaches the delay, without blanking the screen or asking
   for a lock.  Rattoon names the key `:hide-timeout` in seconds to match its other
   delays; Umbriel's `hide_timeout_ms` is the same policy with a different unit and
   name, and the one-second tick is the floor on resolution.
5. **Turning the hardware cursor off still asks the backend to hide the plane.**
   `SYNC-HARDWARE-CURSOR` still calls the installed mover, then forces the answer to
   `:scene` when `hardware-cursor-p` is false.  The VT backend's
   `VT-OUTPUT-CURSOR-PLANE-UPDATE` checks the same flag, hides the cursor plane
   (idempotent, so a hidden plane costs no commit) and answers `:scene`, so the
   frame paints the pointer and no stale plane image survives.  The headless scene
   path needs nothing extra: `render-frame` already paints the cursor when
   `sync-hardware-cursor` answers `:scene`.

**Consequences.** A configuration can ask for the scene-painted pointer, hide it
while typing or using touch, or hide it after resting without blanking the screen,
through four keys on the existing `SET-CURSOR` setter rather than a new configuration
object or schema.  Existing configurations with no new keys are unchanged: the
hardware cursor stays enabled, no input hides the pointer, the idle clock never
starts just for a cursor, and the blank and lock paths still restore the pointer as
before.  The cursor timeout shares the idle clock's one-second tick, so a fractional
timeout is quantised to the tick.  `:follows-focus` and `:warp-on-open` remain
unimplemented and need a pointer-warp seam; they are not accepted as no-op keys.
No protocol or capture producer is added.  The VT cursor-plane disable path is
implemented and unit-covered through the hardware-cursor hook, but no live VT or DRM
screen was exercised on this machine.

**Evidence.** `wayland.test.config` adds
`a-cursor-section-sets-the-visibility-policy-and-resets-on-reload` and
`set-cursor-refuses-unknown-options-and-negative-timeouts`.  `wayland.test.idle` adds
`a-cursor-hide-timeout-hides-and-input-shows-it` and
`typing-and-touch-hides-clear-on-pointer-input`.  `wayland.test.scene` adds
`the-hardware-cursor-can-be-turned-off` (a mover that answers `:plane` is still asked,
the scene paints the arrow with the policy off, and the plane draws it again when the
policy is back on).  `wayland.test.rattoon` adds
`the-cursor-visibility-policy-is-configured` through the configuration loader.
Targeted `config idle scene rattoon` reports 5 suites, 560 tests, 0 failed, 0 skipped;
`session-lock touch input compositor` reports 7 suites, 117 tests, 0 failed, 0
skipped; the full suite reports 59 suites, 1807 tests, 0 failed, 0 skipped.
`./scripts/check-loads.sh` loads all six systems and reports
`purity: no libwayland or libwlroots in the image`; `./scripts/purity-check.sh`
reports `purity: ok`; `./scripts/rattoon.sh --check-config` reports `loaded` for both
`rattoon/config/init.lisp` and the user's `~/.config/rattoon/init.lisp`;
`git diff --check` is clean.  No live VT/DRM/nested/hardware session was run.
