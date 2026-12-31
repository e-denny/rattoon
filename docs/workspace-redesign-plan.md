# Workspace and layout redesign — plan

**Status:** slices 1–6 implemented; slice 7 remains.
**Scope:** rattoon's workspace/layout model, configuration surface, commands, state
handling, tests and docs.

## Settled decisions

1. **Regions are removed.** An output holds workspaces directly; there is no region
   tree, no split, and no per-region grouping or layout. A workspace has exactly one
   layout.
2. **Session save/restore is removed.** There is no state file, no remembered
   workspace selection across restarts, and no restore at startup. The workspace and
   layout setup comes only from the configuration file (or the built-in default when
   no file is given). Crash reports and in-memory remembered-output windows are not
   session state and stay.
3. **Workspace identity.**
   - Each workspace has a unique positive-integer **number**, stable for the lifetime
     of that workspace, and a unique **name** (defaulting to the number written as a
     string).
   - A workspace can be referenced by either its name or its number in rules,
     bindings, setters and commands.
   - `:number` may be declared; an omitted number takes the lowest free positive
     integer. A re-created workspace may receive a freed number (numbers are unique
     among live workspaces, not historical IDs).
4. **Workspace type.** Each workspace is one of:
   - **`:desktop`** — traditional single-membership workspace. Assigning a client to
     it removes the client from every other workspace (desktop or group).
   - **`:group`** — tag-like workspace. Assigning a client adds it to that group and
     keeps its other group memberships, so one client can be arranged differently in
     several groups.
   - Invariant: a client is either in exactly one desktop and no group, or in one or
     more groups and no desktop. Assigning to a group removes any desktop membership
     first. The default type for an undeclared or dynamically created workspace is
     `:desktop`.
5. **Output ownership.** A workspace belongs to exactly one output; it can be moved
   to another output. All workspaces containing a given client must belong to the
   same output, so the same client is never shown on two outputs at once.
   - A move (of a workspace to another output, or of a client into a workspace on
     another output) that would split one client's memberships across outputs is
     refused with an error naming the shared client; state is left unchanged.
   - When an output disappears, all its workspaces move together to the remaining
     output, preserving the invariant.
6. **Default workspace set.** With no workspace declarations the session starts with
   one empty dynamic workspace (number 1, type `:desktop`) that grows on demand and
   prunes empty workspaces while keeping at least one. Adding a client to the selected
   dynamic workspace leaves an empty workspace after it, numbered after the current
   workspace (workspace 2 gets workspace 3 even if a lower number was freed); emptying a
   dynamic workspace removes the empty dynamic workspace immediately after it (D340).
   Switching to an empty workspace changes instantly with no outgoing transition (D341).
   Declaring workspaces with `define-workspace` in `init.lisp` replaces that default with
   the declared set; declared workspaces persist when empty unless declared with
   `:persistent nil`. Undeclared workspaces created by stepping or launching remain
   dynamic and prune when empty. Each output always keeps at least one workspace.
7. **Assumptions not asked about** (adjust before implementation if wrong):
   - A workspace declared without `:output` belongs to the focused output at load
     time, or the first output if none is focused.
   - New dynamic workspaces are created on the focused output.
   - A session starts on the lowest-numbered workspace of each output.
   - `set-default-layout` remains the fallback for a workspace that names no layout.
   - The old region forms (`define-region`, `define-split`, `split`,
     `set-group-layout`) and the `:region` rule selector are removed without
     compatibility shims; the shipped and live user configurations are migrated.

## Plan

### 1. Model: output owns workspaces, regions disappear

- [x] Replace the output's `regions` tree with an ordered workspace collection and a
      selected-workspace slot; keep `output-current-workspace` meaning the selected
      workspace.
- [x] Give `workspace` first-class identity: `name`, `number`, `type`
      (`:desktop`/`:group`), `output`, `persistent` flag, one `layout`, frames,
      floating frames, focus, layout state and tab overrides.
- [x] Replace `workspace-region` with `workspace-output`; remove region back-pointers
      and the `region-node`/`region`/`region-split` classes.
- [x] Move workspace-set helpers needed from `region.lisp` into `workspace.lisp` or
      `groups.lisp`; delete `rattoon/src/region.lisp` once nothing references it.
- [x] Remove region split geometry, region split drag/resize and the region boundary
      hit-testing in `drag.lisp`; frame splits, master-ratio drags and scrolling
      columns stay.
