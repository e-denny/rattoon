# D169 — A named cursor is a request the pointer carries, not a surface

**Date:** 2026-12-05
**Status:** implemented (phase 6).
**Slice:** `cursor-shape-v1`, version 2

The protocol order after presentation-time put `cursor-shape-v1` next.  It is the modern
alternative to `wl_pointer.set_cursor`: the client names one of the CSS cursors and the
compositor draws its own picture, so a toolkit no longer has to ship a cursor surface for
an I-beam or a resize arrow.

**The state lives on the pointer, and a surface and a shape replace each other.**  A
manager hands a client a device for one `wl_pointer`; `set_shape` names a shape, and the
requested keyword is recorded on the pointer beside the cursor surface `set_cursor` names.
There is exactly one pointer image, so accepting either request clears the other.  A
surface and a shape can therefore be mixed in any order, and a later `set_cursor` goes back
to pixels without any extra state to reconcile.

**The two gates are the protocol's, not a policy choice.**  `set_shape` must name the
serial of the latest `wl_pointer.enter` sent to that pointer, and the pointer must be over a
surface belonging to the requesting client.  Neither failure is an error: the request is
ignored, the previous image stays, and the client may try again after the next enter.  The
shape value *is* validated first, because the protocol defines `invalid_shape` for a value
the device's version does not know; `dnd_ask` and `all_resize` are version 2, so a version-1
device naming 35 or 36 is refused rather than treated as a stale request.

**The manager and device destructors are the ordinary ones.**  Destroying the manager leaves
its devices alive and unlinks them from it.  Destroying a device leaves the cursor shape in
force, exactly as the XML says.  Destroying the *pointer* makes its devices inert rather
than destroying them: their ids remain legal and `set_shape` on one is ignored.  The tablet
half of the manager is refused with `invalid_object`, because this server implements no
tablet protocol and could not hand out a real tool.

**Drawing is a compositor answer, and the framework has a default.**  The server announces
`pointer-cursor-shape-changed` with the shape keyword; a compositor may ignore it or turn
it into its own art.  The framework draws 16x16 ASCII tables in `cf.backend.headless`:
distinct pictures for the arrow, I-beam, pointing hand, fist, crosshair, hourglass,
four-way arrow, not-allowed circle and the four resize arrows, with the remaining names
aliased to the nearest of those (the four edge resizes share two axis arrows, the diagonals
share two corner arrows, a context menu or drag alias falls back to the arrow).  Hotspots
are the shape's own: the arrow's corner, the hand's fingertip, the middle of an I-beam or a
resize arrow.  `sync-cursor-image` asks the scene for the focused client's shape each frame,
which is the same polling rule the client surface image already follows.

**The scene grew a third pointer picture.**  It already knew a client surface and a
compositor-owned image with an override flag; the named shape is a second compositor-drawn
picture, but one the client chose.  Precedence is the client's surface, then the client's
shape, then the compositor's own image, and `CURSOR-OVERRIDE-P` still puts the compositor's
gesture picture above both.  That is what lets rattoon show a resize arrow during a Super
drag and hand the pointer back to the client's I-beam when the gesture ends, without either
side overwriting the other's pixels.

**Not in this slice.**  The tablet-tool path, which needs a tablet protocol first.  Not every
one of the thirty-six names has unique art; the aliases are listed above and a compositor
with a cursor theme is expected to replace the default.  A moving cursor observed in a real
toolkit was not verified live: GTK and Qt bind this protocol on their own, but nothing here
can prove which shape they chose without a screenshot, so the test drives the protocol and
checks the rendered pixels instead.

**Landed.**  `cl-wayland-protocols` generates `cursor-shape-v1`.  `cl-wayland-server/src/cursor-shape.lisp`
holds the manager, the device, the shape enum, the serial and focus gates and the
`pointer-cursor-shape-changed` hook; `objects.lisp` holds the classes and the pointer's
enter serial, shape and device list.  `cl-compositor-framework/src/cursor-shape.lisp` holds
the tables and `cursor-shape-image`; the scene can store a named-shape picture and
`sync-cursor-image` keeps it current; `headless.lisp` advertises the global.  Twelve tests
cover the advertised version, device creation and linkage, the serial and focus gates, an
invalid shape, version gating, `set_cursor` replacing a shape, device and manager
destruction, inert devices after pointer release, `get_pointer` and tablet refusals, and a
real frame where an I-beam's white middle replaces the arrow's black corner.  The full
suite is 28 suites and 987 tests, all passing.
