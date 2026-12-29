# D330 — Window-rule `:windowed-fullscreen` keeps a client request in its slot

**Date:** 2026-12-29
**Status:** accepted; headless and unit checks only, no hardware or VT gate.
**Slice:** Phase 4.4 of the Umbriel configuration plan
(`cl-compositor-framework/src/compositor.lisp`,
`cl-compositor-framework/src/package.lisp`, `rattoon/src/config-support.lisp`,
`rattoon/src/decoration.lisp`, `rattoon/src/compositor.lisp`,
`rattoon/config/init.lisp`, `tests/unit/config.lisp`,
`tests/unit/rattoon.lisp`, `docs/`)

**Context.** Phase 4.4 gave the framework and rattoon behavior keys for captures,
shortcuts inhibition, pointer confinement, activation, tearing and VRR.  The next
key from Umbriel's behaviour table is `windowed_fullscreen`: an application's
fullscreen request (including one made while opening) receives fullscreen state
while the window keeps its ordinary size, position, borders and place in the
layout, so panels and neighbouring windows stay visible.  Rattoon's fullscreen
semantics were the protocol state alone: `client-fullscreen-p` and
`frame-fullscreen-p` read `xdg_toplevel.fullscreen-p`, so telling the client it is
fullscreen while keeping the slot needed a recorded mode the compositor's policy
can distinguish from real fullscreen.

**Decision.**

1. **`:windowed-fullscreen` is a top-level window-rule boolean.**  It joins
   `+window-rule-placement-keys+` and the boolean normalization of
   `ADD-WINDOW-RULE`; `t` and an explicit `nil` are stored as booleans and an
   omitted key preserves ordinary fullscreen request handling (D319, D323, D330).
2. **The framework gains a request-time policy generic.**  `cf:window-surface-windowed-fullscreen-p`
   is asked by `srv:toplevel-fullscreen-requested` when a client asks for
   fullscreen: true enters windowed fullscreen, the default NIL leaves the ordinary
   real-fullscreen path.  Rattoon resolves the first matching rule live through
   `MATCHING-RULE` for the toplevel surface, so a selector change, rule edit or
   configuration reload affects the next request, not an active mode.
3. **The active mode is recorded on the surface.**  `cf:surface-windowed-fullscreen-p`
   records that the current fullscreen state is windowed.  Entering it configures
   the client fullscreen at its current configure size
   (`SRV:TOPLEVEL-WANTED-SIZE`) without moving its scene node; the state array
   carries `fullscreen`, and the frame chrome and layout stay ordinary.  A repeated
   application request while already windowed stays windowed; an already active
   real fullscreen stays real.  `SRV:TOPLEVEL-FULLSCREEN-ENDED` clears the recorded
   mode, and `cf:enter-toplevel-fullscreen` is the shared real-fullscreen helper
   for the ordinary path and for rattoon's placement `:fullscreen t` (which
   therefore still selects real fullscreen even when the same rule asks for
   windowed fullscreen).  An active mode survives a rule reload.
4. **Rattoon's policy fullscreen predicate means real fullscreen.**
   `client-fullscreen-p` now excludes a surface whose fullscreen state is
   windowed, so all layout, decoration, smart-hide, :is-fullscreen selector,
   fullscreen-arrival and VRR `:fullscreen` decisions treat a windowed window as an
   ordinary window in its slot.  The client still sees the protocol fullscreen
   state, so it draws its content fullscreen inside that slot.
5. **No manual windowed-fullscreen action is added here.**  Umbriel also exposes a
   manual `window-toggle-windowed-fullscreen` action; rattoon has no fullscreen
   toggle action at all, and the placement `:fullscreen` key remains the way a
   rule selects real fullscreen.  Existing fullscreen restrictions for attached
   modal dialogs and scratchpad placement are unchanged; no new restriction is
   invented by this slice.

**Consequences.**  A configuration can mark a browser or video app
`:windowed-fullscreen t` so its fullscreen button keeps the window in its tile or
floating frame while the client receives fullscreen state and draws fullscreen
content, leaving the bar and neighbours in place.  The compositor's placement
`:fullscreen t`, an already active real fullscreen and a manual real-fullscreen
path keep real fullscreen, and leaving fullscreen from the client clears the mode.
The rule resolves at request time and is reversible by reload for future requests.
The remaining Phase 4.4 key `:hdr` is refused until rattoon has an HDR output
policy/colour subsystem; the shader-effect keys and layer-rule `:corner-radius`
remain deferred to the effects subsystem.

**Evidence.**  `wayland.test.config` adds
`window-rule-windowed-fullscreen-validates` (boolean stored, explicit nil kept and
distinguishable from absent).  `wayland.test.rattoon` adds
`window-rule-windowed-fullscreen-keeps-the-window-in-its-slot` (a client request
receives fullscreen state at its ordinary size, the frame keeps its slot
rectangle, neighbours stay visible and no fullscreen frame is shown; a reload
dropping the rule leaves the active mode alone; the client's `unset_fullscreen`
clears it; the next request with the rule dropped goes real fullscreen; a
placement `:fullscreen t` plus `:windowed-fullscreen t` opens real fullscreen,
and a repeated request keeps an already real-fullscreen window real).
Targeted suites `config rattoon` report 2 suites, 497 tests, 0 failed, 0 skipped;
the full suite reports 59 suites, 1833 tests, 0 failed, 0 skipped.
`./scripts/check-loads.sh` loads all six systems and reports `purity: no
libwayland or libwlroots in the image`; `./scripts/purity-check.sh` reports
`purity: ok`; `./scripts/rattoon.sh --check-config` reports `loaded` for both
`rattoon/config/init.lisp` and the user's `~/.config/rattoon/init.lisp`;
`git diff --check` is clean.  No live VT/DRM/nested/hardware session was run.
