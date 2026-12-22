# D32 — Pointer focus follows the pointer, a click focuses the keyboard, and focus follows the map once

**Status:** accepted

**Context.** D27 made focus one call and focused a toplevel when it mapped. With one client that
was indistinguishable from a policy. With two, it is not: every commit by an unfocused window
re-focused it, so two redrawing clients fought over the keyboard (found by the scene gate).

**Decision.**

1. **Pointer focus follows the pointer.** Motion hit-tests, then enters the surface under the
   pointer, leaves the one that had it, or sends `wl_pointer.motion` if it is the same surface —
   with *surface-local* coordinates computed by the scene. Hovering does not change the keyboard
   focus, and does not send anything to a surface the pointer is not over.
2. **A press focuses the window under the pointer.** `inject-pointer-button :pressed` hit-tests,
   fixes the pointer focus if it somehow differs, and calls `focus-surface` for the keyboard
   before the button event goes out, so the click is delivered to a window that is already
   activated. A press on the bare output changes nothing.
3. **Focus follows the *map*, once.** The condition is "this surface's node was just created",
   not "this surface is not focused". An unmapped-then-remapped toplevel counts as a new map.
4. **Two coordinate spaces, deliberately separate.** The cursor node's position is output space;
   `seat-pointer-x/y` is surface-local. Conflating them is how a compositor ends up sending
   output coordinates to a client that expects its own.
5. **Injection keeps the seat honest.** `inject-pointer-motion` moves the cursor node, updates
   pointer focus and marks the output dirty, because the frame changed even if no client did.

**Consequences.** Click-to-focus, hover and the cursor are one slice because they are one
question ("who is under the pointer?"). Grabs, click-to-raise, the focus stack, cursor shapes
and client-provided cursor surfaces are the next slices and hang off the same calls:
`focus-surface`, `surface-under-cursor`, `scene:node-raised`.

**Evidence.** `scripts/scene-gate.sh`: two `weston-simple-shm` clients, placed at (0,0) and
(32,32); hover moves the pointer to A while the keyboard stays on B; clicking A moves the
keyboard and makes A's configure carry `activated` while B's carries nothing; clicking B moves
it back; both windows' pixels are drawn where they were placed; the cursor's black tip and white
body are the exact pixels at the pointer's position.
