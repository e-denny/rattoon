# D315 — Workspace behaviour, per-output policy and named workspace declarations

**Date:** 2026-12-27
**Status:** accepted; unit and headless tests only, no hardware needed.
**Slice:** Phase 3.3 workspaces options (`rattoon/src/config-support.lisp`,
`rattoon/src/workspace.lisp`, `rattoon/src/region.lisp`, `rattoon/src/compositor.lisp`,
`rattoon/src/config.lisp`, `rattoon/src/overview.lisp`, `rattoon/src/pointer.lisp`,
`rattoon/src/drag.lisp`, `rattoon/src/maximize.lisp`, `rattoon/src/package.lisp`,
`rattoon/config/init.lisp`, `tests/unit/config.lisp`, `tests/unit/rattoon.lisp`, `docs/`)

**Context.** Phase 3.3 of the Umbriel configuration plan asks for `[workspaces]`
switches, per-output workspace policy and named workspace declarations with per-workspace
layout and tab overrides. Phase 0 left the workspace model open: rattoon groups its
workspaces as `WORKSPACE` objects inside `REGION`s, while Umbriel has an output-level
workspace inventory with globally unique names. The chosen mapping keeps rattoon's
region/group model: a named workspace is metadata and overrides on an existing group,
and declarations are remembered rules rather than a second inventory.

**Decision.**

1. **`SET-WORKSPACES` owns the four session-wide workspace choices.** New slots on
   `RATTOON-COMPOSITOR` (`COMPOSITOR-BACK-AND-FORTH`, `COMPOSITOR-EMPTY-ABOVE`,
   `COMPOSITOR-SKIP-EMPTY`, `COMPOSITOR-CROSS-OUTPUT-SWITCH`) default to NIL, NIL, NIL
   and `:focus`; `SET-WORKSPACES` accepts keywords or strings, refuses unknown keys and
   values, leaves omitted keys alone within a load and returns the plist in force.
   `BEGIN-CONFIGURATION` resets all four before a reload.
   - `:back-and-forth`: `SELECT-GROUP`/`REGION-SELECT` remember the previous selection
     on a `REGION`; `SWITCH-WORKSPACE` that resolves to the currently shown group
     returns to the remembered one when it is still in the region.
   - `:empty-above`: a `:dynamic` region keeps an empty group at index 0 as well as the
     trailing empty group; filling the leader makes a new leader, and the leader is
     protected from pruning. `:fixed` regions are an explicit static inventory and do
     not grow one.
   - `:skip-empty`: `:next`/`:previous` walk past empty groups to the next occupied one
     in the direction chosen, wrapping for a cyclic or legacy region and clamping for
     an explicit non-cyclic region; a direct choice or a move still reaches an empty
     group, and a region with no occupied groups falls back to the ordinary step.
2. **Per-output workspace policy lives on the region leaves.** `CONFIGURE-OUTPUT` and
   `DEFINE-REGION` accept `:min-workspaces`, `:cyclic-workspaces` and
   `:workspace-axis` (and `DEFINE-REGION` accepts `:min-workspaces` as the dynamic alias
   for `:minimum`). `:min-workspaces` (1..64) makes the output's leaves `:dynamic` with
   that minimum and adds the groups to reach it; `REGION`s remember their base lifecycle
   and minimum so a reload that omits the option restores them. `:cyclic-workspaces` is
   tri-state on the region: an explicit NIL clamps stepping at the ends, an explicit T
   wraps instead of growing a dynamic region, and leaving it unset preserves rattoon's
   previous fixed-wrap/dynamic-grow behaviour (Umbriel's default is false, so the
   difference is deliberate). `:workspace-axis` accepts `:vertical`/`:horizontal` and
   orders the overview tiles (column-major for vertical); scrolling-layout orientation
   and touchpad gestures are unchanged.
