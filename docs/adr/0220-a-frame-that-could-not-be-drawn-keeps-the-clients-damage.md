# D220 — A frame that could not be drawn keeps the clients' damage

**What was wrong.**  Dragging the pointer quickly down a GTK menu left a trail of blue
rectangles where the highlighted row had been: 32x32 patches (the pointer's footprint at
scale 2) and one whole row highlight, each holding the row's *old* pixels.  The trail was
in rattoon's own framebuffer -- `scripts/screenshot.sh` pointed at the session showed it,
while a capture of what the parent compositor displayed did not -- and a frame that had
drawn it differed from a full repaint by 28,024 pixels.  So the compositor had painted
something it later believed was painted, and nothing ever repaired it.

A nested session is given one buffer by its parent and waits for the parent's frame
callback before it may draw into it again (the one-frame-in-flight rule).  A frame
attempted during that wait cannot be prepared at all: `RENDER-OUTPUT-FRAME` answers NIL
and paints nothing.  `RENDER-FRAME` consumed the clients' damage for *every* output after
the draw loop regardless, and it consumed the list belonging to the frame that was last
*drawn* -- whose items carry the *same surfaces* that hold the damage which just arrived.
So a client that committed during the wait had its repaint thrown away: the frame it
belonged to was never drawn, no later frame knew about it, and the surface's buffer kept
the new pixels while the screen kept the old ones.  The dirty flag was cleared the same
way, so nothing re-armed a frame either.

That is why the trail needs a *fast* pointer: slow motion commits rarely, and a commit
that lands between two frames finds a free buffer.  Fast motion commits continuously, so
a third of them land in the wait -- 281 of the 575 frame attempts in the session this was
found in painted nothing -- and each one lost its damage.  It is also why injecting the
same motions through `CF:INJECT-POINTER-MOTION` never reproduced it: one injected motion
is one cycle, one frame request, and the buffer is free by then.

**The fix.**  `RENDER-FRAME` collects the outputs that actually drew.  Their damage is
consumed, and only theirs; if none drew, nothing is consumed and the compositor stays
dirty, so the frame the parent's callback releases is the one that paints it.  The
per-output loop was already the rule for a different reason (D192: a surface spanning two
screens is painted on both before its damage is paid, and one output that cannot draw must
not clear what the other still owes); the case of *no* output drawing was the hole.

`SCENE-CONSUME-DAMAGE`'s docstring has said since it was written that "a frame that could
not be drawn (no buffer from the parent yet) must keep its damage for the frame that can".
The call site did not honour it.

**Evidence.**  `a-frame-that-could-not-be-drawn-keeps-the-clients-damage` in
`wayland.test.render`: a mapped surface with a real shm buffer, a frame preparer that
refuses one frame the way a nested backend does, then the same surface's damage read back.
Without the fix it answers NIL and the compositor is not dirty -- the client's repaint is
gone; with it, the damage is still there and the next frame clears it after painting.  The
test needs a CF-SURFACE rather than a bare one: the protocol layer's default method for
`SURFACE-DAMAGE-SINCE-FRAME` stores nothing, which is how the first version of this test
came out green for the wrong reason.  Suite: 43 suites / 1365 tests green.

**Not in this slice.**  Nothing about the damage arithmetic itself changed: the draw list
diff, the opaque culling, the nested buffer-slot debt (D49) and the VT repairer are as they
were.  What changed is when a client's damage counts as paid.  The lesson: **damage is
paid by a frame that drew, not by a frame that was attempted.**
