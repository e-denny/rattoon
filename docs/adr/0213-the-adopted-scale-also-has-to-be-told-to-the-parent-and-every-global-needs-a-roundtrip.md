# D213 — The adopted scale also has to be told to the parent, and every global needs a roundtrip

**What broke.**  Two screenshots after D208 landed: waybar drawn at twice its size and
clipped off the right edge of the nested window, and cursor trails left across a black
window.  Both in the nested session, both regressions, and both from one omission.

**The omission.**  `CREATE-PARENT-SURFACE` called `wl_surface.set_buffer_scale` from
`NESTED-SCALE` -- the *inner compositor's* scale -- and it is called before
`ADOPT-PARENT-SCALE` runs, when that number is still 1.  So the session then made buffers
twice the size of its layout (scale 2) and handed them to a parent surface that still said
`buffer_scale = 1`: the parent drew 2x pixels 1:1, which enlarges every window, every bar
and every glyph by two and clips them at the configured size.  The trails are the same
fact in the damage path: the presenter divides a frame's damage by the session's scale to
get `wl_surface.damage` coordinates, and a surface whose `buffer_scale` is 1 has no
division to do -- so the parent repainted a quarter of what changed and the rest of each
cursor image stayed on screen.  In a headless session at scale 2 nothing was wrong, because
there the scale is known before the surface exists; only the nested *adoption* path was
broken, which is why D208's own probe (a screenshot of a plain scale-2 session, and
`wayland-info` inside the nested one) did not show it.

**The fix.**  `SYNC-PARENT-BUFFER-SCALE` is now a function of its own, called by
`CREATE-PARENT-SURFACE` and again by `ADOPT-PARENT-SCALE` after the scale is set and before
`CREATE-BUFFERS` makes the buffers that size.  It is idempotent -- `buffer_scale` is a
property of the surface, applied on the next commit -- so calling it twice costs nothing
and neither order is special.

**A latent bug found on the way.**  With a *rattoon* session as the parent, the nested one
did not adopt at all: `BIND-PARENT-GLOBALS` scanned the registry globals after waiting only
for `wl_compositor` and `wl_shm`, so a parent that announced those first left `wl_output`
(and `wl_seat`, and `xdg_wm_base`) out of the list.  For Umbriel the order happened to suit;
for rattoon it did not, and the nested session silently ran at scale 1 with no input
devices.  A roundtrip after the registry request, before the binds are chosen, makes the
list complete: the parent answers every `global` before the sync's `done`.

**Evidence.**  Nested inside a headless rattoon at scale 2 (`--size 1600x900 --scale 2`) on
2026-12-08: the inner logs

```
wayland-server [info] nested: the parent draws at scale 2, so this session does too
rattoon: nested session on /tmp/…/rattoon-inner, 1280x800, 9 workspaces
```

and a `wlr-screencopy` capture of the parent shows the nested waybar at its intended size --
the full module strip ("0% … Verizon_X93QCV (63%) … Caps Num 20:50") inside the window,
crisp, where the broken run had ten enormous glyphs running off the edge.  With a rattoon
parent the same capture is the evidence for the roundtrip: before it, no adoption line and
no input.  Suite: 43 suites / 1357 tests green; cold build clean.

**Not fixed here, and worth saying.**  A nested session still adopts only the integer the
parent reports (2 for a 1.5-scale output, D208), so the parent downsamples; exact fractional
scaling inside a nested session needs the inner output to carry 120ths and its clients to
use viewporter, which is the item D208 left open.  And the two regressions existed only in
the nested adoption path -- a VT session's scale is chosen by `--scale`, which is why the
4K walks never saw them.
