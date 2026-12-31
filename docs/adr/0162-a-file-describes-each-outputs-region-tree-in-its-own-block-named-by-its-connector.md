# D162 — A file describes each output's region tree in its own block, named by its connector

**Date:** 2026-12-03
**Status:** implemented and tested (**882 tests, 0 failed** overall; 13 new: seven on the
behaviour and six on the dialect).
**Slice:** per-output region trees, chosen from the candidates the handoff recorded.

D143 made the region tree configuration, and every output got the same description sized to
itself, because a session had one output.  Two monitors at once is the case that breaks: a
laptop panel wants one arrangement and a wide monitor wants another, and a rule that says
which screen a window belongs on needs a name to say it with.

**A block per output, checked as that output's one tree.**  `(output "eDP-1" (region ...)
(split ...))` is the one section whose body is more sections, so it is read in two steps:
`EXPAND-OUTPUTS` checks the block's shape -- one name, at least one part, no nesting, and no
session-wide section inside it -- and tags every form in it with the output's name, and then
the existing `CHECK-REGION-FORMS` runs once per output, which is what keeps the old rules
exactly as they were: the splits must place every region the block declares, exactly once,
forming one tree.  A split that joined a region on one output to a region on another is
therefore not a check that has to be written; it cannot be said.

**A file describes outputs one way or the other.**  With no `(output ...)` block, the
top-level regions are one tree that describes every output, as before.  With blocks, the
top-level regions are refused rather than treated as a fallback for the outputs nobody named,
because this slice's answer for an unnamed output is the default one-region screen, and a
global tree beside it would be a section with no effect.  A file that mixed the two would be
read as saying two things about the same output.

**An unnamed output keeps the screen it had.**  A file with blocks for two outputs, run on a
machine where only one of them is plugged in, puts a one-region tree on the other -- the same
tree a session with no configuration file starts on, with the group names, the grouping
model, the lifecycle and the count the output already had (`DEFAULT-REGION-TREE`).  Writing a
file for a docked machine and carrying it to a laptop therefore cannot break the laptop, and
a reload keeps the groups rather than resetting them because a cable was not in the file.

**Names come from the backend.**  A DRM session names its output after the connector it
programmed -- `eDP-1`, `HDMI-A-1` -- because that is the name a person reads on the monitor
and the name the state file should remember a group under; a headless or nested session has no
connector and keeps `output-1`, and `START`/`MAKE-RATTOON` take `:OUTPUT-NAME` for a session
that wants another.  Names are compared case-insensitively, so `"edp-1"` finds `eDP-1`.

**A rule may name an output, and the region name then means that output's region.**  A rule's
`:OUTPUT` sends the window there; its `:REGION` is looked up on that output rather than on
whichever output has the focus, which is what makes two outputs that both have a region called
`main` usable.  An output name the session does not have is ignored, exactly as an unknown
region name is (D157), so a rule written for a docked machine still places the window on the
laptop rather than failing the launch.

**Group layouts are keyed by the output and the region.**  `GROUP-LAYOUTS` was keyed by region
name alone, which two outputs with a `main` would have shared.  It is now keyed by
`(output-name . region-name)`, with `(nil . region-name)` for the one-tree form, so a `(group
main "1" :layout ...)` inside a block is about that output's main and only that one.

**Not done.**  No `--output-name` flag and no naming of a nested session after its parent's
output, so a nested window is `output-1`.  Nothing hotplugs: an output added after the
configuration was applied has no tree until `APPLY-CONFIG` runs again, and this slice does not
add a second output to a running session.  A binding that names a region still resolves the
name across every output and takes the first match, because bindings have no output key --
with two `main` regions, `(switch-workspace "2" :region "main")` means one of them and there is
no way to say which; the region and rule keys are the two places that can say it.  An error
inside a block is reported at the line the block starts on, because the reader records a line
for the forms the file has at the top level; the message names the region, group or split
instead.  No per-output bindings and no per-output set of rules, no `:size`, `:scale` or `:transform` key
(a tree is structure, not a presentation setting), and nothing here has met a real second
output -- the tests add a second RATTOON-OUTPUT to the model, which is what a dock would add,
but no card was programmed.

**Superseded by D342.** Per-output region-tree blocks (`output`, `define-region`, `define-split`) were removed; `DEFINE-WORKSPACE` with `:output` declares each output's workspaces and keeps connector naming.
