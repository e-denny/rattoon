# D177 — A sub-surface is a surface with a role and a commit rule

**The gap that kept third-party lock screens and toolkits out.**  `wl_subcompositor` was on
the list, unimplemented, while the framework grew decorations, popups and layer surfaces
around a single `wl_surface` per window.  A `wl_subsurface` is that surface's second role:
another surface, placed at a position inside it and stacked among its siblings, so a client
can compose a window out of several buffers -- a video plane beside its chrome, a bar's
popup, a lock screen's background -- instead of one buffer per window.

**The interface is small; the commit rule is the whole slice.**  A sub-surface that *behaves
as synchronized* -- its own mode is synchronized, or its parent behaves that way, applied
recursively -- does not apply its own commit.  It caches the state and the parent's commit is
the moment it becomes visible, which is what lets a client draw in step with the window
around it rather than a frame ahead.  This tree's `wl_surface` already had a pending/current
pair, so caching is a note rather than a copy: the child's pending state stays where it is,
and a flag says a commit is waiting.  `WL-SURFACE.COMMIT` consults
`SURFACE-COMMIT-CACHED-P` and either applies at once or caches; applying a cached commit is
`APPLY-SURFACE-COMMIT`, the same function a normal commit runs, so the compositor sees the
child's commit exactly as it sees any other -- damage, a node, a frame request, a
presentation answer.  Placement is the other double buffer: `set_position`, `place_above`
and `place_below` write *the parent's* pending state, so a parent surface keeps the pending
stacking orders and a pending position per child, seeded from the committed state when the
first request in a commit cycle writes them.  A new sub-surface is added at the parent's
commit for the same reason; `wl_subsurface.destroy` is immediate, as the protocol says.

**A desynchronized surface is not always free to apply.**  A desynchronized child of a
synchronized parent waits anyway, which is the recursion the spec spells out and the reason
`SURFACE-EFFECTIVELY-SYNCHRONIZED-P` walks the parent chain rather than reading one flag.
`set_desync` is immediate state and applies a commit that was waiting -- which is what
wlroots does -- unless a parent still holds the chain.  A synchronized child with no commit
of its own still has its own children's placement applied when the ancestor commits: that
state is part of the tree, not of a buffer.

**In the scene a sub-surface is a sibling node, gathered around its parent every frame.**
`surface-scene-node` is a buffer node throughout the framework -- grabs, hit testing, lock
and layer policy all compare it -- so a wrapper tree node per window would have been a
different, much larger change.  Instead each sub-surface gets its own node at the root, and
`sync-subsurface-nodes` runs once per frame exactly as `sync-popup-positions` does: it
places a child at its parent's position plus its committed offset, sets its visibility from
the parent's and from the protocol's mapping rule (a child is mapped only when its own
buffer and its parent's are), and reorders the run -- children below, the parent, children
above -- with `scene-order-nodes`.  That helper moves the children to the parent's place and
leaves the parent's node where the compositor put it, so a drag, a layout change or a click
to raise is untouched by a child being added.  A surface's content damage and frame
callbacks go through the ordinary commit hook when the parent's commit applies the child,
so a synchronized child's damage is not painted early and its callback does not fire for a
frame it was not in.

**Errors and teardown are the protocol's, not ours.**  `get_subsurface` refuses a surface
that already has a role or an existing sub-surface (`bad_surface`), and a parent that is the
surface itself or one of its descendants (`bad_parent`, through the same parent chain);
`place_above` and `place_below` refuse anything but the parent or another sibling, including
the sub-surface itself (`bad_surface`).  A destroyed `wl_subsurface` unmaps its surface
immediately; a destroyed parent detaches and unmaps its children, which keep their ids but
lose the role's effect; a destroyed child surface leaves the role object inert but
destroyable.  All three go through the existing teardown aggregator, which is why a node is
forgotten with the association rather than at the next unmapped commit.

**Landed.**  `cl-wayland-server/src/subcompositor.lisp` is the state machine, with the
commit hooks in `surface.lisp`; the framework's `headless.lisp` places and orders the nodes
and `scene.lisp` has `scene-order-nodes`; the client library has the eight requests and
`scripts/subsurface-demo.sh` is the consumer (a window with a child above or below it,
synchronized or not).  Seventeen tests are new: the commit rule, placement, destruction and
the two error codes -- a synchronized child waits for the parent, a desynchronized one does
not, a desynchronized child of a synchronized parent waits too, `set_desync` applies what
was waiting, a cached callback does not fire early, `set_position` and `place_below` /
`place_above` take effect at the parent's commit, a child is hidden with its parent, and the
protocol's refusals.  The full suite is **37 suites and 1133 tests**, all passing;
`check-loads.sh` and `purity-check.sh` stay green.

**Evidence, live.**  `wayland-info` binds the new global and reports `wl_subcompositor,
version 1`.  A headless rattoon with `scripts/subsurface-demo.sh --offset 40,30` drew a
200x150 window whose child surface was green at (45,35) inside the parent's colour; the same
command with `--place below` showed the parent's colour at that pixel instead, and both runs
exited 0.  The demo was written in this tree's own client library, which is what proves the
client side of the protocol rather than the server's own tests.

**What this does not do.**  It does not make swaylock run: swaylock 1.8.6 binds
`wl_compositor` at version 4 before it looks for `wl_subcompositor`, and this server still
offers version 3, so the next dependency is `damage_buffer`, not another sub-surface
feature.  The sub-surface path was exercised with this tree's demo client and with
`wayland-info`, not with a third-party client that uses sub-surfaces.  There is no
`wl_subsurface` refusal for a surface that is also a cursor image -- the role check looks at
shell roles and an existing sub-surface, not at the seat's pointer image -- and a roleless
surface that loses its sub-surface role falls back to the framework's origin placement,
which is the same answer a bare surface has always had.