- [x] Make one layout per workspace: remove region-level layout storage and
      `set-group-layout`; resolve `workspace-effective-layout` from the workspace's own
      layout or the session default.
- [x] Update output geometry/layout so a workspace fills the usable output area
      (minus struts) with no region rectangle indirection.
- [x] Update overview model/rendering to enumerate workspaces directly (no region
      tiles, no `overview-move` destination region); keep workspace tiles, frames,
      tabs and drag-to-workspace behaviour.
- [x] Remove `:region` from window-rule selectors and matching; `:workspace` accepts
      a name or a positive number (and lists of either, as today).

### 2. Membership, types, rules and outputs

- [x] Replace the region `grouping` field with per-workspace `type`.
- [x] Rework `assign-client`/`move-client` to enforce type rules:
      - `:desktop` destination clears every membership the client has;
      - `:group` destination clears any desktop membership and keeps other group
        memberships;
      - a client is never tiled in two workspaces of the same output simultaneously,
        and only one selected workspace per output draws it.
- [x] Rework membership queries (`window-membership`, `client-slots`,
      `client-displayed-p`, `window-context`, `shown-frames`, etc.) to return
      workspaces/frames instead of regions.
- [x] Add workspace designator resolution accepting object, name, or positive number,
      plus `:next`/`:previous`; use it consistently in `switch-workspace`,
      `move-window-to-workspace`, `create-workspace`, `delete-workspace`,
      `set-workspace-layout` and rule selectors.
- [x] Enforce the output ownership invariant in both directions:
      - refuse moving a workspace to another output when any client in it belongs to
        another workspace (which would be on the old output);
      - refuse tagging/moving a client into a workspace on another output while that
        client remains in a workspace on the first output;
      - error messages name the client and the conflicting workspace.
- [x] Add/verify an explicit command to move a workspace to another output, and make
      `set-workspaces :cross-output-switch :pull` follow the same invariant.
- [x] On output removal, carry the removed output's workspaces together to the
      remaining output (preserving clients, types, layouts, names and numbers); on
      hotplug restore the declared workspaces for that connector as before.
- [x] Keep `set-workspaces` session policy (`:back-and-forth`, `:empty-above`,
      `:skip-empty`, `:cross-output-switch`) and per-output `:cyclic-workspaces` /
      `:workspace-axis`; drop region-leaf lifecycle/minimum fields in favour of
      workspace persistence and the one-empty-workspace floor.
- [x] Revisit `configure-output :min-workspaces` and `:region`-era workspace options:
      remove or replace with declared workspace declarations so there is one way to
      specify the workspace set.

### 3. Dynamic default set, persistence and numbering

- [x] Remove the default nine workspaces from `make-rattoon-output`, `add-output`,
      `initialize-rattoon`, `make-rattoon`, `session:start` and the `--workspaces`
      command-line default; replace with the one-empty dynamic default.
- [x] Implement stable workspace numbers: `:number` declaration, lowest-free automatic
      assignment, ordering by number, and name defaulting to the number string.
- [x] Implement workspace name/number uniqueness and validation (duplicate number,
      duplicate name, non-positive number, unknown workspace references refused at
      config load or command time with clear errors).
- [x] Rework `define-workspace` as the single workspace declaration form:
      `name` (optional when `:number` given), `:number`, `:output`, `:type`
      (`:desktop`/`:group`), `:layout` plus layout options, `:tabs`, `:persistent`,
      and remove the old `:index` positional rule and `:region`/`:home-output`
      vocabulary in favour of `:output`.
- [x] Ensure a declared set replaces the built-in default; declared workspaces persist
      when empty unless `:persistent nil`; undeclared dynamic workspaces are created on
      demand (lowest free number) and pruned when empty, never removing the selected
      workspace or the last workspace on an output.
- [x] Keep `:empty-above`, empty-ahead creation on launch, and skip-empty stepping
      working against the flattened workspace collection.
- [x] Remember declarations as configuration rules so hotplugged/re-appearing outputs
      and reloads rebuild the declared workspaces with the same names, numbers, types,
      layouts, tabs and persistence.

### 4. Remove the session state file completely

