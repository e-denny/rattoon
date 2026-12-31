# D180 — Layers are configured by namespace, and their zones are the layout's

**The layer rules D179 left out, and the zones it did not honour.**  D166 landed the layer
shell and D179 made windows stop below a top panel, but a bar still drew over the window
area rather than shrinking it, and a client's choice of layer could not be corrected by the
configuration.  Both are policy, so both belong here: the protocol says which layers exist
and what an exclusive zone means; where a bar goes and what the rest of the screen may use
are the session's decisions.

**A layer rule is namespace to layer, matched first-wins.**  `(layer-rule :namespace
"waybar" :layer :top)` is checked like every other section -- a namespace and a layer, both
required, a duplicate refused, a suggestion for a misspelling -- and stored on the
compositor beside the window rules.  The framework grew `effective-layer (compositor
layer-surface)`, defaulting to the layer the client asked for; rattoon answers with its
rule's layer.  Stacking, the usable area and keyboard interactivity all read the effective
layer rather than the protocol's state, so a bar moved to the background stops being a
bar in every sense, and a reload arranges the layer surfaces again rather than waiting for
a commit.  The comparison is exact and case-sensitive: a namespace is the client's own
protocol identifier, not a label.

**The usable area is the region tree's root.**  `layer-usable-area` already subtracted
every mapped positive zone; the missing step was for the layout to know.  Rattoon's region
tree is now built and resized to that rectangle, so tiling, floating placement and the
cascade inherit it, and `sync-usable-area` resizes the tree only when the area changed.
The framework announces the area from an arrangement (`usable-area-changed`), which is the
only moment a zone can change, and rattoon's method rebuilds and lays out.  The cascade
default starts at the area's origin and wraps inside its size, so a new window is never
placed under a bar.  A fullscreen request configures the usable size and moves the node to
the area's origin, so the bar stays visible and the window's top row is not hidden under
it; a compositor that would rather give the client the whole output specialises the hook.
That is a policy choice, recorded as one.

**Landed.**  `cl-compositor-framework`: `effective-layer`, `usable-area-changed`, the
compositor's remembered area, the cascade and fullscreen arithmetic, and `layer-node-rank`
taking the compositor so a rule reaches stacking.  `rattoon`: the `(layer-rule ...)`
section (schema, check, duplicate rule, storage), `compositor-layer-rules`,
`layer-rule-layer`, the `effective-layer` method, `sync-usable-area`, and the
`usable-area-changed` method.  Ten tests are new: two framework tests (the area is
announced once per change; a cascade starts at the usable origin), one framework fullscreen
test (the configure asks for the usable size and the node sits at its origin), five config
tests (the section parses in order, needs both keys, validates the layer and refuses a
duplicate, and applying stores and removes it) and two rattoon tests (a rule decides the
effective layer; a bar's zone becomes the region tree's root).  The full suite is **39
suites and 1158 tests**, all passing; `check-loads.sh` and `purity-check.sh` stay green.

**Evidence, live.**  With an opaque `waybar` (height 30, `exclusive`) and
`scripts/subsurface-demo.sh` opening a 200x150 window: the bar reads #101010 at (400,8) and
(100,10), and the window's colour starts at (100,40) -- the zone moved the layout down by
30 pixels.  With `exclusive` off and `(layer-rule :namespace "waybar" :layer :background)`
in the configuration, (100,10) reads the window's colour, so the rule put the bar under the
window, while (400,8) still shows the bar where the window does not cover it.  Both runs
exited 0 with no protocol errors.

**What this does not do.**  A layer surface's own popup is still reordered when a later
arrangement re-stacks its parent (D179 says the same), because the layer shell exposes no
per-surface popup list to keep together.  Smart-hide bars, an `:exclusive` rule key and
per-output layer rules are not implemented; a rule cannot change a zone, only the layer.
The usable area is the compositor's one output, so with several outputs the zones would be
one output's -- multi-output rendering (D181) is the prerequisite, and it lands there.

**Amended by D342.** Exclusive zones reserve space that rattoon applies as the workspace area; the old region-tree root no longer exists.
