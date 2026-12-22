# D46 — A resize stops where the output does, and a shrinking output brings its windows back

**Date:** 2026-11-26
**Status:** accepted
**Slice:** resize clamping / re-clamping

Two questions D43 and D37 deliberately left open, now answered together because they are one
rule seen from two sides: a move was clamped to its output (D43), a *resize* was not
(weston-terminal could be dragged wider than the nested window and disappear past its edge), and
an output that *shrank* left its windows where they were (D37: a parent configure that made the
nested window smaller left half of each window outside it, unreachable). A window that cannot be
seen and cannot be clicked is a window the user has lost, whichever way it got there.

**Decision.**

1. **The dragged edge stops at the output's border; the opposite edge stays put.** That is the
   resize-side twin of `clamp-to-output`: the anchored edge is where it was (D42), so the largest
   size the drag may ask for is the distance from that edge to the output's border on the axis
   being dragged — `resize-grab-max-size`, computed from the anchored *geometry* edges in output
   space and the output size both callers now pass in (`toplevel-resize-requested`,
   `tinywl:begin-interactive`). A right/bottom drag is bounded by `output − anchor-left/top`; a
   left/top drag by the anchored right/bottom edge, so a window cannot be widened out of the left
   either. A client's minimum size wins where the two disagree: a window smaller than its
   client's minimum is a window the client cannot draw.
2. **Clamping speaks window geometry, in one helper.** `clamp-node-to-output` clamps a node by
   its *window geometry* and places the node back from it, because a decorated client's buffer
   starts before its window (a shadow): clamping the node would leave the shadow's width of slack
   (D43's lesson, applied to the whole family). The move grab, the re-clamp and any compositor
   that wants the same rule now call it instead of doing the arithmetic at each call site.
3. **An output that changes size re-clamps every window.** `resize-compositor` calls
   `reclamp-windows` after the new dimensions are in place, so D37's nested case — the parent
   hands us 400x300 where we had 800x600 — brings the windows back instead of leaving them
   outside. It only ever pulls *in*: growing the output again does not push anything out, because
   moving a window is the compositor's or the user's decision, not a side effect of a resize.
   Popups are not moved by it: their node is placed from their parent every frame (D44), so they
   follow for free.

**Evidence.** Gate clause 14 grew three checks with a real compiled client: a second right-drag
that would ask for 1120x1070 on a 512x512 output configures `482x472` — the window's anchored
top-left is (30,40), so the bottom-right edge stops at the border — and the grab ends on the
release. Clause 16's nested run grew two: after growing the nested output to 800x600 it is
configured to 400x300, and every live window must satisfy the clamp invariant (`x` in `[0, W−w]`
for a window that fits, `[W−w, 0]` for one larger than the output), which is what the re-clamp
now guarantees; the run then puts the space back for the rest of the scenario. Four new unit
tests pin the parts a gate cannot isolate: the four edges' bounds and the minimum-wins rule on
the pure function, the bounds the grab *derives* from its anchored edges (both the bottom-right
and the left case), an output shrinking under a window that fits and then under one that does
not, and the geometry-versus-buffer arithmetic (a 742-wide window in an 806-wide buffer is
clamped as 742). One robustness fix came with them: `grab-resize` now ignores a node that is not
a surface instead of erroring, since a grab is a scene object and not every node has a client.
Suite 253 → 257 tests, eleven suites; parity 108 → 110 checks in two runs; the gate is 18/18.

**Consequences.** A resize can no longer lose a window, and a nested session whose parent shrinks
keeps its windows usable. What this does not do: clamp a *client's* own size (a client that
attaches a larger buffer is the client's business — only interactive resizes and placement are
ours), grow a window back when the output does (deliberate, see 3), keep a window inside the
output while its client animates a size change, or compensate for a menu that would now need
re-positioning after a shrink (v1 popups have one configure; `reposition` is v3). Edge-anchored
resizing — moving the node only when the client answers, so a top/left drag does not trail the
pointer — is still open. The lesson: **a bound that holds for one way of moving a window has to
hold for the other, and for the output moving under it.**
