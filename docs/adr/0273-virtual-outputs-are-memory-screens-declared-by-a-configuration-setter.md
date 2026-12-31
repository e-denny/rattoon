# D273 — Virtual outputs are memory screens, declared by a configuration setter

**Context.**  Phase 7's remaining output work included virtual outputs: a screen that
can be placed, split, target by rules and captured, but is not a connector on a card.
The framework already knew how to add an output of memory (`add-output-global` and
`make-headless-output`), and rattoon's model already added a second output through
`add-output`; what was missing was a word in the configuration and control surface
that says "make me a virtual screen" without pretending it is a cable, and a way to
take one away that does not refuse a physical output or survive a reload as a
duplicate.  A configuration file is evaluated again on every reload, so a setter
that appended a screen every time it was called would make a reload grow the
session by one screen.

**Decision.**  Add `ADD-VIRTUAL-OUTPUT` and `REMOVE-VIRTUAL-OUTPUT` to rattoon and
re-export them from `RATTOON.CONFIG`, and mark such outputs on the model with
`OUTPUT-VIRTUAL-P`.

`ADD-VIRTUAL-OUTPUT` takes `:name` (default the first free `virtual-N`), `:width`,
`:height`, `:mode` (`"WIDTHxHEIGHT"` or a pair), `:scale` (integer or fractional),
`:workspace-count`, `:grouping`, `:lifecycle` and `:minimum`.  It builds an ordinary
framework output into memory -- a target, a `wl_output` global, a position and a
usable area -- then a `RATTOON-OUTPUT` with its own region tree and groups, applies
the configuration's region definitions for that name and restores any windows
remembered under it.  The call is idempotent by name: calling it for an existing
virtual output resizes or rescales that output rather than adding a second one, and a
name belonging to a physical output (a connector's screen or the compositor's own) is
refused.  `REMOVE-VIRTUAL-OUTPUT` takes a name or the object, refuses a physical
output and otherwise delegates to `REMOVE-OUTPUT`, so its windows are filed onto the
first screen and the remembered arrangement can come back if the name is added
again.

`ADD-OUTPUT` also starts copying the framework output's scale into the model output;
it constructed the model with the default scale 1 before, which a virtual output
configured with a fractional scale exposed at once.

**Consequences.**  A configuration can declare a virtual screen with
`(add-virtual-output :name "virt-1" :mode "640x480" :scale 2)` and define regions on
it like any other output; a reload updates it instead of duplicating it; a REPL or
the eval channel can add and remove one while the session runs, and clients receive
the ordinary `wl_output` global and geometry events for it.  Known limits: a reload
that drops the declaration leaves the virtual output in place (the setter is
imperative, like `add-output`, not a reconciled schema), there is no command-line
flag that creates one at start, and a virtual output has no mode restrictions because
it has no connector to ask.

**Evidence.**  `wayland.test.rattoon` gains `a-virtual-output-is-a-memory-screen-of-its-own`,
`adding-a-virtual-output-twice-updates-it` and `a-physical-output-is-not-a-virtual-one`;
`wayland.test.config` gains `a-virtual-output-is-configured-like-a-screen`, which
loads a file that declares one with a mode, scale, region and groups, reloads it with
a different mode and checks there is still one virtual screen.  The rattoon and config
suites report 335 tests, 0 failed.

**Amended by D342.** Virtual outputs still get their own workspaces and remembered windows; the region-tree/group vocabulary is now workspace declarations and dynamic defaults.
