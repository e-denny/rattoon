# D145 — A client is displayed once, and the rule is structural

**Date:** 2026-12-03
**Status:** implemented and tested; every mutation goes through one function.
**Slice:** the combination that has to be impossible

With tag sets, split screens and several outputs, the same client could be in several
groups, several frames, or several layouts at once.  It must be displayed in exactly one of
them.  The rule is:

> A client's memberships all live in one region, and a region selects one group.

That is a statement about the data, not a check over it.  Once the first clause holds, the
second is already true of a region, so "displayed twice" is not a state the model can be in,
rather than a state a validator has to notice.  The whole enforcement is therefore in the
one function that changes a client's memberships, `ASSIGN-CLIENT`: it removes the client from
every group in any other region, and -- in a `:DESKTOPS` region -- from every other group of
the same region, then adds it where it was asked to.  Everything else that seems to move a
window (a launch, a drag in the overview, moving a client to a group by name) calls that
function, so there is no second path that could skip the rule.

The alternative -- a validator run after every operation, or a "displayed" flag per client
kept in step by hand -- would have put the invariant in the same place as the operations and
made it possible to forget one.  The cost of the structural version is that a tag set cannot
be shared between two regions: a client that answers to tags in the left half cannot also
answer to tags in the right half.  That is a real limitation and it is the price of the rule;
it is not hidden by allowing a dormant membership that no code can display.

Measured, on a headless compositor: a `:DESKTOPS` region keeps one membership per client and
moves it when reassigned; a `:TAGS` region keeps both memberships and displays exactly one;
moving a client to another region leaves the first region with no slot for it.

**Not done.**  No output has been hotplugged in this build, so "across all monitors" is
walked with two regions on one output rather than two outputs; the code path is the same,
because the walk is over outputs and then over regions.  There is no rule language yet
(D11/D141 sections) that says "this client belongs to that group", so the constraint is
enforced on the assignments that exist, not on a rule match that does not.

**Amended by D342.** The structural rule is now that all workspaces holding a client belong to one output and an output selects one workspace; group membership is checked across outputs by `ASSIGN-CLIENT`, which refuses a conflicting assignment naming the client and workspace.
