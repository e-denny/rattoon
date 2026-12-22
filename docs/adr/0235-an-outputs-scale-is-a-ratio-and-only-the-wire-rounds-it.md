# D235 — An output's scale is a ratio, and only the wire rounds it

**What was wrong.**  A 3840x2160 panel at scale 1 draws a desktop half the size a person
wants, and scale 2 is a third larger than the 1.5 that reads right.  `SET-OUTPUT-SCALE`
refused anything but a positive integer, and D170 had already said why: fractional-scale was
implemented per surface (clients hear 120ths), but "the framework's output scale is still an
integer, so a truly fractional *output* scale is not a configuration this slice can
produce".  That was true when it was written and stopped being acceptable when the panel was
the screen somebody used.

**The reference.**  Umbriel, on wlroots, keeps `wlr_output.scale` a `float` from
configuration to the scene.  Every node is placed in logical coordinates and multiplied by
the float during the frame, with `scale_length(len, offset, s) = round((offset+len)*s) -
round(offset*s)` so adjacent rectangles share an edge
(`types/scene/wlr_scene.c`).  The value becomes an integer only at the protocol edges:
`wl_output_send_scale` sends `ceil(output->scale)` (`types/output/output.c:39`), the 120ths
answer is the float times 120, the preferred buffer scale suggestion is
`ceil(scale)`, and logical output size is `ceil(physical / scale)`.  Ceil, not floor, is
the whole trick: a 1x buffer upscaled to 1.5 is blur, a 2x buffer downsampled to 1.5 is
sharp.

**The decision.**  The same contract, built here rather than borrowed (D1, D2).

1. **The scale is a positive rational** on the framework output and on rattoon's model:
   `3/2`, `1.5` and `"1.5"` are one value (`PARSE-SCALE-VALUE` rationalises a float).  No
   integer check survives in `cf:set-output-scale`, `rattoon:set-output-scale`,
   `--scale` or `configure-output`.
2. **One conversion, rounded once.**  The scene already multiplied layout by the scale and
   rounded (`SCALE-COORDINATE`, `SCALE-LENGTH`), the same rounding wlroots' scene applies to
   a coordinate; wlroots additionally makes a length offset-aware
   (`round((offset+len)*s) - round(offset*s)`), and this scene does not -- a position and a
   length are rounded independently, so two adjacent rectangles can overlap by one device
   pixel at a fractional scale but never leave a hairline gap.  The draw path needed no new
   arithmetic either way.  Device sizes that the ratio does not make whole round at the
   boundary that owns them: `OUTPUT-DEVICE-WIDTH`, the target a headless output builds, the
   card's mode in `SET-OUTPUT-MODE`, and the layout size derived from a mode --
   `ceil(device / scale)` -- so a screen one device pixel past a whole multiple still has a
   layout column for its last pixel.
3. **The wire is where it stops being a ratio.**  `wl_output.scale` carries
   `(ceiling scale)`, `wl_output.mode` carries the rounded device size, xdg-output keeps
   the layout rectangle, and `surface-preferred-scale` keeps answering
   `round(120 * scale)`, which for 3/2 is 180.  A client that cannot draw fractionally
   renders at 2x and is sampled down; one that can renders 1.5x through its viewport.
4. **A non-whole ratio is sampled bilinearly.**  `SCALE-FILTER` picks `:nearest` for an
   integer output scale and `:bilinear` for a fractional one; the scene applies it to
   client buffers, the cursor pictures and bitmaps, and `composite-bitmap` grew the
   filter argument to carry it (the pixman and GLES2 paths both already had one for
   `composite-buffer`).  Nearest at 2x-to-3/2 drops or duplicates rows; whole ratios stay
   pixel copies, so every existing integer-scale frame is unchanged.
