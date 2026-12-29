# D325 — Window-rule `:allow-shortcuts-inhibit` configures inhibitor honouring

**Date:** 2026-12-29
**Status:** accepted; headless and unit checks only, no hardware or VT gate.
**Slice:** Phase 4.4 of the Umbriel configuration plan
(`cl-compositor-framework/src/compositor.lisp`,
`cl-compositor-framework/src/package.lisp`,
`rattoon/src/config-support.lisp`, `rattoon/src/compositor.lisp`,
`rattoon/config/init.lisp`, `tests/unit/config.lisp`,
`tests/unit/keyboard-shortcuts-inhibit.lisp`, `tests/unit/rattoon.lisp`,
`docs/`)

**Context.** D323 gave window rules `:block-capture` and left the other Phase 4.4
behaviour keys for later slices.  `:allow-shortcuts-inhibit` already had its
underlying protocol and policy seam: `cl-wayland-server` implements
`zwp_keyboard_shortcuts_inhibit_manager_v1` (D280), the framework asks
`cf:keyboard-shortcuts-inhibited-p` in `handle-key`, and rattoon's key path already
routes keys to an inhibited client while still running `:reserved` bindings.  What
was missing was a window-rule flag deciding whether a window's inhibitor is honoured
at all — a fullscreen game or remote-desktop viewer can ask for its keys, while a
rule can refuse that for a window that should not swallow the session's shortcuts.

**Decision.**

1. **`:allow-shortcuts-inhibit` is a top-level window-rule key.**  `ADD-WINDOW-RULE`
   accepts a boolean `:allow-shortcuts-inhibit` in the same vocabulary as
   `:block-capture`; it joins `+window-rule-placement-keys+` so it is not treated as a
   layout option, and an explicit `NIL` is kept and distinguishable from an absent key.
   The rule resolves live through `MATCHING-RULE`, so focus-dependent selectors and a
   configuration reload change the next key press's answer without touching the
   client's inhibitor object (D319, D320, D323).
2. **The framework gains a window inhibitor policy generic.**  `cf:window-surface-allow-shortcuts-inhibit-p`
   takes the compositor and the focused surface and defaults to T, preserving
   the ordinary protocol behaviour.  Rattoon's method asks `MATCHING-RULE` for the
   rule's `:allow-shortcuts-inhibit` value; a window with no matching rule, a rule
   that omits the key, or a non-toplevel surface (a layer surface or popup) keeps the
   default T.  `KEYBOARD-SHORTCUTS-INHIBITED-P` checks that policy together with the
   server's mapped/active inhibitor state, so a refused window's keys take the
   ordinary binding path.
3. **Refusing an inhibitor does not destroy or deactivate it.**  The client's
   inhibitor stays alive and the server sends no `inactive` event; its inhibitor
   continues to exist as protocol state and becomes honoured again if the rule
   changes back to T or a reload drops the rule.  This is the same mechanism that
   already lets the framework keep `:reserved` bindings running while an inhibitor is
   active; no new protocol surface or producer is introduced.
4. **Defaults preserve rattoon's previous behaviour.**  Without the key every
   window's inhibitor is honoured exactly as before (including the existing reserved
   VT chord), and a configuration reload resets the rules as it already does.

**Consequences.** A configuration can decide per window — by app id, title, live
focus or any other rule selector — whether that window may suppress rattoon's
keybindings with a keyboard-shortcuts inhibitor, for example allowing a game or
viewer and denying a browser or shell whose capture UI should not swallow the
prefix.  Existing configurations with no `:allow-shortcuts-inhibit` key are
unchanged.  The remaining Phase 4.4 behaviour keys (`:confine-pointer`,
`:background-render`, `:focus-on-activate`, `:windowed-fullscreen`,
`:touchpad-scroll-factor`, `:vrr`, `:tearing` and `:hdr`) remain unimplemented;
the shader-effect keys and layer-rule `:corner-radius` remain deferred to the effects
subsystem.  Known limit: the policy is consulted at key dispatch; a client is not
informed when its live inhibitor stops being honoured, because the protocol's
`inactive` event is reserved for the compositor deliberately deactivating an
inhibitor, not for a policy rule temporarily refusing it.

**Evidence.** `wayland.test.config` adds
`window-rule-allow-shortcuts-inhibit-validates` (explicit `nil` kept and
distinguishable from absent, `t` stored as a boolean).  `wayland.test.rattoon` adds
`window-rule-allow-shortcuts-inhibit-controls-inhibitor-policy` (a matching rule
denies the generic, an unmatched window keeps T, a later rule allows it again, and a
reload without the rule restores the default).  `wayland.test.keyboard-shortcuts-inhibit`
adds `a-window-policy-can-refuse-keyboard-shortcut-inhibition` (a compositor subclass
whose policy generic returns `nil` still shows the server's active inhibitor, but
`cf:keyboard-shortcuts-inhibited-p` is false and an ordinary binding consumes the key
without the client receiving `wl_keyboard.key`).  Targeted
`config keyboard-shortcuts-inhibit rattoon` reports 3 suites, 490 tests, 0 failed,
0 skipped; the full suite reports 59 suites, 1810 tests, 0 failed, 0 skipped.
`./scripts/check-loads.sh` loads all six systems and reports
`purity: no libwayland or libwlroots in the image`; `./scripts/purity-check.sh`
reports `purity: ok`; `./scripts/rattoon.sh --check-config` reports `loaded` for both
`rattoon/config/init.lisp` and the user's `~/.config/rattoon/init.lisp`;
`git diff --check` is clean.  No live VT/DRM/nested/hardware session was run; the
policy was not exercised against a real client session beyond the raw-connection
fixture.
