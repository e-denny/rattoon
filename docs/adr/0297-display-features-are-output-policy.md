# D297 — A file chooses an output's VRR policy, tearing gate and direct-scanout gate

**Date:** 2026-12-22
**Status:** accepted; unit tests only, no hardware needed.
**Slice:** output display features (`rattoon/src/config-support.lisp`,
`rattoon/src/compositor.lisp`, `rattoon/src/config.lisp`, `rattoon/src/init.lisp`,
`cl-compositor-framework/src/compositor.lisp`, `cl-compositor-framework/src/vt.lisp`,
`cl-compositor-framework/src/package.lisp`)

**Context.** `CONFIGURE-OUTPUT` carried a boolean `:adaptive-sync` (D260, D296) but no
way to say when variable refresh should be active, and no configuration gate for tearing
or direct scanout. The framework had the state machine for `wp_tearing_control_v1`, the
per-frame tearing decision (`render-output-frame`) and the VT scanout refusal list
(`vt-direct-scanout-decision`), and the DRM backend already had asynchronous flips and
`VRR_ENABLED`. Umbriel's display-features options name a four-way VRR policy plus
`tearing` and `direct_scanout` booleans; rattoon needed the same policy surface without
adding a second setter or a schema (D11, D14).

**Decision.** Extend `CONFIGURE-OUTPUT` and add two per-output gates to the framework
output, following the Phase 1.2 slice chosen by the user on 2026-12-22.

1. **The framework owns the tearing and direct-scanout gates.** An `output` gains
   `output-tearing-allowed-p` and `output-direct-scanout-allowed-p`, both defaulting to T
   so a compositor that never configures them keeps rattoon's existing behaviour.
   `render-output-frame` sets `output-frame-tearing-p` only when the output allows tearing
   and D260's rule still holds (not blank, at least one drawn surface, every drawn surface
   asked for `:async`). A frame refused by the gate is therefore reported as vsync'd by
   `presentation-vsync-p` as well as presented synchronously. `vt-direct-scanout-decision`
   checks the gate first and answers `(values NIL NIL :disabled DETAIL)` when it is off;
   `vt-output-present-frame` logs that reason once per kind and composites.
2. **`:vrr` names a policy and `:adaptive-sync` stays an alias.** `CONFIGURE-OUTPUT`
   accepts `:vrr` as `:disabled` (the default), `:always`, `:fullscreen` or
   `:fullscreen-any`, and accepts the string/underscore spelling (`"fullscreen_any"`).
   `parse-vrr-policy-value` normalizes the value and an unknown policy is refused with a
   clear error. `:adaptive-sync t|nil` (and `:adaptive-sync-p`) normalizes into
   `:vrr :always|:disabled`; if both appear in one call `:vrr` wins. Stored options carry
   one `:vrr` key, so reload and state have one representation.
3. **Policy is evaluated when a fullscreen window can enter or leave an output.** The
   framework still owns only the adaptive-sync request and its backend hook; rattoon
   evaluates the policy and calls `cf:set-output-adaptive-sync` when the answer changes.
   `:fullscreen` asks the groups the output is showing (the same basis as the smart-hide
   bar and `output-fullscreen-window-p`); `:fullscreen-any` asks every group of every region
   on that output, shown or not, through `output-any-fullscreen-window-p`. Only an output
   whose stored options name `:vrr` is managed, so an output nobody configured keeps
   whatever the backend or `wlr-output-management` set. `refresh-output-vrr-policy` runs
   from configuration apply and from the existing event wiring on window map, workspace
   switch, fullscreen start/end and window removal; a fresh configuration or a reload
   evaluates it immediately in `apply-output-settings-to`.
4. **`:tearing` and `:direct-scanout` are per-output booleans with rattoon defaults.**
   Both default to T when a configuration does not name them, preserving existing
   tearing-control clients and VT direct scanout; this deliberately differs from
   Umbriel's `tearing = false` default. `:tearing NIL` closes the output's frame-tearing
   gate, and `:direct-scanout NIL` closes its scanout gate. The slice adds the output
   gate over D260's per-surface request rule only: fullscreen eligibility and window-rule
   overrides stay in Phase 4.
5. **Reload restores defaults.** `BEGIN-CONFIGURATION` puts the framework gates back to T
   and turns adaptive sync back off for outputs whose previous configuration named `:vrr`,
   before the new file's `CONFIGURE-OUTPUT` forms run; a file that omits the options gets
   the defaults again. The output-enabled reset from D296 is unchanged.

**Consequences.** A configuration can choose when variable refresh is active (never,
always, with a fullscreen window on the shown groups, or with one anywhere on the
output), can turn off client-requested tearing on a screen, and can make the VT backend
composite fullscreen clients instead of scanning their buffers directly. The framework
gate is enforced in the frame decision rather than only in the presenter, so
presentation-time's `vsync` flag stays truthful; the scanout refusal gains the named
`:disabled` reason. Headless and nested outputs still record adaptive-sync metadata but
still have no retrace; a card that cannot program `VRR_ENABLED` logs its refusal through
D260's existing path. The configuration policy reasserts on the next policy event if
output management changes adaptive sync on an output whose configuration owns `:vrr`.
Known limits: no live card/VT gate was run for this slice; tearing eligibility is still
the output gate plus every-drawn-surface-asks rule, with no fullscreen condition and no
window-rule override; `:direct-scanout` affects the VT scanout path only.

**Evidence.** `wayland.test.tearing-control` extends the per-frame tearing test with the
output gate turning an `:async` frame synchronous and back (8 tests). `wayland.test.drm-modeset`
adds `direct-scanout-can-be-disabled-for-an-output` covering the gate, the `:disabled`
reason and restoration (183 tests). `wayland.test.rattoon` adds three tests: VRR/tearing/
direct-scanout parsing, defaults, the `:adaptive-sync` alias with `:vrr` precedence and the
framework gates; reload restoring defaults and turning off a configured VRR policy; and
`:fullscreen` / `:fullscreen-any` following fullscreen entry, workspace switches and
fullscreen exit, including keeping `:fullscreen-any` on from another group (345 tests). The combined targeted run reports 3 suites,
536 tests, 0 failed, 0 skipped; `wayland.test.config` and `wayland.test.output-management`
report 2 suites, 41 tests, 0 failed, 0 skipped. The full suite reports 58 suites, 1672
tests, 0 failed, 0 skipped. `./scripts/check-loads.sh` loads all six systems and reports
`purity: no libwayland or libwlroots in the image`; `./scripts/purity-check.sh` reports
`purity: ok`.
