# D179 — A window stays in the windows' band

**Found by running the consumers D178 named.**  `waybar` and `swaybg` now work against this
compositor: a bar on the top layer, a wallpaper on the background layer, and a client
window with a sub-surface all at once, no protocol errors.  But sampling the frame showed a
window drawn *over* an opaque top-layer bar whenever the window mapped after the bar.  That
is not a cosmetic detail: the root's order is a list, a new window is appended on top, and
the protocol says the top and overlay layers are above ordinary windows, so every window
opened after login covered the bar.

**The fix is a boundary, not a restack.**  `layer-above-windows-node` is the lowest root
child in a layer above the windows, and `raise-window-with-popups` now inserts the window
and its popups directly below it instead of appending them.  `on-new-toplevel` raises a
window that way when it maps, which is the path that was broken, and every click-to-raise,
cycle, activation and workspace switch goes through the same function.  Raising within the
band is unchanged, so two windows still stack by recency and a click still brings one
forward; only the top and overlay layers are out of reach.  The alternative -- re-stacking
every layer node once per frame -- was rejected because it would also move a layer
surface's own popups out from under it on every frame, which the anchor's-parent ordering
helper (D177) has no way to keep together without a popup tree the layer shell does not
expose.

**Tests and evidence.**  Three tests in `layer-shell.lisp`: a window that maps after a
panel stays below it, a raised window stops below the top layer while the overlay layer
stays above both, and with nothing above the windows a raise is still a raise.  The full
suite is **39 suites and 1148 tests**, all passing; loads and purity stay green.  Live: an
opaque `waybar` style over `swaybg -c 203040`, with `scripts/subsurface-demo.sh` opening a
window afterwards, reads the bar's colour at (100,10) and (100,28), the window at (100,80),
the window's sub-surface at (60,60), and the wallpaper at (700,500), and the compositor
exits 0.  With waybar's default translucent style the bar is transparent outside its
modules, which is the style's business and why the opaque check is the one that decides.

**What this does not do.**  A layer surface's own popups are not kept above it when another
layer surface arranges; the popup is raised like a window when it maps, which is right until
a later arrange reorders the parent.  An exclusive zone reserves its edge for the layer
surfaces and is reported through `layer-usable-area`, but windows are not pushed out of it
yet, so a fullscreen-height window still sits under the bar.  Those are the remaining layer
rules, not stacking.
