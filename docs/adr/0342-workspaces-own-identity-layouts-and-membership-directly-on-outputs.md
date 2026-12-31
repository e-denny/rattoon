# D342 — Workspaces own identity, one layout and membership directly on outputs

**Date:** 2026-12-30
**Status:** accepted; unit, config and headless session tests only, no hardware or VT gate.
**Slice:** Workspace/layout redesign slices 1–6 (`rattoon/src/workspace.lisp`,
`rattoon/src/groups.lisp`, `rattoon/src/compositor.lisp`, `rattoon/src/membership.lisp`,
`rattoon/src/layout.lisp`, `rattoon/src/overview.lisp`, `rattoon/src/settle.lisp`,
`rattoon/src/drag.lisp`, `rattoon/src/animation.lisp`, `rattoon/src/config.lisp`,
`rattoon/src/init.lisp`, `rattoon/src/config-support.lisp`, `rattoon/src/package.lisp`,
`rattoon/config/init.lisp`, `docs/`, `tests/unit/`)

**Context.** The pre-redesign model nested workspaces inside a tree of regions and
region splits.  A region carried its own grouping model (`:desktops` or `:tags`) and
group lifecycle (`:fixed`/`:dynamic` plus a minimum), while a workspace was only a group
inside it; a layout belonged to a region and was shared among its groups.  That left
workspace identity, layout ownership and output placement scattered across region
options, group metadata and `DEFINE-WORKSPACE` positional rules.  At the same time a
session defaulted to nine fixed workspaces and wrote the selected workspace per output
to a state file it restored at startup.  The workspace/layout redesign removed those
indirections and the saved session state.

**Decision.**

1. **An output owns ordered workspaces directly.**  There is no region tree,
   `region-node`, `region-split` or region configuration; a workspace belongs to exactly
   one output and has one layout.  Each workspace has a unique positive-integer number
   that stays stable while it lives, a unique name defaulting to the number written as a
   string, a type (`:desktop` or `:group`), a persistence flag, frames, floating frames,
   focus and layout state.  Workspaces are ordered by number and an output selects one
   at a time (`workspace-designator` accepts the object, a name, a positive number,
   `:next` or `:previous`) (D342).
2. **Workspace types replace the region grouping model.**  A `:desktop` workspace is
   exclusive: assigning a client there removes every other membership.  A `:group`
   workspace is tag-like: assigning a client there removes any desktop membership and
   keeps its other group memberships on the same output.  A client is either in exactly
   one desktop and no group, or in one or more groups and no desktop (D142 amended).
3. **Workspace persistence replaces fixed/dynamic lifecycle knobs.**  The built-in
   default is one empty dynamic `:desktop` workspace numbered 1; adding a client to the
   selected dynamic workspace ensures an empty workspace after it, numbered after the
   current workspace even when a lower number was freed (D340); emptying a dynamic
   workspace removes the empty dynamic workspace immediately after it; pruning keeps the
   selected workspace, the last workspace on an output and the ahead workspace (D340).
   `DEFINE-WORKSPACE` declarations replace the default set; declared workspaces persist
   when empty unless `:persistent nil` (D147 superseded).  Switching to an empty
   workspace changes instantly and the transition finish hides the outgoing workspace
   before restoring node state (D341).
4. **Output ownership is enforced in both directions.**  A workspace belongs to one
   output; `MOVE-WORKSPACE-TO-OUTPUT` moves it, its clients and its layout to another
   output, refusing a name/number clash or a client that also belongs to another
   workspace on the source output, with an error naming the client and conflicting
   workspace.  Assigning a client to a `:group` workspace that would leave it in a
   group on another output is refused the same way and leaves state unchanged.  When an
   output disappears, all its workspaces move together to the remaining output,
   preserving clients, types, layouts, names and numbers; collisions merge into the
   existing workspace (D145, D205 amended).
5. **The workspace declaration form is `DEFINE-WORKSPACE`.**  It takes a positional name
   or `:name`, optional `:number`, `:output`, `:type`, `:persistent`, `:layout` with
   layout options and `:tabs`; the old region forms (`DEFINE-REGION`, `DEFINE-SPLIT`,
   `SPLIT`, `SET-GROUP-LAYOUT`) and `:region` window-rule selector were removed without
   shims and fail with a message pointing at `DEFINE-WORKSPACE` or `:workspace`.
   `:workspace` selectors accept an exact name or positive number.  `SET-DEFAULT-LAYOUT`
   gives current and new workspaces their starting layout; a later declaration layout
   or `SET-WORKSPACE-LAYOUT` overrides it, so call order decides what is in force
   (amended by D343: an output's `:default-layout` comes between a workspace's own layout
   and the session default, independent of default call order).
   `SET-WORKSPACES` keeps `:back-and-forth`, `:empty-above`, `:skip-empty` and
   `:cross-output-switch`; `:cyclic-workspaces` and `:workspace-axis` remain per-output;
   `:min-workspaces` was removed.
6. **Session workspace state is gone.**  `rattoon/src/state.lisp`, the state-file and
   restore slots, the state read/write functions, `--state-file` and
   `--restore-workspace` were deleted; startup never reads or writes a state file, and
   a session starts on each output's lowest-numbered workspace.  Crash reports (D277)
   and in-memory remembered-output windows remain (D138 superseded).
7. **Shipped and live configuration migrated.**  `rattoon/config/init.lisp` and the
   user's `~/.config/rattoon/init.lisp` use the workspace API; `--check-config` loads
   both, and the shipped key map still binds the workspace helpers by name.
8. **Superseded or amended ADRs.**  D142, D143, D145, D146, D147, D148, D149, D150,
   D151, D152, D153, D154, D156, D157, D158, D161, D162, D180, D188, D191, D192, D204,
   D205, D207, D210, D222, D265, D273, D275, D292, D294, D313, D315 and D337 carry a
   note pointing here; D137, D138 and D218 are marked superseded or amended for the
   removed nine-workspace default and state file.

**Consequences.**  Providers, rules and bindings name workspaces directly by identity;
an output's workspaces survive reloads, hotplug and output removal with their clients
and types intact; the dynamic default behaves as a ladder with one empty workspace ahead
and prunes it when emptied; and there is no hidden workspace state between sessions.
A `MOVE-WINDOW-TO-WORKSPACE` fix included here makes positive workspace numbers resolve
without being coerced to strings.  Known limits: declarations are unique globally among
rules and numbers per output; there is no `order` field apart from the stable number and
no positional `index` rule; a per-output default layout was added later in D343.

**Evidence.**  Targeted suites `windows config rattoon init session eval-channel`:
`7 suites, 673 tests, 0 failed, 0 skipped` (`PASSED`), including new tests for workspace
identity/duplicate rejection, workspace commands by name and number, the package export
surface, no state-file write, and startup ignoring a legacy state file.  The full suite
is left to slice 7.  `docs/workspace-redesign-plan.md`, `docs/GLOSSARY.md`,
`docs/config-and-control.md`, `docs/architecture.md`, `docs/roadmap.md`, `docs/PLAN.md`,
`docs/umbriel-config-plan.md`, `README.md` and the affected ADRs were updated;
`./scripts/check-loads.sh`, `./scripts/purity-check.sh`, both `--check-config` runs and
`git diff --check` pass. The full suite remains for slice 7.
