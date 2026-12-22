# D178 — wl_compositor v4, and a buffer outlives its resource while a surface shows it

**The version bump D177 named as the last thing before swaylock.**  `wl_compositor`
advertised version 3 because that is the lowest version a real pointer-using client needs,
and version 4 promises `damage_buffer`.  Wrongly declining to offer 4 kept out every client
that binds it unconditionally -- waybar, swaybg and swaylock -- so this slice pays for the
promise.  The request itself is small; what it costs is a second kind of damage.

**Two kinds of damage, and one conversion at commit.**  `wl_surface.damage` states
rectangles in surface-local (layout) coordinates; `damage_buffer` states them in the
buffer's own pixels, unaffected by the buffer scale and the buffer transform.  The protocol
is explicit that the two cannot be mixed until the commit, because a transform or scale
request may arrive between them, so the surface keeps a pending buffer-coordinate list
apart from the surface-local one and `commit` makes both current.  The conversion then
happens where the transform table and the surface's layout size live -- the framework's
`surface-committed` -- not in the protocol layer, which has neither; `cf.render` gained
`buffer-rect-to-surface-rect`, the inverse of the existing `surface-rect-to-buffer-rect`,
built by inverting the same affine map so the two directions cannot disagree about a scale
or a quarter turn.  Rectangles are rounded outwards and clipped to the layout rectangle: a
pixel too many costs a repaint, a pixel too few leaves a stale one.  A rectangle that
lands on no buffer, or a surface with no buffer at all, is dropped rather than guessed at.

**swaylock runs, and found a lifetime bug the tests could not.**  A headless rattoon with
`swaylock -c 102030` now locks the session and paints #102030 over the whole output: a real
third-party C client, binding `wl_compositor` 4, `wl_subcompositor`, `ext-session-lock`,
`wl_shm` and `wl_seat`, with a lock surface and an indicator sub-surface.  Getting there
turned up two things.  First, the lock surface's node lives in the scene's **overlay** (the
session-lock policy puts it above the window stack), and a sub-surface of it must be
gathered around that overlay node, not around a root child: `scene-order-nodes` now orders
within the anchor's own parent, whatever it is, and adopts the children into it.  Before
that fix it removed the lock surface from the overlay and the screen was black, which is
how the assumption was found.  Second, and more important: **a buffer's pixels outlive the
`wl_buffer` resource while a surface still shows them.**  swaylock paints, receives the
release, and then destroys the buffer and the pool; the picture must stay.  This tree tied
the pool's mapping to the buffer resources and drew nothing from a destroyed one, so the
lock screen went black and a later frame could read an unmapped pool.  The fix is the
refcount wlroots calls a buffer lock: a surface *retains* its current buffer when the commit
makes it current and unretains it when another buffer replaces it or the surface dies, and
`wl_buffer.destroy` only marks the resource gone and finishes the destruction when the last
retain goes.  `BUFFER-USABLE-P` is what the scene asks, so a destroyed-but-retained buffer
is still drawn and a destroyed-and-finished one is not, and the renderer's cached copy and
the pool's mapping live exactly as long as the pixels are on screen.

**Landed.**  Server: the global at version 4, `wl-surface.damage-buffer`, the pending and
committed buffer-damage lists, and the retain/unretain/finish rule in `shm.lisp` with the
generic pair in `surface.lisp`.  Framework: `cf.render:buffer-rect-to-surface-rect`, the
conversion in `surface-committed`, and the scene's `buffer-usable-p` check; the client
library has `wl-surface.damage-buffer`.  Four tests cover the conversion (buffer scale, a
quarter turn, clipping, both kinds in one commit, an empty rectangle, a surface with no
buffer) and four cover the lifetime (a destroyed buffer still shown keeps its pixels, the
pool stays mapped until the surface moves on, the surface dying releases it, and a
replaced pending buffer is finished at once).  The full suite is **39 suites and 1145
tests**, all passing; `check-loads.sh` and `purity-check.sh` stay green.

**Evidence, live.**  `swaylock -c 102030` locked a headless rattoon: the log read
`session locked by client 1` and the screenshot was `srgba(16,32,48,1)` at (20,20), the
centre and the far corner -- the client's colour over every pixel, drawn through a lock
surface with an indicator sub-surface.  Killing swaylock left the session locked, as D173
says it must, and stopping the compositor exited 0.

**What this still does not do.**  A real suspend was still not performed, so the logind
delay inhibitor is proven by the `Inhibit` call and not by a sleep; swaylock was exercised
with a colour background and no password attempt, so PAM is untested and the demo stays the
only client whose unlock path is proven.  `wl_compositor` v4's `damage_buffer` is converted
without viewport-source awareness: with a `wp_viewport` source rectangle the conversion
uses the destination, which is the same approximation the surface-local direction already
had.  A client that destroys a buffer *before* the compositor has released it is still not
protected -- the retain keeps the pixels readable, but the client has written over them.
