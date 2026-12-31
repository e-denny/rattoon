# D191 — The shipped configuration carries the default key map

**The gap.**  D190 shipped a configuration a fresh session reads, but its keys were a
terminal, a lock and an overview: focus, moving a window, changing group, making or
deleting one, and choosing a layout were REPL calls or a file's own work.  A user coming
from sway or i3 expects those on day one, and the file is also the *default*, so a session
with no user file is the one that most needs the whole map.

**The commands it needed.**  Five of them did not exist, and each is the key's meaning
rather than sugar:

- **Directional focus.**  `focus-window`'s `:direction` gains `:left`, `:right`, `:up` and
  `:down`.  The neighbour is read from the group's own layout geometry, and it must lie
  beyond the focused window along the axis *and overlap it across it* -- so the window
  above a stack is the one in that column, not the tall master whose middle is nearer.
  This is the rule the first implementation lacked; with distance alone, "up" from the
  bottom of a stack went to the master.
- **Moving a window in the layout.**  `move-window` swaps the focused window's frame with
  that neighbour (`container-swap-frames`): the frames trade places, so tabs and a
  maximized state travel with the window, and the keyboard stays on it.  A floating frame
  has no slot in the tree to give, so it is left to `move-floating`.
- **Between groups.**  `move-window-to-workspace` takes what `switch-workspace` takes (a
  name, an index, a group, `:next`/`:previous`) and follows the window by default;
  `:follow nil` leaves the screen alone and puts the keyboard back where it was.  It is
  `assign-client`, so a `:tags` region adds a tag instead of moving the window out of one
  -- one command, the region's grouping decides what filing means.
- **Making and deleting a group.**  `create-workspace` adds one (first free number, or
  `:name`) and shows it unless `:select nil`; `delete-workspace` removes an empty one and
  refuses a group that still holds clients or a region's last group, because windows
  deleted by a key would be a worse answer than a refused key.
- **Choosing a layout.**  `set-layout` names a registry policy and keeps the gaps and margin
  in force -- they are the screen's spacing, not the policy's; `cycle-layout` steps through
  `layout-types`, skipping a name that builds the policy already running (`:master` and
  `:master-stack` are one layout), so a press always changes the geometry.

`switch-workspace`'s target resolution moved into `region-target-group`, and its show/hide
and focus into `select-group`, so a switch, a creation and a deletion share one path;
`config-binding-source` is exported so a test (or a REPL) can read back the form a binding
was written as.

**The map.**  Super arrows *and* the vim row for focus, the same with Shift for moving;
Tab and Shift+Tab for layout order; digits to show a group and Shift+digits to file a
window into it; brackets to step a group and Shift+brackets to take the window with you;
Shift+n / Shift+c for a group in and out; `Super+t` cycles the layout with
`Super+Shift+t` and `Super+Shift+f` for master and floating; `Super+Ctrl+h`/`l` for the
divider; the window, scratchpad, overview, lock and volume keys the file already had.
`Super+Escape` becomes the lock key and `Super+l` moves to focus-right, which is what a vim
row means.  `Super+Shift+n` also takes the built-in unminimize binding, so the file binds
unminimize to `Super+Shift+m`.

**Tolerance.**  The number of groups is `--workspaces`, so the file's digit keys cannot
name groups that always exist.  Instead of a strict `switch-workspace "7"` -- which the
checker would refuse in a four-group session, stopping the fallback configuration from
loading -- the file defines `show-group` and `move-to-group`, which look the group up and
do nothing when it is absent.  They are also the file's examples of commands that call the
compositor's own.  A user file that knows its groups can call `switch-workspace` directly
and get the referential check.

**Evidence.**  Twelve new tests: directional focus in a master-and-stack (including the
"nothing that way" answers), the swap and its keyboard behaviour, following a window to a
group and filing it away without following, a tag added in a `:tags` region, creating and
deleting a group (and the two refusals), `set-layout` keeping gaps and margin, an unknown
policy refused, `cycle-layout`'s stepping, the new commands in the schema, their options
checked, `:next`/`:previous` as a group argument, and the shipped file's map read back key
by key.  Suite green, loads and purity green.

**What this does not do.**  No floating-window nudge is bound by default; the eight
direction keys cover the tiled case.  A "move window to output" key waits for a second
physical connector.  Group names are not unique across regions (a binding names a group of
the focused region), and `create-workspace` refuses a duplicate within the region only.

**Amended by D342.** The shipped map's workspace helpers look up workspaces by name or number; `:tags` regions became `:group` workspaces, and the default set is dynamic unless declared.
