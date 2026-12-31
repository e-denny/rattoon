# D147 — A group set is fixed or alive: one lifecycle knob, and the two habits it covers

**Date:** 2026-12-03
**Status:** implemented in the model and wired into launches, closing, moving and
switching, tested (**741 tests, 0 failed**, 23 of them new since D146).
**Slice:** whether a region's groups are a fixed list or follow the clients

Compositors disagree about whether a workspace is a place or a consequence.  Some
pre-define a number of them and leave the empty ones there (i3's default, a nine-desktop
X session); some create one when you go past the last one and delete it when its final
client leaves (dwm's tag-like habits, sway's `bindsym $mod+1 workspace number`, GNOME with
`dynamic-workspaces`).  Users of either kind ask for theirs by name.

Both are the same knob at its two ends, so there is one slot rather than two mechanisms:

- `:FIXED` -- the group set is decided when the region is made and every group stays,
  empty or not.  A region with nine groups and no clients is nine empty desktops waiting,
  which is the "pre-defined empty workspaces" behaviour, exactly and without a mode.
- `:DYNAMIC` -- a group is created when a launch needs one, and removed once its last
  client has gone.  `MINIMUM` is how far down pruning may go, so "start with nine empty
  groups and then follow the clients" is `:dynamic` with `minimum 9`: the same nine
  groups, and then the set becomes a consequence rather than a place.

The two rules that make `:DYNAMIC` predictable are about *when*, not *whether*:

**One empty group ahead.**  A launch into the selected group is followed by making sure
an empty group exists after it.  That is the create-on-demand rule, and it is the one that
makes a dynamic region usable: the user launches, then launches again, then switches
right, and every step has somewhere to go without a "create a workspace" command.  The
group is created without being selected, so a launch never moves the screen.

**Prune whenever a group empties, but never the group you are in.**  A client leaves a
group by closing and by being moved to another one, and both are the same event to the
model, so both prune.  A group that is now empty is removed if the region would still have
`MINIMUM` groups without it -- but not if it is the selected one, and never the last one.  A
user sitting in an empty group (after `switch-workspace :next`, say) is not surprised by it
vanishing under the cursor; the group goes when the user leaves it.  The order is
prune-then-ensure, not the other way round, or the group just created for the next launch
would be the group the prune removed.

**The numbers are slots, not names.**  A created group takes the smallest free number, and
a number is inserted where it belongs rather than appended, so a set that was 1 through 9
stays 1 through 9 as groups come and go and `switch-workspace :next` walks the order a
person sees.  The cost is that a removed group's number is reissued: a binding to group 3
reaches whatever group 3 is now, which is what a numbered desktop model means and is why a
user who wants stable identities names the group instead ("code", "web").  A group set
created with a count above its minimum -- nine groups, minimum one -- prunes down to the
minimum as those groups empty; the count is what the session starts with, not a floor.

`SWITCH-GROUP-BY` grows the region when a `:dynamic` region is asked to step past a last
group that holds clients, and wraps in a `:fixed` region, because a fixed region's groups
are a decision and a dynamic region's are not.

**Not done.**  No config section names a lifecycle yet (`(region ... :lifecycle :dynamic)`
is the shape, §5.6 of the config document), so it is a session argument or a Lisp call;
there is no "keep at most N groups" cap, no per-group pinning, and no rule that says a
window with a given app-id belongs in a named group (that is the rules item in phase 6).

**Superseded by D340 and D342.** `:fixed`/`:dynamic` and `:minimum` were replaced by per-workspace persistence and declarations; a dynamic session starts with one empty workspace, ensures an ahead workspace, and prunes empty dynamic workspaces (D340, D342).