3. **`DEFINE-WORKSPACE` declares named workspaces onto groups.** Named metadata adds
   `WORKSPACE-TAB-OPTIONS`, `WORKSPACE-PERSISTENT`, `WORKSPACE-PERSISTENT-DECLARED-P`,
   `WORKSPACE-ORDER` and `WORKSPACE-HOME-OUTPUT` slots. `DEFINE-WORKSPACE` takes a name
   with `:home-output`, `:region`, `:persistent` (true by default; NIL creates the group
   on demand and prunes it once empty and left), `:order`, `:layout` with layout options,
   and `:tabs` (a plist of the five `SET-TABS` keys validated by the shared
   `NORMALIZE-TAB-OPTIONS`). A positional rule
   `(define-workspace :index N :output NAME :region NAME :layout ... :tabs ...)` applies
   its layout and tab overrides to whichever group sits at that one-based position and
   never creates one. Declarations are stored in file order in
   `COMPOSITOR-WORKSPACE-RULES`, validated at load, refused when a name is declared twice,
   and reapplied to rebuilt region trees and returning outputs in declaration order.
   A reload clears the declarations and updates existing group objects rather than
   recreating them.
4. **Per-workspace overrides resolve ahead of the session defaults.** The five tab
   accessors are read through `WORKSPACE-TAB-OPTION`, so a declaration's `:tabs` plist
   wins for its group in window joining, tab cycling, wheel-over-bar switching, the
   middle-click close and cycle-button wrap; omitted keys fall back to `SET-TABS`.
   `SET-WORKSPACE-LAYOUT` and `DEFINE-WORKSPACE` both mutate the group's layout at the
   time they run, so whichever declaration comes later wins.
5. **Home workspaces follow an unplugged output.** A group whose `:home-output` names a
   removed output is carried to the remaining output's primary region under the same name
   with its layout, tab overrides and metadata, so name selectors and window rules still
   find it; when the output returns the declaration recreates the group there, the
   remembered windows move back, and empty temporary copies on other outputs are pruned.
   An undeclared name still fails as a typo, while a declared name that is absent is
   created on demand by a switch or a window rule that reaches it.

**Consequences.** A configuration can make workspace switching back-and-forth, skip
empty workspaces, keep a leading empty dynamic workspace and choose whether a cross-output
switch focuses the other monitor or pulls the workspace onto this one. Per-output policies
select dynamic growth, cyclic clamping and overview orientation, and named workspaces
carry home output, persistence, order, layout and tab overrides on rattoon's existing
region/group model. Omitting every key preserves the previous picture and behaviour
exactly, including fixed regions wrapping, dynamic regions growing, tab cycling wrapping,
and wheel/middle clicks reaching clients. Known limits: named workspaces are unique per
region, not globally across outputs as in Umbriel; `:workspace-axis` only changes the
overview tile order, not scrolling layout orientation or gestures; positional rules are
reapplied at declaration/install time rather than tracking every dynamic position shift;
`:min-workspaces` implies `:dynamic` and there is no separate `workspaces = N/list/global`
inventory mode yet.

**Evidence.** `wayland.test.config` adds
`workspace-settings-are-validated-and-reset`,
`define-workspace-declares-metadata-layout-and-tabs`,
`per-output-workspace-options-are-validated-and-reset` and
`workspace-declaration-layout-precedence-follows-call-order`.
`wayland.test.rattoon` adds
`workspace-stepping-honours-skip-back-and-forth-and-cyclic`,
`empty-above-keeps-a-leading-empty-dynamic-workspace`,
`a-workspace-override-applies-only-to-its-group`,
`cross-output-switch-focuses-or-pulls-a-named-workspace` and
`a-home-workspace-follows-its-output-when-it-leaves-and-returns`.
The targeted config run reports `1 suite, 50 tests, 0 failed, 0 skipped`; the targeted
rattoon run reports `1 suite, 396 tests, 0 failed, 0 skipped`; the full suite reports
`58 suites, 1755 tests, 0 failed, 0 skipped`. `./scripts/check-loads.sh` loads all six
systems and reports `purity: no libwayland or libwlroots in the image`;
`./scripts/purity-check.sh` reports `purity: ok`;
`./scripts/rattoon.sh --check-config rattoon/config/init.lisp` reports
`config: rattoon/config/init.lisp: loaded`; `git diff --check` is clean. No live
renderer/VT/hardware/nested gate was run.

**Superseded/amended by D340–D342.** The region/group mapping, `:home-output`/`:order`/`:index` declarations, `:min-workspaces` and per-output `define-region` options were replaced by output-owned workspaces, stable number/name/type/persistence declarations, the dynamic default (D340), the empty-switch transition fix (D341) and D342; `SET-WORKSPACES` choices and `:cyclic-workspaces`/`:workspace-axis` remain.
