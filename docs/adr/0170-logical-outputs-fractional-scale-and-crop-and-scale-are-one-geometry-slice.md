# D170 — Logical outputs, fractional scale and crop-and-scale are one geometry slice

**Date:** 2026-12-05
**Status:** implemented (phase 6).
**Slice:** `xdg-output` v3, `fractional-scale` v1, `viewporter` v1, and output announcement

The protocol order put hotplug and the three scaling protocols together, and they are
one slice because they answer one question from three sides: what rectangle does a
surface or an output occupy, and at what density?  `xdg-output` describes an output's
logical rectangle, `fractional-scale` tells a surface what density to draw at, and
`viewporter` makes a buffer's pixels fit a surface size that its dimensions no longer
determine.  A fractional-scale client uses the last two together, which is why neither
is very useful alone.

**xdg-output is what wl_output cannot say.**  `wl_output` reports the pins and the mode;
where that output sits and how large it is in layout coordinates is `xdg-output`'s job.
The server keeps NAME, DESCRIPTION and the logical rectangle on the `wl_output`
resource, and the manager sends `logical_position`, `logical_size`, `name` and
`description` when an object is made and after a change.  Version 3 is advertised and
implemented as the spec asks: the properties end with `wl_output.done`, not the
deprecated `xdg_output.done`, while a version-1 or version-2 object gets its own done.
Name is sent once; description is re-sent when it may have changed.  A resize updates
the logical size, and `NOTIFY-XDG-OUTPUT-CHANGED` is the compositor's call to do it.

**Hotplug is the protocol half, and only that half.**  `cf:add-output-global` registers a
second `wl_output` with its own logical position and size, and `cf:remove-output-global`
withdraws it, so clients see `wl_registry.global` and `global_remove` exactly as a
hotplug produces them.  A client that bound the output keeps its resource, as Wayland
says.  What this compositor still does not do is *render* a second output: the framework
has one scene and one target, so the second output is describeable but no window is
placed on it.  Multi-output rendering and per-output scenes remain the roadmap's
separate item.  The limit is deliberate: a protocol-level hotplug that moves windows
would need the scene and region model first, and pretending otherwise would be worse
than saying what is missing.

**Fractional scale is an answer in 120ths.**  A manager makes one object per surface;
`preferred_scale` carries the density times 120 (240 for 2x), sent at creation and again
through `NOTIFY-FRACTIONAL-SCALE-CHANGED`.  `SURFACE-PREFERRED-SCALE` is the compositor
hook; the framework answers from its output scale.  The framework's output scale is
still an integer, so a truly fractional *output* scale is not a configuration this
slice can produce; the protocol, the per-surface answer and the notification are real,
and a later fractional output scale will use them unchanged.  A client that receives
1.5 uses `viewporter` to present a 1.5x buffer at the 1x surface size.

**Viewporter's state is double-buffered and its errors are at commit.**  `set_source` and
`set_destination` write pending state; the next `wl_surface.commit` validates and applies
it.  The pending copy is seeded from the committed copy once per commit cycle, so setting
only the source leaves the destination in force and vice versa.  Request-time checks are
the ones that need nothing else: a non-positive size or negative coordinate is
`bad_value`.  Commit-time checks need the new buffer: a fractional source with no
destination is `bad_size`, and a source outside the buffer's display area is
`out_of_buffer`.  A destroyed surface makes the object inert (`no_surface`); a second
object for one surface is `viewport_exists`; destroying the viewport removes the state at
the next commit, as the XML asks.

**Rendering a crop needs no renderer change.**  Cropping by source rectangle is the same
linear map as scaling the whole buffer, seen from the other end: the item draws the whole
buffer into an expanded destination rectangle and the scene clips it to the viewport's
destination.  That works through the existing pixman and GLES2 scale/transform path,
including rotated and buffer-scaled buffers, and it keeps damage and opaque rectangles in
the destination's coordinates.  The scene now carries a per-item viewport clip, intersected
with the opaque and damage clips it already computes.  A destination with no source is the
ordinary scale path; a source with no destination is a crop at 1:1.

**What this slice does not claim.**  One output is rendered, so a second advertised output
is a description rather than a place a window can live.  Fractional *output* scale is an
integer in the framework today.  `xdg-output` describes only the output resources the
framework tracks as primary across a resize; an extra output keeps the geometry it was
announced with.  The tablet path and `wl_output` scale changes are later.  No real
toolkit was driven live for this slice; the tests use raw clients and rendered pixels.

**Landed.**  `cl-wayland-protocols` generates `xdg-output-unstable-v1`,
`fractional-scale-v1` and `viewporter`.  `cl-wayland-server/src/xdg-output.lisp`,
`fractional-scale.lisp` and `viewporter.lisp` hold the state machines; `objects.lisp`
holds the output's logical slots, the surface's viewport and fractional-scale slots, and
the new classes; `surface.lisp` adds `surface-viewport-commit`; the surface teardown
aggregator clears the new objects.  The framework sets output slots, advertises the three
globals, updates outputs on resize, answers `surface-preferred-scale`, and implements
`add-output-global`/`remove-output-global`; the scene reads viewport geometry and clips a
cropped item.  Twenty tests cover xdg-output at v3 and v2, a resize, manager destruction,
adding and removing an output, fractional scale at 240ths, duplicate refusal,
re-announcement and manager destruction, and viewporter geometry, crops, unstaging,
destroy-at-commit, manager/device lifetime and all five error paths, with pixel checks.
The full suite is 30 suites and 1007 tests, all passing.
