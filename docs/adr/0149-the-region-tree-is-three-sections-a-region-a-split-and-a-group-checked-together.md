# D149 — The region tree is three sections: a region, a split and a group, checked together

**Date:** 2026-12-03
**Status:** implemented and tested (**768 tests, 0 failed** overall; 27 new: 26 in the
config suite and one on a live headless compositor).
**Slice:** the configuration surface for D142-D148

D142-D148 built a window model that a person could only reach from a REPL, and D147's
lifecycle decided the shape of the problem: a region is a leaf with a grouping model, a
lifecycle and a group set, and a screen is a tree of them.  The schema accepted `layout`,
`workspace-layout` and `bind` and refused everything else by design, so the next slice
was the three sections that describe the tree, and the checker had to grow from "one form
at a time" to "this file describes one tree".

**A region is placed by a split, not by a rectangle.**  The tempting shape was
`(region :left :geometry '(0 0 1920 2160) ...)`: every region says where it is.  It is
wrong for the model that exists.  A split owns a direction and a ratio and resizes its
two children when the output changes size; a list of rectangles has no answer to "which
boundary moves when the screen grows", so `SYNC-OUTPUT-SIZE` would either stretch every
leaf to the whole output or need a second, rectangle-level notion of adjacency.  So a
region names nothing about geometry beyond its place in a split:

```lisp
(region :left  :grouping :desktops :lifecycle :fixed
        :workspace-count 5 :layout :dwindle)
(region :right :grouping :tags :lifecycle :dynamic :minimum 1
        :groups ("code" "web" "chat" "media") :layout :floating)
(split :row 0.5 left right)
```

The tree builder then gives each leaf its share with `REGION-RESIZE`, which is the same
arithmetic a dragged boundary will use and the same "no gap at a split" rule D143 set: a
gap is a layout's business, a division of the screen is not.  A split's operands are a
region name or another split, so three regions are one tree.  `region-name` became a slot
on `REGION-NODE` for this: a region from a file has a name, a region made by a command
has none and is referred to as the object.

**The file order does not matter, so the checker has two passes.**  A `(split ...)` may
name a region declared below it, and a `(group ...)` may name a region anywhere.  The
first pass validates every form against the schema and collects descriptions; the second
(`CHECK-REGION-FORMS`) resolves the tree: a split may only name a declared region (with
the closest name as a hint), every declared region is placed exactly once, and the split
sections join into exactly one tree.  A region nothing places is refused with the split
to write as the hint, because a region without a rectangle is a typo rather than a
feature.  That is the point where the checker stops being a schema and becomes a check of
the file.

**A group section declares as well as configures.**  `(group left web :layout
(master-stack :master-count 2))` names a group of a declared region and gives it its own
layout; if the region does not have that group, the section adds it.  That way groups can
be listed once with `:groups` or introduced one at a time with the layout they run, which
is how a person actually writes a config.  A group section for an undeclared region, or
two sections for one group, are refused.

**Layouts are chosen by specificity.**  A group gets the first of: its `(group ...)` spec,
a `(workspace-layout ...)` for its name (a group is still a `WORKSPACE` in the model, so
this section is how a name that exists on both sides of a split gets one rule), the
`:layout` of its region, the `(layout :default ...)`, the built-in one.  A region's
`:layout` may be a type (`:dwindle`) or a form (`(:dwindle :gaps 8)`), and layout keys
written on the section win over the form's, so `(region left :layout :dwindle :gaps 8)` is
the short spelling and the unambiguous one.  Layout options without a `:layout` are
refused with the hint to write the type, because there is no honest way to know whether
the user meant the default type or forgot it.

**Every output gets the tree, and a session with clients keeps them.**  The sections
describe the area of a screen, so each output is divided by its own copy of the tree,
sized to that output -- one description, one tree per output, because a region belongs to
one output and sharing the objects would break the backpointer that answers which screen a
client is on.  Applying a tree to a session that already has clients moves each client to
the group of the same name in the region of the same name, and closes nothing; at startup
there is nothing to move, so this is the reload case made safe rather than a step a launch
depends on.  Applying a configuration with no region tree leaves the current one alone: it
restores layout and binding defaults, not structure, because structure is configuration
and the session no longer holds the description it started with.

**A dynamic region's declared groups are seeds, not fixtures.**  `(group main work ...)` on
a `:dynamic` region creates the group, and D147's pruning applies to it like any other
group: once it is empty, unselected and above the minimum, it goes.  The alternative --
treat a config-declared group as pinned -- would be a second lifecycle rule with no
knob, and it would contradict the tested "the group that lost its last client is gone"
behaviour.  A person who needs the group to stay sets a `:minimum` large enough or uses
`:fixed`; both are already the documented ways to pre-define empty groups.

**Not done.**  Naming a different region tree per output (there is no `(output ...)`
section yet, and no output reference in a region); a state file that remembers the
selection of every region rather than the output's primary group, so a configured tree
starts on its first group; a pointer grab that drags a split's ratio; and a binding
argument type that names a region, so `(switch-workspace "code")` reaches the focused
region only and a split screen needs the REPL or a Lisp binding for the other side.

**Superseded by D342.** `DEFINE-REGION`, `DEFINE-SPLIT`, `SPLIT` and `SET-GROUP-LAYOUT` were removed without shims; `DEFINE-WORKSPACE` is the single declaration form (D342).
