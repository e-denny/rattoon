# D232 — An opaque item is a promise the renderer has to keep

**What was wrong.**  Stray border lines and old terminal text appeared in the eight-pixel
gaps between frames, and in the strip between the bar and the first frame, and stayed
there.  They survived every partial repaint and every *whole* one; switching workspace
(happening to change the stacking order) and locking the screen made them vanish, and
then the next window that mapped brought them back.  They were measured, not guessed:
two-pixel columns of the border colour at the exact columns of a frame's vertical borders
where the frame *used* to be — 64 pixels between the first two stack frames, 128 across
the column — and, in one session, the tail of a terminal's last line in the gap where
that terminal had been before it was made smaller.

**Why it was not a damage bug.**  A frame's damage was right in every case the harness
could construct (25 transitions, incremental frame compared to a full one, pixel for
pixel), the scene's node rectangles were right while the pixels were wrong, and forcing a
whole frame did not repair the pixels.  The last one is the tell: pixels that no repaint
repairs are pixels that *nothing draws*, not pixels that nothing damaged.

**What it was.**  A layer-shell surface — the wallpaper, sending what a shell sends before
it has loaded a picture: create a one-pixel buffer, attach it, commit, destroy the
`wl_buffer` — kept its place in the scene and lost its paint.

1. `WAYLAND.SERVER:BUFFER-USABLE-P` answers **T** for it, correctly: a destroyed buffer's
   pixels stay readable while a surface still shows them (`SHM-BUFFER-USABLE-P` reads the
   buffer's retained state, not the resource's).
2. `SCENE:COLLECT-DRAW-ITEMS` asks exactly that question, so it built a draw item — and an
   item's opaque rectangle removes the background from everything it covers
   (`SCENE:BACKGROUND-REGION`).  One pixel stretched over the output therefore claimed the
   **whole screen** as hidden.
3. `RENDER:BUFFER-DRAWABLE-P` for a shared-memory buffer asked the resource instead:
   `(not (RESOURCE-DESTROYED-P buffer))` — **NIL**.  The GLES2 renderer refuses in
   `COMPOSITE-BUFFER` on that answer and paints nothing.  The reference renderer never asks
   it, which is why the bug needed the GPU path and why `buffer-lifetime`'s own
   destroyed-buffer test passed all along.

So: item present (background suppressed), paint refused (nothing drawn) — a hole in the
screen.  It only shows where something *else* stopped covering it, which is why it
appeared as the chrome or a client vacated a strip, and why it healed when a lock screen
hid the wallpaper: hiding the surface removed the opacity claim, the background was
painted there again, and the hole closed.

**The fix.**  `buffer-drawable-p` for `SHM-BUFFER` asks the server's question —
`BUFFER-USABLE-P` — and then that the size is positive and the pool still mapped.  The
rule it restores is one sentence: *a renderer must draw every buffer the scene builds an
item for, because the item's opacity is what tells the compositor not to paint under it*.
For a dma-buf the two already agree (the scene's question is the stricter one there, so a
destroyed dma-buf yields no item and no hole), which is why only the shm method changes.

**Evidence.**  In the session that reproduced it, `buffer-drawable-p` answered NIL for the
wallpaper's current buffer while `buffer-usable-p` answered T; two green markers painted
by hand into both scanout buffers at `(2305,456)` and `(1200,34)` survived a whole-frame
repaint — pixels nothing repairs — and after the one-line change the same markers, and
every stale strip, were painted over by the wallpaper.  Creating a terminal (the report's
own trigger: the new window resizes every frame in the stack) then left **zero** border-
coloured pixels outside the frames, twice: once with six stack frames, once after closing
two windows and reflowing to four.

`a-destroyed-buffer-a-surface-still-shows-is-still-drawable` in `wayland.test.render`
pins it: a retained, destroyed shm buffer is drawable, and the same buffer finished is
not.  The test fails on the old predicate and passes on this one.  Suite: 43 suites /
1286 tests green; purity and loads green.
