# D252 — Curves, per-event animation tables, node scale and elastic drag physics

**Context.**  D251 gave the tree a small easing vocabulary and two transitions, and
named what it left for phase 7: scale transforms, animated borders, layout/scroll
transitions and the rest of the effects list.  The reference for the daily-driver
desktop is umbriel's `[animation]` section: a master switch and default timing with
one table per event, Bézier and spring curves plus named ones, styles for window
open/close, independent move and resize timelines, focus border/opacity/unfocused-dim
transitions, scratchpad and dialog backdrops, layer fades, and an elastic-sheet
physics drag with clamped tuning keys.

**The decision.**

1. **Curves are resolved values, not keywords alone.**  `resolve-animation-curve`
   accepts the built-in names (`:linear`, `:ease`, `:ease-in`, `:ease-out`,
   `:ease-in-out`, the existing cubic/quad keywords, `:snappy`, `:bounce`, `:elastic`),
   a cubic Bézier as four numbers or a comma-separated string, a spring as
   `(:spring damping stiffness)` or `"spring:damping,stiffness"`, a function, or a
   name registered with `DEFINE-CURVE`.  A spring is evaluated analytically as a
   damped harmonic oscillator and chooses its own settle duration; a duration curve is
   clamped to 0..1 and read at the event's duration.  `SET-ANIMATIONS` keeps the old
   `:workspace-duration`, `:overview-duration` and `:easing` spellings alongside the
   master `:enabled`/`:duration`/`:curve` and the fourteen event tables; an event's
   disabled state, duration, curve, style, scale, dim, blur, physics and drag tuning
   are validated (tuning keys are clamped with a logged diagnostic, as umbriel does),
   and `BEGIN-CONFIGURATION` resets the tables and clears custom curve names.  A
   reload is not a reset of named curves the image holds beyond that, since code is
   redefined rather than unloaded (D140).  The built-in durations stay zero, so a
   session that configures nothing animates exactly as it did before.
2. **Scale is a scene-node transform.**  Every `scene-node` gains `node-scale-x` and
   `node-scale-y`, inherited through a tree node and applied in `collect-draw-items`
   to the node's rectangle, bitmap, text raster and descendant positions; hit testing
   divides the point back through the same scale.  No renderer primitive changed: a
   client's buffer is drawn into the scaled destination rectangle, so an animating
   frame stretches the latest frame the client committed and its title bar scales with
   it.  A scaled buffer's opaque regions are dropped and its damage conservatively
   covers the whole item, because a resampled surface does not hide or damage exactly
   its old rectangle.
3. **The event tables drive real transitions, through one capture-and-restore seam.**
   Motion captures each node's layout position, scale and opacity, applies a
   rectangle-to-rectangle transform and opacity on each tick, and restores the
   captured values on finish or cancellation.  Windows in and out honour
   `:popin`/`:zoom`/`:slide`/`:fade`/`:none` and `:scale`; out keeps the closing
   window's client node and chrome across the framework's `on-surface-pruned` hook
   (new in `cf.backend.headless`) and removes them when the timeline ends.  Layout
   changes run move and resize as separate timelines, starting from the rectangle the
   frame was last drawn at rather than the model's new one; a pointer grab suppresses
   layout animation so the drag itself is the motion.  Minimize shrinks and fades
   toward the bottom centre of the region and restore plays the same timeline back.
   Focus changes animate the border colour, a rule's `:opacity` and the unfocused
   shade (`:dim-unfocused`, a rect node placed between a client and its border only
   while it is needed); the scratchpad draws a full-region dim/blur backdrop;
   parented toplevels shade their parent while attached (`:dialogs`); layer surfaces
   fade in (`:layers`).  Workspace `:slide` shifts the outgoing and incoming groups
   by one region width; `:reveal` crossfades because this tree has no output-wide
   shader pass.  The overview's `:workspace-curve` animates its selection ring
   between tiles.  `:effect` is accepted so a configuration copied from umbriel
   parses, but there is no effect/shader registry behind it and it draws nothing.
4. **Drag physics is an elastic lattice over snapshot tiles.**  With
   `:windows-drag :physics t` and the master switch on, a floating-window move grab
   takes a snapshot of the window content, splits it into a 4x3 grid of snapshot
   nodes placed under the frame's border, and hides the live client node.  A 5x4
   lattice anchored to the frame's rest rectangle is pinned at the point under the
   pointer; pointer motion loads the other points with an impulse opposite to the
   motion, and each tick integrates stiffness (rest spring), coupling (neighbour
   average) and damping, capping displacement at `:max-displacement-px`.  Tiles are
   placed and scaled from the displaced corners, so the content bends and trails
   the pointer; releasing settles the lattice back to rest (a rendering gap longer
   than `:settle-after-pause-s` snaps it to rest instead), after which the tiles are
   removed and the live client node shown again.  `:pointer-response 0` keeps the
   window rigid.  This is a deformation of the window's own content; a full mesh
   warp and a shadow that follows every lattice point remain for a shader/renderer
   pass.

**Consequences.**  A configuration can write the full animation section in Lisp:
per-event curves, springs, styles, dims and drag tuning, with the shipped
`rattoon/config/init.lisp` as a desktop starting point.  `DEFINE-CURVE` makes a shared
curve a name, and springs get their own duration without a duration being chosen by
the author.  Every existing test keeps its instant pixels and timings because the
built-in durations remain zero and the shipped configuration is what turns motion on.
The scene now has a per-node scale transform that other overlays can use, the
framework has one closing hook, and the animation clock, workspace transitions and
overview motion continue to use the same list and timer.  Custom animation effects
(shader presets), true output-wide reveal shaders, a mesh-warped window shadow and
rounded client clipping are not implemented; the accepted `:effect` key has no
renderer behind it.

**Evidence.**  `wayland.test.rattoon` gains eleven tests covering curve resolution
and named registration, per-event settings and clamped drag tuning, popin opening at
half scale and full opacity, move and resize timelines (including the frame stretch
when resizing), unfocused shading and its focus fade, rule opacity, minimize and
restore, closing fade with node takeover, the scratchpad dim/blur backdrop, workspace
slide/reveal configuration, overview workspace-curve navigation, and a physics drag
that creates deformed tiles and settles back to the live client node.  The full suite
reports 43 suites, 1348 tests, 0 failed, 0 skipped; the rattoon suite alone has 294 tests.
