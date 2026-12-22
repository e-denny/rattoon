# D224 — A frame's border is over its client, and a client's shadow is clipped

**What changed.**  D223 placed each client by its window geometry, and the window then
filled its frame's content rectangle -- but the client's *buffer* is larger than its
window: a client-side decoration paints a shadow around the window it declared.  With
the buffer drawn whole, the shadow covered the frame's border (so the window looked a
pixel or two too large and the border looked eaten), and it spilled outside the frame
onto the gap and the neighbouring window.  The frame's border was also drawn *beneath*
its client, so the client's square bottom corners sat over the border's rounded ones:
the content rectangle is square, the border ring is not.

**Decision.**

1. **A buffer node draws a part of its buffer.**  `BUFFER-NODE-CLIP` is a rectangle in
   surface-local coordinates, NIL for the whole buffer.  `MAKE-BUFFER-ITEM` intersects
   the item with it (and with a viewport's destination when there is one), and clips the
   node's opaque rectangles with it, so a pixel that is not drawn cannot hide anything
   above it.  Rattoon sets it to the client's window geometry on every placement
   (`PLACE-CLIENT-NODE`), and the commit that changes a client's geometry re-places and
   re-clips it.  A client that declares no geometry is its own window and is unclipped.
2. **A frame's border is drawn above its client.**  `SCENE-PLACE-NODE-ABOVE` is the
   counterpart of `SCENE-PLACE-NODE-BELOW`.  The background, bar, title and tab accent
   stay beneath the client (D216's block logic is unchanged); the border is placed above
   it and re-placed on every decoration sync, because a client raised by a click or by
   its own map moves above the block it was drawn beneath.  The decoration is synced
   after the raise, never before it.
3. **Chrome is not hit-testable.**  `NODE-HIT-TEST-P`, default true, lets a compositor
   say that a node it drew is not a thing to click; the hit test passes through it.  All
   of a frame's decoration nodes are marked so.  Without this, a border drawn above its
   client covers the whole client rectangle for hit testing, and every press on the
   window would land on the border.

**Why.**  The window is the rectangle the client declared; the frame's ring is the
compositor's; and the shadow between them belongs to neither.  Drawing the ring above
the client makes the corner the frame's, which is what someone reads as the window's
shape, and clipping the buffer is the only way to stop pixels the client drew outside
its window from painting over chrome the compositor drew.

**Evidence.**  A headless session with real pavucontrol now renders the border at full
`#4c7899` along every edge, with the rounded corners intact and no shadow outside the
frame; before, the same pixels were the border blended with the client's shadow.  The
scene suite covers a clipped buffer's drawn region, a clipped opaque buffer not hiding
the background outside its clip, placing a node above a sibling, and a non-hit-testable
node being passed through; the rattoon suite covers the placement's clip and the border
drawing after its client.  Suite: 43 suites / 1272 tests green.
