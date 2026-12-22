# D181 — Several outputs, one scene

**The prerequisite every recent limit named.**  D170 added xdg-output, fractional scale and
hotplug *protocol* state, and then every slice since said the same thing in a different
place: a second output was a rectangle clients could describe and nothing was drawn into
it.  Screen capture answered `failed` for it, an exclusive zone was the whole compositor's,
a fullscreen request ignored the output it named, and `wl_surface.enter` named one output
because there was one.  Multi-output rendering is the slice that makes the second output a
place windows are on.

**The scene stays one tree; an output is a view of it.**  The alternative -- a scene per
output -- would have meant every node position, every policy and every hit test learning an
output, and 98 call sites that ask for "the scene".  Instead the compositor keeps one tree
in one **layout space** that is the union of the outputs' rectangles, exactly the space
xdg-output already describes, and each output draws the part of it inside its own rectangle
at its own scale.  `scene-draw-list` grew `:origin-x`, `:origin-y` and `:clip`: the first
two subtract the output's position before the item is built, the third drops everything
outside the output's device rectangle.  Translation shifts every rectangle an item carries
-- its own, its surface origin, its opaque regions, its content damage and a viewport's
destination -- because moving only x and y leaves damage and occlusion behind in the old
place.  One order of the same list still serves both the damage diff and the draw, which is
the property D74 was built on.

**An output is now an object with its own target, damage history and zones.**  A
`headless-output` holds the logical rectangle and position, the scale, the render target,
the previous draw list, the frame history, the damage scratch region, the usable area and
the cascade.  `compositor-width`, `compositor-target`, `compositor-last-items` and friends
are now the *primary* output's, so single-output code -- the backends, the frame readback,
every existing test -- keeps meaning what it meant.  Each frame draws every output in turn,
each diffed against the list *it* drew last: moving a window on the second output repaints
that output and provably nothing on the first.  A surface that straddles two outputs is
drawn on both and still gets one buffer release and one frame callback, because those are
answers to a client and not per output.

**What belongs to an output.**  A window is placed on the output under the pointer, at
default; it keeps that output, and its cascade, its scale and its frame come from it.  A
layer surface belongs to the output its client named (or the one under the pointer), so an
exclusive zone shrinks *that* output and no other, and `layer-usable-area` takes an output
and returns coordinates in the shared space.  A fullscreen request now uses the output it
names, configuring that output's usable size and moving the node to its usable origin.  A
screen capture reads the target of the output it names, so the second output's pixels are
its own.  Lock surfaces already covered one output each in the protocol layer; they are now
placed at their output's origin and the pointer goes to the lock surface of the output it
is over.  `wl_surface.enter`/`leave` are computed per frame from the outputs a surface's
pixels reach, so a client that spans two outputs is told so.

**Backends with one physical output keep one.**  The frame preparer, presenter and repairer
are the primary output's seam -- a nested parent buffer, a VT's pair of scanout buffers --
and are called once.  A second output on such a backend draws the part the framework owns.
Wiring a second connector to a real card is DRM work and not this decision.

**Landed.**  `cl-compositor-framework`: the `headless-output` class and its accessors, the
per-output frame loop (`render-output-frame`), `frame-damage` taking an output, the
translated and clipped draw list, per-output usable areas and `usable-area-changed`
carrying the output, per-output fullscreen, screencopy and session-lock geometry,
output-aware `enter-surface`/`surface-outputs`/`surface-reaches-output-p`, placement under
the pointer, per-output clamping and cascade, `add-output-global` now making a real
rendering output (`make-headless-output`) and `remove-output-global` moving its windows to
the primary one.  `rattoon`: one `rattoon-output` per framework output at that output's
position, `sync-usable-area` and `sync-output-size` per output, and `add-output` /
`remove-output` as the control surface a hotplug will use.  Thirteen tests are new: ten in
a new `multi-output` suite (the translated and clipped draw list, each output drawing only
its own part, a scale-2 output drawing at its own scale, a frame on one output being that
output's damage, which outputs a surface reaches and is told about, an exclusive zone being
one output's, fullscreen filling the output it names, a window mapping under the pointer,
and removing an output moving its windows) plus three that changed with the contract (a
second output is now captured from its own frame, an output with no target still fails,
and rattoon's second output gets its own regions, groups and place).  The full suite is
**40 suites and 1170 tests**, all passing; `check-loads.sh` and `purity-check.sh` stay
green.

**What this does not do.**  No DRM or VT session drives two connectors yet: the framework
renders several outputs, but a backend still hands the compositor one target.  Per-output
layer *rules* (a rule that applies to one output only), smart-hide bars and an `:exclusive`
rule key are not implemented; a namespace rule applies wherever the surface is.  The pointer
is one pointer in the shared space, and clamping for a grab is the bounding box of the
outputs, so a gap between two outputs is a place a drag can be in.  Window rules can name an
output but nothing moves a window between outputs yet, and fullscreen policy is still the
usable area rather than the whole output.
