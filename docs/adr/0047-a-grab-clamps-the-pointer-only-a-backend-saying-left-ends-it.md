# D47 — A grab clamps the pointer; only a backend saying "left" ends it

**Date:** 2026-11-26
**Status:** accepted
**Slice:** resize clamping, second round (a defect the manual test found in D46)

D46 stopped a resize at the output's edge, and the manual test found the flaw in how: resize
a window from its bottom-right corner and, once the height reaches the bottom of the output,
the whole resize stopped — the width would not follow the pointer any more either, although it
had room to. The prose in D43 ("a window cannot be resized out of reach") was satisfied, but the
interaction was not: a person dragging a corner past one edge expects the other axis to keep
tracking, and that is what every desktop does.

A probe with a headless compositor and an injected pointer found two separate facts, and they
had been conflated:

    motion (399,299) -> grab alive, asked (350 250)   ; both axes at their bounds
    motion (350,299) -> grab alive, asked (310 250)   ; y at its bound, x keeps tracking
    motion (390,320) -> grab NIL                      ; the pointer left the output

So the arithmetic was right and the *axes* were never coupled. What ended the resize was
`inject-pointer-motion`'s rule from D43: a position outside the output ends the grab, because a
grab that outlives its pointer swallows the mouse. That rule is right about a pointer that is
*gone* — and wrong about a pointer that is merely past an edge, which is a position this
compositor's own device can still report, and which says nothing about the axis it is not on.
In a nested session the two arrive as the same thing, because the backend encoded its parent's
`wl_pointer.leave` as the coordinate `(-1,-1)`.

**Decision.**

1. **A position outside the output is clamped for the grab, not fatal.** `clamp-pointer` maps the
   grab's copy of the pointer into `[0, width-1] x [0, height-1]`, so a drag whose pointer is
   past the bottom edge keeps resizing the width. The *cursor* keeps the raw coordinates the
   device reported: D43's "the pointer is where the device says, the window is what stops" is
   unchanged, and the renderer clips it as before.
2. **Only a backend can say the pointer is gone, and saying it ends the grab.**
   `cf:inject-pointer-leave` is that statement: it parks the cursor, drops the pointer focus and
   ends the grab with `:pointer-left-output`. `cf.backend.nested` calls it for its parent's
   `wl_pointer.leave` instead of inventing `(-1,-1)`; a top-level backend with a real device has
   no such event and will call it when a device leaves the output. The distinction is now in the
   API rather than in a magic coordinate.
3. **Nested sessions still stop at the window's edge, and that is the parent's decision.** When
   the outer pointer walks off the nested window, the parent sends `leave` and then no
   coordinates at all — so nothing can continue, whatever the grab would have done. What changed
   is *why* it stops and that it stops only there.

**Evidence.** The unit test `a-drag-past-one-edge-keeps-tracking-the-other` reproduces the
probe's numbers through the real API: 350x250 at the corner, 310 with y at its bound, then with
the pointer 600 below a 300-high output the width follows to 260 and 340 while the height stays
250 and the *cursor* is at (380, 900) — clamped for the grab, not for the device. A second unit
test does the same for a move grab. Gate clause 14 grew three checks with the compiled client:
from a drag starting at (80,80) on a 200x150 window anchored at (30,40), a pointer at (200,600)
configures `320x472`, at (300,600) `420x472` (x still following, y at the output's bound), and at
(500,500) `482x472` (both at the edge). Clause 16's both runs keep their "a pointer that leaves
the output ends the drag" check, now routed through each mode's own leave: in the nested run the
parent's motion off our window becomes `wl_pointer.leave`, in the headless one the test calls
`inject-pointer-leave` directly — so the gate tests the contract rather than a coordinate.
Suite 257 → 259 tests; the gate is 18/18.

**Consequences.** A corner drag tracks both axes independently, which is what the manual test
expected, and the "swallowed mouse" failure D43 fixed is still prevented because a `leave` still
ends the grab. What this does not change: in a nested session the pointer belongs to the parent,
so leaving the nested window still ends the drag (the parent sends no coordinates afterwards);
`wl_pointer.frame`/pointer-lock would be needed for anything else, and neither is a version we
advertise. The lesson: **a coordinate outside the output and a pointer that no longer exists are
different statements, and a compositor that infers the second from the first throws away the
first.**