- [x] Delete `rattoon/src/state.lisp` and remove `state-file`/`restore-workspace`
      slots and functions (`compositor-state-file`, `compositor-state`, `save-state`,
      `restore-state`, `default-state-file`, `make-state`, `valid-state-p`,
      `read-state`, `write-state`, `state-output-workspace`) and their exports.
- [x] Remove `--state-file` and `--restore-workspace` from `main.lisp` argument
      parsing and help text; remove `state-file`/`restore-workspace` arguments from
      `session:start`, `initialize-rattoon`, `make-rattoon` and all call sites
      (including `groups.lisp`, `compositor.lisp`, `session.lisp`, scripts and tests).
- [x] Remove state-file writes on workspace selection/creation/deletion and session
      stop; confirm startup never reads or writes a state file.
- [x] Keep crash reports (`*crash-report-directory*`) and in-memory remembered-output
      windows untouched; delete only the workspace/session state path.
- [x] Remove or rewrite state tests (`a-state-file-round-trips`,
      `an-unreadable-state-file-is-ignored`, restore-on-start tests and
      `parse-arguments` assertions for the removed flags).
- [x] Update `README.md`, `docs/config-and-control.md`, `docs/testing.md` and
      `docs/adr/0218-*` consequences/status to reflect that workspace state persistence
      is gone.

### 5. Configuration, commands and shipped files

- [x] Migrate `rattoon/config/init.lisp`:
      - replace the region/split examples with `define-workspace` declarations;
      - update group/workspace comments and selectors to name or number;
      - keep the shipped defaults equivalent to the intended default dynamic setup;
      - update window-rule examples (`:workspace` only, no `:region`).
- [x] Migrate the live `~/.config/rattoon/init.lisp` to the new workspace API
      (coordinate with the user; it is the file their session actually reads).
- [x] Update config validation (`--check-config` / `rattoon.init:load-config`) so old
      `define-region`/`define-split`/`split`/`set-group-layout` forms fail with a clear
      message pointing at `define-workspace`.
- [x] Verify keybinding command declarations and command registry references that
      used `:region`/split commands; remove `split-region` and region-specific binding
      arguments, keep workspace name/number targets.
- [x] Keep `set-workspace-layout`, `set-default-layout`, `set-workspaces`, `set-tabs`
      working with name/number selectors; update docstrings and error messages.

### 6. Tests, ADRs and documentation

- [x] Delete or rewrite unit tests covering regions, splits, region grouping,
      `define-region`, `define-split`, `set-group-layout`, region drag/resize, region
      overview and state save/restore.
- [x] Add tests for:
      - per-workspace `:desktop` vs `:group` membership rules and cross-type assignment;
      - workspace name/number identity, automatic lowest-free numbering and uniqueness
        errors;
      - rules and commands matching a workspace by name and by number;
      - one layout per workspace and default-layout fallback;
      - dynamic default (one empty workspace, create/prune, one-workspace floor);
      - declared workspace persistence and `:persistent nil`;
      - output ownership, refused cross-output conflicts, explicit workspace moves and
        unplug moving all workspaces together;
      - no state file written or read, and no restore behavior at startup.
- [x] Write a new ADR (next number after the highest existing) recording the design:
      no regions, one layout per workspace, workspace identity/type, output ownership,
      dynamic default and removal of session state; mark affected older ADRs
      (D142, D143, D147, D149, D218, D315 and related region ADRs) as superseded or
      amended.
- [x] Update `docs/GLOSSARY.md`, `docs/config-and-control.md` (§5.6 and all region
      examples), `docs/architecture.md`, `docs/roadmap.md`, `docs/PLAN.md` and any
      other docs that describe regions, nine-workspace defaults or workspace restore.
- [x] Confirm package exports in `rattoon/src/package.lisp` no longer expose removed
      region/state symbols and expose the new workspace selector/identity API.

### 7. Verification

- [ ] Run targeted suites for config, rattoon model, init, eval-channel, session and
      any other suite touching workspaces/regions; fix regressions.
- [ ] Run `./scripts/rattoon.sh --check-config rattoon/config/init.lisp` and the
      migrated user config.
- [ ] Run `./scripts/check-loads.sh` and `./scripts/purity-check.sh`.
- [ ] Run the full `./scripts/run-tests.sh` and record the exact summary counts.
- [ ] Check `git diff --check`, keep the tree clean of scratch files, and commit the
      change (one decision per commit where it can be split cleanly).
