# D326 — Window-rule `:confine-pointer` confines the focused window's pointer

**Date:** 2026-12-29
**Status:** accepted; headless and unit checks only, no hardware or VT gate.
**Slice:** Phase 4.4 of the Umbriel configuration plan
(`cl-compositor-framework/src/compositor.lisp`,
`cl-compositor-framework/src/package.lisp`, `rattoon/src/config-support.lisp`,
`rattoon/src/compositor.lisp`, `rattoon/config/init.lisp`,
`tests/unit/config.lisp`, `tests/unit/pointer-constraints.lisp`,
`tests/unit/rattoon.lisp`, `docs/`)

**Context.** D323 and D325 gave window rules their first two Phase 4.4 behaviour
keys, `:block-capture` and `:allow-shortcuts-inhibit`.  The next remaining key,
`:confine-pointer`, already had a pointer path to build on: the server owns
`zwp_pointer_constraints_v1` (D266) and the framework's `cf:inject-pointer-motion`
clamps a client-confined pointer into its region and freezes the cursor under a
client lock.  What was missing was the compositor's own per-window policy — keep
the pointer inside a window's frame while that window has the keyboard, so a game
or remote desktop whose menus release the pointer does not lose it to a
neighbouring window.

**Decision.**

1. **`:confine-pointer` is a top-level window-rule key.**  `ADD-WINDOW-RULE`
   accepts a boolean `:confine-pointer` in the same vocabulary as
   `:block-capture` and `:allow-shortcuts-inhibit`; it joins
   `+window-rule-placement-keys+` so it is not treated as a layout option, and
   both `t` and an explicit `nil` are stored as booleans.  The rule is resolved
   live through `MATCHING-RULE`, so focus-dependent selectors and a configuration
   reload change the next pointer motion (D319, D320, D323, D325).
2. **The framework gains a confinement-rectangle policy generic.**
   `cf:window-surface-confinement-rect` takes the compositor and the
   keyboard-focused window surface and returns an output-space rectangle
   `(x y width height)`, or NIL for no policy confinement.  Its default method
   answers the surface's scene rectangle, which is the correct answer for a
   compositor that draws no frame; rattoon's method answers the frame's outer
   rectangle from the decoration's recorded frame rect, falling back to the
   client rectangle before the frame is drawn.  Rattoon's method resolves the
   first matching rule and returns NIL unless the rule sets `:confine-pointer t`;
   it also suspends confinement while the overview is open so the pointer can
   pick a tile.  A non-toplevel surface (a layer surface, popup or bare surface)
   is not confined by the policy.
3. **Confinement only clamps motion that starts inside the window.**  The
   framework calls the generic for the seat's keyboard focus during
   `cf:inject-pointer-motion`; when the returned rectangle contains the pointer's
   existing position, the requested output-space position is clamped to the
   rectangle's last covered row and column.  A pointer that starts outside the
   window is not pulled in; once it moves inside, the next motion is confined.
   Clamping happens after any active client confine constraint, so the client's
   own region still restricts motion inside its surface.
4. **Locks, grabs, the overview and the lock screen take precedence.**  A client
   pointer lock runs in the framework's existing lock branch, which freezes the
   cursor and reports relative motion; destroying the lock lets policy
   confinement resume on the next motion.  A compositor move or resize grab is
   handled by the grab branch and is never clamped by the window policy.  A
   locked session is skipped in the framework, and the overview is suspended by
   rattoon's method.
5. **Defaults preserve rattoon's previous behaviour.**  A window with no
   matching rule, a rule that omits `:confine-pointer` or sets it `nil`, and a
   configuration without the key are unconfined exactly as before.  A reload
   clears the rules as it already does.

**Consequences.**  A configuration can keep the pointer inside a game, remote
desktop or other window by matching its app id, title, content type or live
state, without the client having to use pointer constraints itself and without
the window needing to be fullscreen.  The pointer can still reach the frame's
title bar and buttons, and keyboard focus changes release the confinement at
once.  The remaining Phase 4.4 behaviour keys (`:background-render`,
`:focus-on-activate`, `:windowed-fullscreen`, `:touchpad-scroll-factor`, `:vrr`,
`:tearing` and `:hdr`) remain unimplemented; the shader-effect keys and
layer-rule `:corner-radius` remain deferred to the effects subsystem.  Known
limits: the policy applies to a toplevel's own keyboard focus, so a popup holding
keyboard focus (an open menu) is not itself confined; the rule has no effect on
touch or tablet input; and the confinement rectangle is the frame's last painted
rectangle, so a layout or decoration change takes effect once the frame has been
synced.

**Evidence.**  `wayland.test.config` adds
`window-rule-confine-pointer-validates` (`t` stored as a boolean and an explicit
`nil` kept and distinguishable from absent).  `wayland.test.rattoon` adds
`window-rule-confine-pointer-confines-the-focused-frame` (the rule returns the
frame's outer rectangle, a window without the key returns NIL, the overview
suspends it, and a reload without the rule restores the default).
`wayland.test.pointer-constraints` adds three framework tests:
`a-window-policy-confines-the-pointer-while-focused-and-inside` (a policy
subclass with a fixed rectangle stops the cursor at its last covered column and
row), `pointer-confinement-needs-the-pointer-to-start-inside` (a pointer outside
is not pulled in; after entering, a later move is clamped), and
`a-locked-pointer-suspends-window-confinement-until-destroyed` (a client lock
still freezes the cursor, and confinement clamps again once the lock is
destroyed).  Targeted `config pointer-constraints rattoon` reports 3 suites, 519
tests, 0 failed, 0 skipped; the full suite reports 59 suites, 1815 tests, 0
failed, 0 skipped.  `./scripts/check-loads.sh` loads all six systems and reports
`purity: no libwayland or libwlroots in the image`;
`./scripts/purity-check.sh` reports `purity: ok`; `./scripts/rattoon.sh
--check-config` reports `loaded` for both `rattoon/config/init.lisp` and the
user's `~/.config/rattoon/init.lisp`; `git diff --check` is clean.  No live
VT/DRM/nested/hardware session was run; the policy was not exercised against a
real window client beyond the raw-connection and faked-toplevel fixtures.
