# D48 — Damage is what changed since the last frame, and a frame that paints nothing still answers its clients

**Date:** 2026-11-26
**Status:** accepted
**Slice:** phase 2b, rendering (damage tracking, opaque culling)

Phase 2a repainted the whole output every frame: a full background fill, then every window
composited again, whether or not anything had changed. The note in
`docs/memory-and-rendering.md` §10 was that damage tracking is worth "5-10× on typical
desktops", and it is the first rung of that ladder. Getting it wrong is invisible until it
is not: a stale pixel is a pixel nobody repaints, and the frame still "looks right" for
every static screenshot a gate can take.

The design problem is *where the damage comes from*. A compositor that accumulates damage
in every operation that could change a pixel (a move, a raise, a popup following its
parent, a pointer moving, a client commit, a resize) has to remember one more thing in
each of them, and forgets one. This compositor instead keeps **the draw list of the last
frame** and diffs against it: a node that is new, gone, moved or given a different buffer
is the difference between two lists, and nothing has to remember to say so.

**Decision.**

1. **The frame is one list, computed once, and both the damage and the draw read it.**
   `scene-draw-list` turns the tree into draw items in device pixels, back to front; the
   cursor appended last. `scene-damage-between` compares it with the previous frame's list
   (geometry, content signature, and the damage each surface reported at commit);
   `scene-render-items` draws it. Because both passes read the same rectangles they cannot
   disagree, which is the failure that makes damage tracking look like magic.
2. **Client damage is the content half.** A commit's `wl_surface.damage` rectangles are
   accumulated on the surface (`surface-damage-since-frame`) and only mapped to output
   pixels once per frame, because that is the only moment the compositor knows where the
   surface *is*. A frame that paints them clears them; a frame that could not be drawn (the
   nested backend had no parent buffer) keeps them.
3. **A stacking change is a full repaint.** Raising a window uncovers the pixels under it
   and covers the pixels over it, and neither shows up in a rectangle diff of the *new*
   list. Comparing the node order costs one list walk and is honest; everything else is
   incremental.
4. **Each item is drawn through a clip: its rectangle, minus what opaque items above it
   cover, minus what is not damaged.** A surface is opaque if its buffer is `xrgb8888`
   (the alpha bits are undefined and must not be blended) or if the client's committed
   opaque region says so; a translucent rectangle hides nothing. An item whose clip is
   empty is not drawn at all, and that is what makes culling free.
5. **An empty frame still walks the list.** With nothing damaged, no pixel is touched --
   but every mapped surface still comes back from the walk, so its buffer is released and
   its frame callback fires. A client that asks for a frame without damaging anything is
   waiting for exactly that (D25), and a nested backend needs it to give back the parent
   buffer it was holding.
6. **`cf:invalidate-output` is the escape hatch** and a REPL function in its own right:
   after a mode change, a scale change, or suspicion, the next frame repaints everything and
   the frame after it goes back to damage.
7. **Translucent rectangles are filled through a repeated one-pixel premultiplied image,
   not through `pixman_image_fill_boxes`.** Measured, not assumed: pixman 0.46's
   `fill_boxes` turns a `pixman_color_t` into a *straight* alpha pixel and composites it as
   if it were premultiplied, so 50% white over green comes out `#xFFFFFFFF` instead of
   `#xFF80FF80`. Opaque colours -- every background and border -- still take the fast path.

**Evidence.** `tests/unit/render.lisp` (22 tests) checks the diff arithmetic (a moved node
damages both rectangles; an untouched output damages nothing; `invalidate-output` is whole
for exactly one frame), opaque culling (a covered window's pixels come back when it is
removed, which only works because the diff damages what disappeared), and the blend. The
strong test is `a-partial-repaint-is-a-full-repaint`: a scene of two opaque rectangles and
a translucent veil is moved four times, and the incremental frame is compared with a full
repaint of the same scene *pixel for pixel*. Gate clause 19 does the same through the
public API, and asserts that the last partial frame repainted 60x41 of a 120x90 output --
so the comparison is not passing because damage quietly became a full repaint. The bugs
this slice found, each now impossible to re-introduce quietly: the cursor item was
appended to the wrong end of the list and drawn *under* the windows (found by the scene
gate's cursor check); and an empty scene's item list is `NIL`, which the diff read as "no
frame yet" and turned every frame into a full repaint (found by the damage test, fixed with
an explicit `frame-history-p` flag).

**Consequences.** A typing client repaints its own damage rectangle; a still desktop
repaints nothing; two overlapping windows cost their visible area rather than their sum.
The list is consed per frame (one draw item per node, one clip region per item from a
pooled set), which is the honest cost of this design until a frame-budget test exists:
`docs/memory-and-rendering.md` §11's "no allocation per frame" is still a target, and the
pool is what keeps the largest part of it (the regions) out of the allocator. What this
does not do: per-surface damage *regions* (the clip is pixman's, the client's damage is a
list of rectangles), damage buffer coordinates (`wl_surface.damage_buffer` is v4 and we
advertise v3), or skipping a frame that nobody asked for. The lesson: **a compositor that
wants to know what changed should keep what it drew last time, rather than remember to
report every change.**
