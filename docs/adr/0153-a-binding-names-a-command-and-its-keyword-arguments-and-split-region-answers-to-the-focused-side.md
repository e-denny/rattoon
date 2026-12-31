# D153 — A binding names a command and its keyword arguments, and split-region answers to the focused side

**Date:** 2026-12-03
**Status:** implemented and tested (**791 tests, 0 failed** overall; 6 new: five in the config
suite and one that presses a configured key on a live headless compositor).
**Slice:** the command surface a configuration can reach

The model's commands take keyword arguments -- `FOCUS-WINDOW :direction`, `ROTATE-FRAME
:direction`, `SPLIT-REGION :direction :ratio` -- and the binding dialect could only pass
positional ones, so the tabs, the frame rotation and the split were reachable from the REPL
and not from a key.  The choice was between a wrapper function per command and letting the
action form carry keywords.  Wrappers would double the surface and drift from the real
signatures; the form is data either way, so the checker was taught the same thing the
functions already say.

**A command form is `(COMMAND ARGUMENT... :KEY VALUE ...)`.**  Each entry in
`*COMMAND-SCHEMA*` now declares its positional arguments and its keys with the type each
value must have, using the vocabulary a section uses: `:direction` is `:next`/`:previous`
for a focus or a tab command and `:row`/`:column` for `split-region`, `:ratio` is a number
from 0.1 to 0.9, `:grouping` is `:desktops`/`:tags`.  An unknown key names the closest one,
an odd list is "a key with no value", and a command that takes no keys refuses them, so
`(switch-workspace "1" :direction :next)` is refused rather than silently ignored.  The
closure APPLY-CONFIG builds is `(apply function (append arguments keys))`, which is the same
call a REPL makes.

**`SPLIT-REGION` puts its region in a keyword.**  It took `REGION` as a required positional,
which a binding cannot supply -- a key does not know a region object -- so it is now
`:REGION`, defaulting to the focused one, with `:COMPOSITOR` alongside it as the other
commands have.  That is also the shape the documentation has been showing as the intended
binding since D146, and it makes "split this screen" a key with no object in it.  It is an
API change, and the call sites in the tests moved with it; the REPL form is now
`(split-region :direction :row :ratio 0.5)`.

**What a key can reach, and what it cannot.**  `quit`, `switch-workspace`,
`focus-next-window`, `focus-previous-window`, `focus-window`, `rotate-frame`,
`split-region` and `end-grab`.  The rest of the exported surface still needs a REPL because
its arguments are objects or entries: `overview-select` takes an entry, `assign-client` and
`move-client` take a client, `region-add-group` takes a region, `adjust-column-width` takes
a group and a delta.  A name for a region, a group and a client would make several of those
bindable at once, and a numeric delta would make the two resize commands bindable; those are
argument types the schema does not have yet, so they are next rather than invented here.

**Not done.**  No argument type for a region or a group, so a key cannot name the other
side of a split -- `(split-region :region ...)` and a region-qualified `switch-workspace`
remain REPL-only; no numeric delta type, so `adjust-column-width` and a master-ratio nudge
have no binding; the overview's commands take entries and stay out of the schema; and a
binding cannot pass `:compositor`, which is deliberate: the running image is the session.

**Amended by D342.** Command forms still take positional and keyword arguments; `split-region` was removed with regions and splits.
