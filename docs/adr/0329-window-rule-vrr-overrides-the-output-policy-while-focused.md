# D329 — Window-rule `:vrr` overrides the output's VRR policy while focused

**Date:** 2026-12-29
**Status:** accepted; headless and unit checks only, no hardware or VT gate.
**Slice:** Phase 4.4 of the Umbriel configuration plan
(`rattoon/src/config-support.lisp`, `rattoon/src/compositor.lisp`,
`rattoon/src/config.lisp`, `rattoon/src/init.lisp`, `rattoon/config/init.lisp`,
`tests/unit/config.lisp`, `tests/unit/rattoon.lisp`, `docs/`)

**Context.** D297 gave `CONFIGURE-OUTPUT` the four-way `:vrr` policy and made rattoon
evaluate it on window map/close, workspace switches and fullscreen entry/exit.  Phase
4.4's behaviour keys let a window rule override that policy while the window is in use;
`:tearing` already resolves a focused window's rule in the framework render decision
(D328), but VRR policy is owned by rattoon, so the rule belongs in the existing output
policy evaluation rather than in a new framework seam.  Umbriel's window rule accepts
`disabled`, `always` and `fullscreen`; its `fullscreen` follows the matching window's
own fullscreen state rather than the output's shown groups.

**Decision.**

1. **`:vrr` is a top-level window-rule policy keyword.**  `ADD-WINDOW-RULE` accepts
   `:vrr` with `:disabled`, `:always` or `:fullscreen`, plus the string spellings; it
   joins `+window-rule-placement-keys+` and is normalized to the canonical keyword.
   `:fullscreen-any` is refused because it describes the output's groups rather than a
   window, and an omitted key keeps the output's configured policy (D329).
2. **The focused window's rule overrides its output while it has keyboard focus.**
   `focused-window-rule-vrr` resolves the keyboard-focused surface through its popup or
   subsurface parent chain to the toplevel window, checks that the window's surface
   belongs to the output being evaluated, and reads the first matching rule live through
   `MATCHING-RULE`.  `:always` requests adaptive sync, `:disabled` turns it off, and
   `:fullscreen` enables it only while that window's own toplevel is fullscreen.  A
   focused popup follows the window's rule.  The shared `rule-window-for-surface` helper
   now carries the parent walk for both `:tearing` and `:vrr`.
3. **Evaluation stays in `UPDATE-OUTPUT-VRR-POLICY`.**  The existing policy function is
   split into a per-output helper that both `REFRESH-OUTPUT-VRR-POLICY` and
   `APPLY-OUTPUT-SETTINGS-TO` call.  A configured output computes its `:vrr` policy when
   no rule applies; a focused rule overrides that answer only while it applies.  A
   focused rule on an output whose configuration names no `:vrr` policy captures the
   output's adaptive-sync request before the override in `COMPOSITOR-VRR-RULE-BASES` and
   restores it when the rule stops, so backend or output-management state is not forced
   off.  An output with neither configuration nor rule is untouched.
4. **Focus, fullscreen, workspace and reload refresh the policy.**  The
   `CF:FOCUS-SURFACE` advice now calls `REFRESH-OUTPUT-VRR-POLICY`; the existing advice
   on map, close, fullscreen start/end and workspace switch already does.  Adding a rule
   refreshes immediately, `LOAD-CONFIG` re-evaluates after the file runs, and
   `BEGIN-CONFIGURATION` restores a rule-managed output's captured base before clearing
   the rule list, so a reload that drops the rule leaves the output where it was.  No
   framework state is added; the framework still owns only the adaptive-sync request and
   its backend hook.
5. **The rule resolves live and is reversible.**  A selector change, focus change,
   fullscreen transition, rule edit or configuration reload changes the next evaluation;
   the rule never rewrites another output's policy and does not weaken the output's
   configured answer when focus leaves.

**Consequences.**  A configuration can mark a game `:vrr :always` so its output runs
variable refresh while it is played, veto tearing or VRR for a video window with
`:vrr :disabled`, or follow a window's own fullscreen state with `:vrr :fullscreen`,
even when the output's configured policy says otherwise.  An unconfigured output returns
to its previous adaptive-sync request when the rule stops applying, and a configured
output returns to its `:vrr` policy.  The remaining Phase 4.4 behaviour keys
(`:background-render`, `:windowed-fullscreen`, `:touchpad-scroll-factor` and `:hdr`)
remain unimplemented; the shader-effect keys and layer-rule `:corner-radius` remain
deferred to the effects subsystem.

**Evidence.**  `wayland.test.config` adds `window-rule-vrr-validates` (canonical
keywords, string spelling, omitted key absent, and refusals of `:sometimes`,
`:fullscreen-any` and `NIL` naming `:vrr`).  `wayland.test.rattoon` adds
`window-rule-vrr-overrides-the-output-policy-while-focused` (an unconfigured output's
request is restored when focus leaves, a focused rule overrides configured `:disabled`
and `:always`, an unfocused window leaves the configured policy, and a focused popup
follows its toplevel's rule) and
`window-rule-vrr-fullscreen-follows-the-focused-window` (a non-fullscreen focused
window turns adaptive sync off, another fullscreen window does not satisfy the rule, the
rule follows the focused window into and out of fullscreen, and a window without the key
resumes the configured policy).  Targeted suites `config rattoon` report 2 suites, 489
tests, 0 failed, 0 skipped; the full suite reports 59 suites, 1825 tests, 0 failed, 0
skipped.  `./scripts/check-loads.sh` loads all six systems and reports `purity: no
libwayland or libwlroots in the image`; `./scripts/purity-check.sh` reports `purity:
ok`; `./scripts/rattoon.sh --check-config` reports `loaded` for both
`rattoon/config/init.lisp` and the user's `~/.config/rattoon/init.lisp`;
`git diff --check` is clean.  No live VT/DRM/nested/hardware session was run; VRR policy
was exercised against headless outputs only.
