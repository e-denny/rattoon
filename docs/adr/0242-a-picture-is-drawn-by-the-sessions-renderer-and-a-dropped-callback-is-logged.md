# D242 — A picture is drawn by the session's renderer, and a dropped callback is logged

**What was wrong.** On a VT session (2560x1440 at scale 3/2, nine regions of one group
each, six clients) Super+o took a long time to show anything and then showed a grid of
tiles with no windows in them. The model is not the problem: `overview-layout` answers
**0.0 ms** on the live session's own image -- nine tiles, six entries, the right
rectangles. The draw is. `overview-draw` puts up the sheet, the tiles, the labels and the
two rings, then asks `scene:snapshot-surface` for the first frame's picture, and
`snapshot-surface` made its target with `(render:make-target width height)` -- the
*reference*, pixman renderer -- whatever the session draws its frames with. Pixman refuses
a client dma-buf by design, and the refusal is an error:

```
cf.render.pixman cannot draw a client dma-buf (2085x2046, fourcc #x34325241)
```

Two of those were sitting in that session's libinput driver, one per press
(`input-driver-callback-errors`). Three things then compound:

1. The error escapes `overview-draw` before its last `cf:request-frame`, so nothing asks
   for a frame and the overlay appears only at the next unrelated repaint -- the "really
   long time". What is on screen when it does appear is whatever was added before the
   first picture.
2. `overview-show` sets `compositor-overview` *before* drawing, so the view stays up with
   most of it missing; the next Super+o hides a view nobody saw.
3. `cf.backend.libinput:deliver` catches a policy sink's error into `callback-errors` and
   says nothing at any level. From the tty, the failure was invisible.

The GPU path could always have done it. A 200x150 snapshot of that same client through the
session's own gles2 renderer takes 3 ms -- 1 ms to make the target, 2 ms to compose and
read back -- and answers 120000 octets.

**The decision.** `snapshot-surface` takes `:renderer`, and both callers -- the overview's
picture and the switcher's thumbnail -- pass `(cf:compositor-renderer compositor)`, which
`cf` exports now. The reference renderer is still the default and NIL still means it, so a
session with no GPU renderer (headless, the unit tests, a pixman session) is unchanged and
no caller has to ask whether its compositor has one. The capability is asked before the
target is made: a dma-buf with a renderer that cannot import it answers NIL, the same
answer as a surface with no buffer, because *drawable* is the buffer's question and this
is the renderer's.

`deliver` logs a dropped callback error at `:warn` with the event's kind and the condition,
and still records it. `:warn` sits above the default `:info`, so it is seen without
turning on debug output, and the list stays for a REPL and for a test.

**What this does not change.** A picture is still one snapshot taken at open, at the box's
device size, drawn later as a 1:1 copy (D52). Nothing here draws a client's buffer outside
the geometry it declared (D241's rejected alternative), and the overview is still a
computation of the model, not stored state (D146).

**Consequences.** A dma-buf client has a picture in the overview and in the switcher on a
GPU session; a picture that cannot be taken leaves its frame rectangle and keeps the rest
of the overlay; and the next policy error a binding or a sink signals reaches the log
instead of only a slot. On a GPU session a snapshot is one small target on that renderer
plus a readback per client per opening -- 3 ms a picture, measured -- where it used to be
pixman's memory; a pixman session's cost is what it was.

**Evidence.** `wayland.test.switcher` gains
`a-dma-buf-picture-is-drawn-by-the-session-s-renderer`: the reference renderer answers no
picture for a dma-buf rather than signalling, and a renderer that imports one draws it,
into a target of its own. `wayland.test.libinput`'s
`a-sink-that-signals-does-not-stop-decoding` now also asserts the `:warn` line, the
condition's text and the event's kind. What this still owes is the walk that found it:
Super+o in a real GPU session with a dma-buf client on screen.
