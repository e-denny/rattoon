# D49 — Layout coordinates and device pixels are different spaces, and one number separates them

**Date:** 2026-11-26
**Status:** accepted
**Slice:** phase 2b, rendering (buffer scale, buffer transform)

The output scale question had been deferred since D29: `wl_compositor` v3 accepts
`set_buffer_scale` and `set_buffer_transform`, and drew them 1:1, "until the renderer
scales (2b)". The consequence was visible on the user's own output: Umbriel runs HDMI-A-1 at
scale 2, and a nested session inside it drew at scale 1 and let the parent upscale it, so
every glyph was doubled by a blit instead of drawn at the right density.

The trap is that two different numbers are called "scale". The *output* scale says how many
device pixels a layout coordinate occupies. A *client's* buffer scale says how many buffer
pixels that client drew per layout coordinate of its own surface, because it was told the
output's scale and drew at it. When they are equal the buffer maps 1:1 to the target, which
is the whole point of the protocol's buffer scale; when they differ (a scale-1 client on a
scale-2 output) the buffer is magnified.

**Decision.**

1. **The scene speaks layout coordinates; the target is device pixels; the conversion
   happens once per frame, in `scene-draw-list`.** Positions, sizes, hit tests, configure
   sizes, grabs, clamping and every policy stay layout. A node's width is the *layout* size
   of its surface: its buffer divided by its buffer scale, with the axes swapped for a
   quarter turn. `scene-scale` is the one number between the spaces.
2. **A client's buffer scale is divided out, and the output's scale multiplied in.**
   A buffer is drawn into `round(buffer-display-width * output-scale / buffer-scale)`
   device pixels, nearest-neighbour, so a client that drew at the output's scale is copied
   pixel for pixel rather than resampled.
3. **The eight `wl_output.transform` values are applied on top**, as pixman transforms
   mapping the destination rectangle back to the buffer. The matrices are derived from the
   protocol's own words ("90 degrees counter-clockwise"; the flipped family as "an initial
   flip around a vertical axis followed by rotation"), written out in `transform-matrix`,
   and checked twice: as numbers in `tests/unit/render.lisp`, and as rendered pixels of a
   real client's buffer in gate clause 19.
4. **The output advertises its scale**: `wl_output.scale` is the scene's scale and the mode
   is the layout size times it, so a well-behaved client draws at the right density.
5. **A nested session tells its parent the same scale** (`wl_surface.set_buffer_scale` on
   the parent surface) and sizes its parent buffers in device pixels. The layout size the
   parent configured it at is unchanged, so the window is the size it asked for and the
   pixels are the density it draws at.
6. **`cf:frame-pixel` reads layout coordinates and `cf:frame-pixel-device` reads device
   ones.** Every existing gate and test speaks layout, so they kept working unchanged at
   scale 1 and became meaningful at scale 2.

**Evidence.** `tests/unit/render.lisp`: `a-surfaces-layout-size-divides-out-its-buffer-scale`,
`a-buffer-node-is-hit-in-layout-coordinates` (a 64x32 buffer at scale 2 is a 32x16 window,
and a click past 32 misses it), `the-draw-list-turns-layout-into-device-pixels` (the same
window is 128x64 device on a scale-2 output and 64x32 when the client also drew at scale 2),
`a-transform-matrix-maps-destination-to-source` (all eight), and
`a-scale-two-output-draws-at-twice-the-size`. Gate clause 19 runs a real libwayland client
that decides its own `set_buffer_scale` and `set_buffer_transform`: at scale 1, on a scale-2
output (magnified to 128x64), at buffer scale 2 on a scale-2 output (1:1, 64x32), and with
transforms 90 and 180 -- four quadrants each, all landing where the rotation says. Its last
section starts a scale-2 nested session inside a scale-1 parent and checks that the parent's
server saw `buffer_scale 2`, a 200x160 buffer for a 100x80 layout, and the window drawn at
100x80 layout pixels.

**Consequences.** A nested session on a scale-2 output now draws text at its native density
-- the reason this slice was asked for. What it does not do: fractional scale
(`wp-fractional-scale` is phase 5), scaled *output* rotation (a per-surface rotation is what
is implemented; rotating the whole output is phase 4's scanout concern), or viewports
(`wp_viewport`), so a client that wants a non-integral scale still gets nearest-neighbour.
The cursor is drawn at 16x16 *layout* pixels, so it is 32x32 device pixels at scale 2: twice
the size a themed cursor would be, which is the "acceptable for now" the user named before
this slice and which phase 5's theme lookup replaces. The lesson: **a scale is a statement
about a space, so give the space a name and convert in exactly one place.**
