# D357 — Session policy toggles for activation and dialogs, and the palette blank colour

**Date:** 2027-01-02
**Status:** accepted; unit and configuration tests only, no hardware, VT, GPU or
real-client gate needed (no renderer or backend presentation path changed; the blank
pixel path only reads the colour the framework already clears to).
**Slice:** Umbriel configuration Phase 8.2 (`cl-compositor-framework/src/compositor.lisp`,
`rattoon/src/compositor.lisp`, `rattoon/src/config.lisp`, `rattoon/src/decoration.lisp`,
`rattoon/src/lock.lisp`, `rattoon/src/package.lisp`, `rattoon/config/init.lisp`,
`~/.config/rattoon/init.lisp`, `tests/unit/config.lisp`, `tests/unit/rattoon.lisp`,
`docs/`).

**Context.**  Phase 8.2 in `docs/umbriel-config-plan.md` asks for Umbriel's
`general.focus_on_activate` and `general.attach_modal_dialogs` policy toggles in the
session/general settings, and optionally a lock/blank colour taken from the shared
palette.  Rattoon already had per-window `:focus-on-activate` (D327) and
`:attach-to-parent` (D319, D321) rule keys, and the framework already held a separate
blank clear colour with an initarg reader, but `SET-SESSION` owned only
`:nvidia-sync-workaround` (D355), a parented toplevel attached only when a rule said so,
and a blank always cleared to hardcoded black.

**Decision.**

1. **`SET-SESSION` owns the activation and dialog defaults.**  New compositor slots
   `compositor-focus-on-activate` (default T) and `compositor-attach-modal-dialogs`
   (default NIL) are reset by `BEGIN-CONFIGURATION`.  `(set-session :focus-on-activate
   t/nil :attach-modal-dialogs t/nil)` stores booleans, refuses non-booleans and unknown
   keys, leaves previous state untouched on refusal, and resets an omitted key within
   the call; an empty reload restores both defaults.  The defaults preserve rattoon's
   previous behaviour, so no existing configuration changes.
2. **A window rule's explicit key still wins.**  `CF:WINDOW-SURFACE-FOCUS-ON-ACTIVATE-P`
   resolves a rule's explicit `:focus-on-activate` first and otherwise uses the session
   default for a toplevel; a non-toplevel keeps true.  `WINDOW-ATTACHES-TO-PARENT-P`
   resolves a rule's explicit `:attach-to-parent` first and otherwise uses the session's
   `:attach-modal-dialogs` for a parented toplevel; a rule's explicit NIL therefore opts
   out when the session default is true, and a window with no parent never attaches.
   Opening placement (`PREVIEW-RULE-DESTINATION`, `RULE-DESTINATION`) and later parent
   moves (`ATTACHED-CHILD-WINDOWS`) all consult the same helper.
3. **Parented toplevels are the dialog signal.**  Rattoon does not implement
   `xdg-dialog-v1`, so a toplevel with an xdg-shell parent is what counts as a dialog;
   the session toggle attaches those to their parent's workspace and makes them follow
   later workspace/output moves.  Floating, shading and the rule's own placement keys
   stay independent, matching the existing `:attach-to-parent` seam.
4. **A blank clears to the palette unless an explicit colour is named.**
   `SET-IDLE-POLICY :BLANK-COLOUR` accepts a colour string or premultiplied integer
   (NIL returns to the palette) and validates malformed colours naming the option;
   otherwise the blank background follows the shared palette's `:BACKGROUND`, so
   `SET-COLORS :background` changes a blank and a reload that omits the idle colour
   restores the default palette background.  The framework's `compositor-blank-background`
   gained a writer so rattoon's `sync-blank-background` can keep it in step; the separate
   session-lock background stays black for the lock client's clear.

**Consequences.**  A configuration can refuse application activation requests globally
while still allowing a rule's exception, make parented dialogs attach to their parent by
default (with rule-level opt-outs and opt-ins), and choose a blank colour or let it
follow the palette.  Existing behaviour with no new keys is unchanged: activation focuses,
dialogs attach only by rule, and rattoon's blank follows the palette's default
`#141419` rather than hardcoded black.  Known limits: rattoon still cannot distinguish an
xdg-dialog modal hint from any other parented toplevel, the rule key still does not
imply floating, and the session-lock clear colour remains black.  Phase 8.3 (logind
events and security-context grant rules) and Phase 8.4 (animation extras) remain
unchecked.

**Evidence.**  `wayland.test.rattoon` adds
`session-focus-on-activate-and-attach-modal-dialogs-policy` (the session default refuses
activation while a rule's explicit true allows it; a parented toplevel opens in its
parent's workspace and follows a parent move under the session toggle; a rule's explicit
nil opts out; an explicit rule attaches when the session toggle is off).
`wayland.test.config` extends `set-session-and-xwayland-capabilities-validate-and-reset`
(records both new keys, restores both defaults on reload, refuses non-boolean values
naming each key) and adds `idle-blank-colour-follows-palette-or-explicit-colour` (palette
background, explicit override, NIL returning to the palette, reload default, malformed
colour refusal).  Targeted `./scripts/run-tests.sh config rattoon`: **2 suites, 563
tests, 0 failed, 0 skipped — PASSED**.  Full suite: **62 suites, 1980 tests, 0 failed,
0 skipped — PASSED**.  `./scripts/check-loads.sh` loads all six systems and reports
`purity: no libwayland or libwlroots in the image`; `./scripts/purity-check.sh` reports
`purity: ok`; `--check-config` on both the shipped `rattoon/config/init.lisp` and the
user `~/.config/rattoon/init.lisp` reports `loaded`.  `git diff --check` is clean.  No
hardware, VT, GPU or real-client gate was run.
