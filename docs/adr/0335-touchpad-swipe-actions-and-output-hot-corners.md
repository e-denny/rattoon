# D335 — Touchpad swipe actions and output hot corners

**Date:** 2026-12-29
**Status:** accepted; headless and unit checks only, no touchpad or hardware session.
**Slice:** Phase 5.3 of the Umbriel configuration plan
(`cl-compositor-framework/src/compositor.lisp`,
`cl-compositor-framework/src/libinput.lisp`,
`cl-compositor-framework/src/package.lisp`,
`rattoon/src/pointer.lisp`, `rattoon/src/gestures.lisp`,
`rattoon/src/overview.lisp`, `rattoon/src/compositor.lisp`,
`rattoon/src/config.lisp`, `rattoon/src/package.lisp`,
`rattoon/rattoon.asd`, `rattoon/config/init.lisp`,
`tests/unit/config.lisp`, `tests/unit/rattoon.lisp`, `docs/`)

**Context.** The framework decoded libinput's swipe, pinch and hold gestures and
delivered them to the pointer-focused client's `zwp_pointer_gesture_*` objects, but a
compositor had no way to take one for itself: there was no gesture policy seam.
Umbriel lets a configuration map three- and four-finger swipe directions to
`:workspaces`, `:overview`, `:overview-spread` or `:none`, and runs an action when
the pointer rests in an output corner.  Rattoon already had the commands those actions
need -- `switch-workspace` and `overview-toggle` -- and Lisp functions as its key
actions, so both features are a policy layer over existing seams rather than a new
gesture or action subsystem.

**Decision.**

1. **The framework gains a pointer-gesture policy seam.**  `cf:on-pointer-gesture` is a
   generic called by `cf:inject-pointer-gesture` before the seat sends a phase to a
   client; its arguments are the gesture, phase and the decoded fields.  The default
   answers NIL, preserving client delivery for every compositor without a policy.  A
   true answer consumes the phase: no client sees that phase or the rest of the gesture,
   and `inject-pointer-gesture` returns zero resources heard.  Libinput's gesture update
   and end payloads now include the finger count, and `compositor-sink` passes it
   through, so a four-finger swipe is never mistaken for the default three-finger one.
2. **A configured swipe's finger count is claimed from begin through end.**  Rattoon
   stores the normalised `:gestures` table on the touchpad settings: `:three-finger`
   and `:four-finger`, each with `:up`, `:down`, `:left` and `:right` mapped to
   `:workspaces`, `:overview` or `:none`; omitted directions are `:none`, and
   `:overview-spread` is refused by name because rattoon has no spread overview (Phase
   9).  A finger count with at least one non-`none` direction is claimed on `:begin` and
   its updates are accumulated; a finger count whose four directions are all `:none`
   leaves every swipe to the focused application.  Pinch, hold, two-finger swipes and a
   locked session always pass to the client.  A claimed swipe decides its direction
   from the dominant axis once accumulated travel passes 16 surface units, and runs its
   action once on a non-cancelled `:end`; a short or cancelled swipe is consumed and
   runs nothing, and a claimed `:none` direction consumes the swipe without acting.
3. **Swipe actions reuse the existing commands.**  `:workspaces` calls
   `switch-workspace` on the focused region: down/right is next and up/left is previous,
   the same directions as the `ScrollDown`/`ScrollUp` bindings, with its wrapping,
   dynamic-group growth and skip-empty rules.  `:overview` calls `overview-toggle`.
   Rattoon's default gesture table is all `:none`, preserving its previous pass-through
   behaviour, unlike Umbriel's preset three-finger workspace and four-finger overview
   defaults.
4. **`SET-HOT-CORNERS` configures four output corners.**  `:TOP-LEFT`, `:TOP-RIGHT`,
   `:BOTTOM-LEFT` and `:BOTTOM-RIGHT` each take a plist with `:ENABLED` (default NIL),
   `:DELAY-MS` (integer 0 to 10000, default 500) and `:ACTION` (a function, a symbol
   naming one, or a quoted Lisp form compiled to a closure).  An enabled corner without
   an action is refused; a disabled corner keeps its action, as Umbriel validates
   disabled corners too.  The call owns the whole section, an omitted corner is
   disabled, and `BEGIN-CONFIGURATION` clears the corners and any pending timer.
5. **Hot corners are dwell timers armed by pointer motion.**  A corner claims the
   pointer when it is within eight logical pixels of the output's corner point on both
   axes, matching Umbriel's 8-pixel extent.  Entering an enabled corner arms a reactor
   timer for its delay; leaving it cancels the timer and clears the fired latch; staying
   leaves the timer alone; a delay of 0 fires immediately.  A corner fires at most once
   per dwell until the pointer leaves it, and errors from its action are logged rather
   than propagated out of the timer.  The timer callback and a `hot-corner-fired`
   function are separate so tests need not wait on the clock.
6. **Suppression follows the output containing the corner.**  A locked session, an
   active grab, an exclusive-keyboard layer surface (unless the overview is open,
   whose motion path also updates corners) and a real fullscreen focused window on the
   corner's own output suppress the corner.  A fullscreen window on another output or
   a retained fullscreen window that is no longer the shown group's focused window does
   not; a windowed fullscreen keeps an ordinary slot and does not suppress either.

**Consequences.**  A configuration can claim three- and four-finger swipes for
workspace switching and the overview while leaving every other gesture to the
application, and can run a Lisp action from an output corner after a dwell.  The default
claim is nothing, so existing sessions keep delivering gestures to clients and no
corner fires without a call to `SET-HOT-CORNERS`.  Swipes are discrete: rattoon does
not follow the fingers continuously or animate a workspace/overview transition with the
gesture, and `:overview-spread` remains a refused action until a spread overview exists.
No hot edges, no continuous gesture physics and no live hardware touchpad or pointer
corner was exercised.  Hot corner actions are Lisp functions or forms rather than
Umbriel's string action language, which is the ordinary rattoon configuration model
(D11, D141).

**Evidence.**  `wayland.test.config` adds `set-hot-corners-validates-and-normalises`
and the gesture/hot-corner reload cases in
`reload-clears-hot-corners-and-pointer-gestures`.  `wayland.test.rattoon` adds
`swipe-gestures-claim-only-configured-finger-counts`,
`a-none-direction-is-consumed-without-an-action`,
`hot-corners-run-after-a-dwell-and-once-per-visit` and
`a-fullscreen-focused-window-suppresses-hot-corners`.  Targeted suites `libinput config
rattoon` report 6 suites, 589 tests, 0 failed, 0 skipped.  The full suite reports 59 suites, 1855 tests, 0 failed, 0 skipped.
`./scripts/check-loads.sh` loads all six systems and reports `purity: no libwayland or
libwlroots in the image`; `./scripts/purity-check.sh` reports `purity: ok`;
`./scripts/rattoon.sh --check-config` reports `loaded` for both
`rattoon/config/init.lisp` and the user's `~/.config/rattoon/init.lisp`; `git diff
--check` is clean.  No real touchpad or live session was exercised.
