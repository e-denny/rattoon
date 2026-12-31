# D154 — A binding may name a region, a group and a delta, so the split screen and the columns are keys

**Date:** 2026-12-03
**Status:** implemented and tested (**796 tests, 0 failed** overall; 5 new: three in the config
suite, two on a live headless compositor).
**Slice:** the argument types D153 left out, and the commands they unlock

D153 made an action form carry keyword arguments and then recorded what a key still could
not say: a region, a group, a delta.  Those three turn out to be one piece of work, because
each is an argument a key holds as data and the model needs as an object or a number:
a region name resolves to a leaf, a group name to a workspace, and a delta is just a
number the command clamps.

**Names resolve when the command runs, not when the file is read.**  `REGION-DESIGNATOR`
takes a region or a name and answers a leaf, searching every output by name; a name with no
region behind it is an error that lists the names there are.  `GROUP-DESIGNATOR` does the
same for a group in the focused region.  That is why the closure APPLY-CONFIG builds needs
no type information: the string travels as a string and the command resolves it against the
session that is running when the key is pressed.  A file that declared its regions is
checked against them when it is read -- `(switch-workspace "2" :region :rght)` is a typo the
checker catches with the closest name -- and a file with no region section leaves the name
to resolve at run time, which is the only honest answer when the session may have made the
region another way.

**`SWITCH-WORKSPACE` moves its selector into a keyword.**  D153 made `SPLIT-REGION` take
`:REGION`; this does the same for the switch, so `(switch-workspace "code" :region :left)`
is a binding that shows the group called code on the left of a split.  That is the second
signature change in two decisions, and the reason is the same both times: the one thing a
command must be told is its target, and everything that says *where* is a keyword, because a
key cannot supply an object positionally.  The call sites in the tests and the default
bindings moved with it; the REPL form is `(switch-workspace "2" :compositor session)`.

**A delta is a non-zero number, and each command clamps it.**  `DELTA` is the type: any real
number, not zero, within a sane magnitude.  What it means is the command's: a master ratio
steps by 0.05 and is clamped to the 0.1-0.9 the layout accepts; a column width steps by
pixels and is clamped to a tenth of the region and the region.  So a binding cannot put a
model into a state a configuration could not ask for, and there is no second range per
command in the schema.

**Two commands, and they are binding-shaped.**  `RESIZE-COLUMN DELTA` wraps
`ADJUST-COLUMN-WIDTH` with the focused group defaulted, and `ADJUST-MASTER-RATIO DELTA` is
new; both write the group's own setting (D148, D152) and re-lay the screen out.  `:GROUP` on
either names a group in the focused region, because a binding that says "the code group"
means the one on the screen it is typing in.  The model keeps its own functions
(`ADJUST-COLUMN-WIDTH` still takes a group and a delta) because a REPL call knows which
group it means and should not have to spell out what the focus already says.

**Not done.**  No way to name a client or an overview entry, so `assign-client`, `move-client`
and the overview's commands stay REPL calls; `:GROUP` is only the focused region's, so a
group on the other side of a split needs the REPL; no `:OUTPUT` argument type while there is
one manual output in practice; and a region name in a file with no region sections is not
checked, by the argument above rather than by oversight.

**Amended by D342.** The region argument was removed; a workspace selector accepts an object, name, positive number, `:next` or `:previous`, and the delta argument remains.
