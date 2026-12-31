# D204 — A binding says which screen its region is on, and the pair is checked

**What a person asked for.**  The phase-6 Layouts item "an output name a binding can use,
and hotplug".  The second half turned out to be done: D170 announces and withdraws an
output, D181 gives a running session another output with its own regions and takes it
away, and D192 adds and removes a screen as a cable moves, with the tree the file
describes for it.  What was missing was the first half: `region-named` could already
narrow a name to an output, and a `(rule ...)` already passed its `:output` down, but a
binding had no way to say which screen it meant.

**The pair, not a syntax in the name.**  `:output` on `switch-workspace` and
`split-region` says which screen the `:region` is on: `(switch-workspace "code" :region
"left" :output "HDMI-A-1")`.  The obvious alternative was one region name with the output
in it -- "HDMI-A-1:left" -- and it is worse in both places that matter.  A region name is
a label a person chose, so a separator inside it either forbids that character or has to be
escaped, and the checker would have to split a string to say what is wrong instead of
naming the block and the regions in it.  A keyword is already checked by the schema, and
`(rule ... :region ... :output ...)` had settled the same question the same way (D162).

**With no region, the output is the target.**  `(switch-workspace "code" :output "HDMI-A-1")`
shows the group on that output's primary region.  A two-monitor file that divides one
screen into sides and leaves the other whole should not have to name a region to put a
group on the second, and "this monitor" is the thing the person means.  With neither key
the focused region is still the answer, so every existing binding is unchanged.
`output-designator` is the new seam: an output object or its name, case-insensitively, with
an error that lists the outputs when the name matches none -- the same shape
`region-designator` already had for regions.

**The checker knows both halves.**  A region reference used to be a name and a line.  It is
now a name, an output and a line, taken from the binding's or rule's own `:output`, and the
check has four cases.  When the file uses `(output ...)` blocks and the reference names one,
the region must be declared in *that* block, and a failure lists that block's regions rather
than every region in the file.  When it names an output the file does not describe, the
failure says so, because an output with no block keeps one region and that region has no
name.  When a block has only settings -- `(output "DP-1" :mode (1280 720))` is allowed --
its region has no name either, and the hint says to name the region in the block.  When the
file has no blocks at all, every output is divided by the one global tree and the old check
against the file's regions is what applies.  A file that declares no region section still
checks nothing, so a binding there resolves when it runs, as it always did.

**Hotplug is not re-done.**  The roadmap line said the second output "is not yet a place
windows are rendered", which stopped being true at D181 and D192.  The line is ticked with
the three decisions that built it, and what is left of the subject is the *next* line --
remembering a group's output across a hotplug, and a region tree in the state file -- plus
the live walk on a real second monitor, which is a harness rather than a test.

**The docs.**  §5.6's binding paragraph shows the pair and the output-alone form, says the
file's `(output ...)` blocks are what a pair is checked against, and notes that a
settings-only block gives its output one unnamed region.  The "What does not" list no
longer claims a region name cannot be qualified by output.  `docs/roadmap.md` ticks the
item with the decisions behind the hotplug half.

**Evidence.**  Two new tests: one reads a file with two output blocks and asserts that the
pair passes, that an output alone passes, that a rule's pair passes, that a region declared
only on another output is refused with exactly that output's names, that an output with no
block is refused with the described outputs, and that a settings-only block says to name a
region in it; the other is a running session with two outputs and two bindings, where
`Super+F1` switches HDMI's `main` to group 2 and leaves the first screen where it was, and
`Super+F2`, which names only an output, switches the first screen's primary region.  Suite:
43 suites / 1340 tests green; loads and purity green.

**Not in this slice.**  A key that moves a window to another output, a region designator
that is output-qualified in one string, `:output` on commands that take no region, and the
live walk on a second physical monitor.

**Superseded by D342.** The `:region` argument on bindings was removed; `:output` remains and pairs with a workspace name or positive number for `switch-workspace`, `move-window-to-workspace` and workspace rules.
