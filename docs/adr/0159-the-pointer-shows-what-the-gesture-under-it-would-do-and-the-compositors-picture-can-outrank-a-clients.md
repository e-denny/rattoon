# D159 — The pointer shows what the gesture under it would do, and the compositor's picture can outrank a client's

**Date:** 2026-12-03
**Status:** implemented and tested (**845 tests, 0 failed** overall; 8 new: six on the shape a
position asks for and two on the cursor plane's view of the image).
**Slice:** a resize cursor over a boundary and a floating window's edge, the first of the
candidates the session's handoff recorded

A boundary drag required the user to know, from memory, that a line exists five pixels either
side of a spot and that Super enables it.  The pointer said nothing: over a split it was the
client's cursor or the session's arrow.  The gesture is the compositor's, so the picture of it
is too.

**A shape is chosen from the same hit test the press uses.**  `CURSOR-SHAPE-AT` asks
`FLOATING-FRAME-AT` and `BOUNDARY-AT` -- the functions that decide whether a press grabs
something -- so the arrow cannot promise a gesture at a place the press would not perform.  A
vertical line and a horizontal one are `:EW` and `:NS`; a floating window's corner is the
diagonal its drag grows the window along, its edge is the axis, and its body is a four-way
move arrow.  The shapes are 16 x 16 ASCII tables turned into premultiplied ARGB8888 once, with
the hotspot at the middle of the box because a double arrow is centred on the pointer; the
plain arrow stays the framework's, pointing with its corner.

**A shape is shown only while the gesture would happen.**  The drag needs Super (D150, D158),
so a hover without the modifier is the arrow: a resize cursor there would promise a press that
the client receives.  A drag in flight keeps its shape even if the modifier is let go, because
the grab owns the pointer; when the grab ends the shape is re-asked, since the release never
reaches `ON-POINTER-BUTTON`.  Pressing or releasing the modifier while the pointer rests does
not change the picture -- the shape follows the next motion, which is the event a person
produces before pressing anyway.

**Three framework additions were needed, and each is a general capability.**  A cursor image
the compositor owns must be replaceable, so `SET-SCENE-CURSOR-IMAGE` swaps the pixels in place
and has its own hotspot slot, because the built-in arrow's corner and a resize arrow's centre
are different anchors.  A client's cursor image is a *statement about the client's content*
(an I-beam over text), not about a gesture only the compositor knows, so the scene gained
`SCENE-CURSOR-OVERRIDE-P`: while it is true the compositor's image is drawn and the client's
is not.  And a policy needs to hear a motion without a grab -- there was only
`ON-POINTER-BUTTON` -- so `ON-POINTER-MOTION` is the motion counterpart, called before the
seat hears anything so the picture and the press agree.  The VT cursor plane reads the same
three facts (`VT-CURSOR-IMAGE`), so a real card draws the resize arrow too rather than only
the software path doing so.

**A symbol in an export list is not an import.**  The first version added `#:on-pointer-motion`
to the `#:cf` package's `:export` list only.  `CF` imports its headless names explicitly, so
that line interned a *fresh* `CF:ON-POINTER-MOTION`, the method specialised on the new symbol,
and the framework's call went to its own -- everything compiled, nothing was ever called.
Adding it to the `:import-from` list was the fix.  The lesson is the general one: in a package
that imports rather than uses, a name has to be in both lists, and a method that silently never
runs is the failure mode.

**Not done.**  No `cursor-shape-v1`, so a client cannot ask for the arrow to change over its
own widgets (and a client's own `wl_pointer.set_cursor` is still overridden by the compositor's
shape while Super is held, which is deliberate but means the client's I-beam disappears there);
no themed or Xcursor images, no per-shape size setting, and no HiDPI-specific artwork -- the
16 x 16 image is drawn at the output scale like the arrow, so at scale 2 it is a nearest-
neighbour 32 x 32; the shape does not change when the modifier is pressed without motion; there
is no resize cursor over a *tiled* frame's edge because there is no gesture there; and nothing
has been tried with a real pointer, a real theme or a card whose cursor plane draws it.
