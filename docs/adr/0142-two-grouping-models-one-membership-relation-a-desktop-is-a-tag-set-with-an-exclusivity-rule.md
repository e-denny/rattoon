# D142 — Two grouping models, one membership relation: a desktop is a tag set with an exclusivity rule

**Date:** 2026-12-03
**Status:** implemented in the model, tested (**718 tests, 0 failed**, 29 of them new); no
config section yet, and no rendering.
**Slice:** what a group of windows is, and how the two familiar kinds of grouping relate

Windows are grouped two ways in the field, and users ask for one or the other by name.
Conventional **virtual desktops** (GNOME, KDE, most tiling WMs) put every client on one
desktop: switching desktops hides the clients of the other ones, and moving a client to
another desktop removes it from the first.  **Tags** (StumpWM, `dwl`, `mango`) let one
client answer to several tags at once: it appears in each of them, arranged differently
in each, and selecting a tag shows every client that carries it.

The model has one relation, not two.  A client's membership is a place in a group's frame
tree; a group is a named set of frames; a region shows exactly one of its groups.  The
only difference between the two models is what an assignment is allowed to leave behind:

- **`:DESKTOPS`** -- assigning a client to a group removes its membership in every other
  group of that region, so it is in one place, which is what a desktop collection means.
- **`:TAGS`** -- assigning a client to a group keeps its memberships in the other groups
  of the same region, so it is in several, which is what a tag collection means.

That is exactly the subset relation the two models really have: a desktop collection is a
tag collection with the rule *no client in two groups*.  Writing it as one relation plus a
rule means the frame tree, the layouts, the overview and the single-display invariant are
the same code for both, and the difference is one conditional in `ASSIGN-CLIENT`.  Writing
it as two models would have meant two arrangements, two move operations, and a bug in each
that the other does not have.

**The choice belongs to a region, not to the session.**  A screen divided in two can run
tags on one side and desktops on the other, because a region is already the unit that owns
a selection and a layout.  A single setting would have been simpler and would have been
wrong the first time somebody wanted a tag set next to a conventional desktop row.

**The names in the code are the old ones.**  The type is still `WORKSPACE`, `WORKSPACES`
still lists a region's groups, and the config still says `workspace-layout`, because a
group of windows arranged together is what those names always meant; `:TAGS` regions are
the case where "workspace" is not the word a user would choose for them.  Renaming the
type and every call site in the same slice as the behaviour change would have made the diff
unreadable and the two changes impossible to bisect.

**Not done.**  Tags do not span regions: a client's memberships all live in the region it
was assigned to, which is what keeps the single-display rule structural (D145).  There is
no config section for a tag region yet (`(region ...)`, `(group ...)` are phase-6 items),
so a tag set is created from Lisp -- `(setf (region-grouping region) :tags)` -- which is in
the spirit of D141 and not yet a file a person can read.

**Amended by D342.** The two membership models remain, but as per-workspace type (`:desktop` or `:group`); an output owns its workspaces directly and types may mix on one output while the exclusivity invariant across a client's memberships is retained.
