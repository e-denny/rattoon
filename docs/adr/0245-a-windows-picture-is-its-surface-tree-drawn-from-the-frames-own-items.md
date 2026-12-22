# D245 — A window's picture is its surface tree, drawn from the frame's own items

**What was wrong.** Firefox on workspace 2 had no picture in the overview -- a frame with
a title and nothing under it -- while the terminals on workspace 1 did. The window's own
buffer was not the reason: the workspace-2 toplevel is a `shm 5184x2832` buffer (scale 2,
so 2592x1416 logical) that holds **only the chrome**. Rows 30 and 100 carry ~1k and ~4k
nonzero bytes, rows 500..2000 carry 44 (the frame edge), row 2800 ~1k: a title bar, a
border and a strip at the bottom, and a transparent hole where the page is. The page is a
sub-surface above it:

```
region/2 Firefox toplevel -> subsurfaces-above: 1 x (dmabuf 2540x1327, scale 1)
```

That is what Firefox does: the content process paints into a sub-surface and the toplevel
keeps the browser's chrome. A snapshot of the toplevel's current buffer is therefore a
title bar over nothing, whatever renderer takes it -- measured with the reference renderer
and with the session's gles2 renderer, both answered the same near-empty picture. D242
fixed which renderer draws a picture; it could not fix *what* a picture is of.

**The decision.** A window is a surface tree, and its picture is that tree. `cf:snapshot-window`
(in `cf.backend.headless`, where surfaces and their nodes meet) walks the surface's
sub-surfaces in the protocol's order -- below, the surface, above, each with its own
descendants -- collects each node's draw items with `scene:collect-draw-items`, draws them
into one target with `scene:draw-item`, and reads it back. So a picture is built from the
same items a frame draws, at the picture's own scale, which is what keeps a thumbnail from
becoming a second opinion about the same window: sub-surface offsets, transforms, viewports
and clips are the frame's, not re-derived here.

Two things had to be said for that to work. `collect-draw-items` gained `:include-hidden`,
because a frame draws the screen and a picture draws *the window it is of*, which is usually
not on the screen at all -- a window on another workspace is what an overlay exists for.
And the per-item capability test from D242 moved with the code: a buffer whose pixels the
picture's renderer cannot read (a dma-buf under the reference renderer, a wl_shm buffer
whose pool is gone) is left out rather than signalled, and a window whose every item was
left out has no picture. `scene:snapshot-surface` -- the single-buffer version -- is gone;
one picture function, one answer.

**Consequences.** The overview and the switcher now show a browser, a video player or
anything else that paints through sub-surfaces, and they show it as the screen draws it.
A picture costs one target and one readback per window per opening, plus one item list --
the walk is the same one `sync-subsurface-nodes` already does per frame. A client that
paints its content into a sub-surface *and* keeps that sub-surface below its chrome still
pictures correctly, because the order is the protocol's. The known limit is unchanged: a
client that stops painting while it is hidden (a suspended tab, a minimised player) has the
last buffer it painted, and the picture shows that, which is honest.

**Evidence.** `wayland.test.subsurface` gains `a-window-s-picture-holds-its-sub-surface`:
with a parent 20x10 blue and a child 8x4 red at the origin, `cf:snapshot-window` answers a
20x10 picture whose pixel at (1, 1) is the child's colour and whose pixel at (10, 5) is the
parent's -- the same two pixels the frame has. The overview's own tests still pass: a fake
window with a mapped buffer still gets a picture, and a window with none gets none. The
whole suite is green: 43 suites / 1314 tests, and `purity` passes. The walk owed is the
reported one: Super+o with Firefox on workspace 2, and Alt+Tab over it.