5. **Text keeps its own resolution.**  `cf.text` takes the ratio as a Pango resolution
   (144 dpi at 3/2), so a title is real 1.5x glyphs rather than a 2x raster squeezed back;
   the bitmap fallback has whole-pixel cells, so it rasterises at `ceiling(scale)` and the
   scene draws the result smaller (the raster carries its own scale back).  A themed
   cursor picture likewise grew explicit source dimensions: a 24-pixel theme picture in a
   16-pixel layout box was already being sampled with the wrong stride on any scale above
   1, and fractional scale would have made that visible on every session with a theme.
6. **Screencopy rounds edges, not sizes.**  A capture's buffer is
   `round(right*scale) - round(left*scale)` per axis, and the copy's source origin is the
   same rounded edge, so a region on a fractional output neither leaves a sliver nor
   starts half a pixel away.
7. **Nested sessions stay whole.**  A nested session presents itself through its parent's
   `wl_surface`, whose buffer scale is an integer; a 3/2 inner output could not be
   described without the parent showing a window of the wrong size.  `START` rounds a
   requested fractional `--scale` for `:nested` and logs it, and `ADOPT-PARENT-SCALE` keeps
   taking the parent's integer (which for a 1.5 parent is its ceiling, 2 -- the parent
   downsamples it).
8. **A screen that comes back is laid out in layout coordinates.**  `LAYOUT-SIZE-FOR-MODE`
   is the one place a connector's device mode becomes a layout size, and every caller
   that has to ask uses it: a session's first screen, a scale being set, a screen added,
   and a connector returning from a VT switch or a cable.  That last one was the fourth
   copy of the arithmetic and the one that forgot the division, so it handed
   `CF:RESIZE-OUTPUT` -- which speaks layout coordinates -- the mode itself: a 3840x2160
   panel at 3/2 laid out 3840x2160 and drew a 5760x3240 desktop into a 3840x2160 screen.
   What a person saw was the top-left two thirds of a desktop one and a half times too
   large: the bar's right-hand end and every frame's right and bottom border off the
   screen, and keys that worked -- the binding table was intact and fired -- changing
   nothing visible.  D170's "fractional *output* scale is not a configuration this
slice can produce", and the PLAN/roadmap lines that listed fractional output scale as open.
The per-surface half -- 120ths, notification, viewporter -- is unchanged and is what makes
this useful to a toolkit.

**Evidence.**  `wayland.test.render` gains
`a-fractional-scale-is-one-number-from-layout-to-device` (3/2 layout-to-device pixel
positions, scene scale, target size) and
`a-scale-that-does-not-multiply-out-to-whole-pixels-is-rounded` (1001 layout pixels at 3/2
is a 1502-pixel target); `wayland.test.output-protocols` pins the three answers from one
number -- mode 1200x900 for an 800x600 layout, `wl_output.scale` 2, preferred_scale 180;
`wayland.test.text` pins the bitmap path's next-whole-scale raster drawn at 1.5 and the
shaped path's fractional resolution; `wayland.test.screencopy` pins a 3/2 output's device
buffer and its rounded region edges; `wayland.test.rattoon` pins `1.5` stored as 3/2, the
unchanged layout with a 600x450 target, that 0, -2 and `"big"` are refused with the old
scale intact, and `LAYOUT-SIZE-FOR-MODE`: 3840x2160 at 3/2 is 2560x1440, the same panel at
2 is 1920x1080, and 1001x667 at 3/2 is 668x445 -- the round *up* a screen one pixel past
a whole multiple needs.

The returning-connector defect was found on the live DRM session, not in a test: the
session's own model said `(3840 2160 3/2)`, its framework output `(3840 2160 3/2)` and
its scanout `3840x2160`, so the scene was drawing 5760x3240 into the panel.  Resizing the
framework output to the layout size through the eval socket -- 2560x1440, then
`SYNC-OUTPUT-SIZE` and `RELAYOUT-OUTPUTS` -- put the model, the framework output and the
scene scale back in agreement at 2560x1440 by 3/2, which is the same sequence the fixed
branch performs on the next switch back.  Suite: 43 suites / 1302 tests green.
