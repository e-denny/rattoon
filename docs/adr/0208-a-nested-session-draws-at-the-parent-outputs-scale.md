# D208 — A nested session draws at the parent output's scale

**What was wrong.** Two sessions side by side, Umbriel on the left and rattoon nested on
the right, and rattoon's text is blurry.  The parent runs at a fractional scale --
`scale = 1.5` in `~/.config/umbriel/config.toml` on a 3840x2160 panel -- and tells the
world so in `wl_output.scale: 2` (`wayland-info` against Umbriel).  The nested backend
never asked: `NESTED-SCALE` read the *inner* compositor's own scale, which rattoon's
command line defaulted to 1, and nothing in the parent's `wl_output` was bound at all.
So the session drew a scale-1 buffer and Umbriel resampled it, which is exactly the
roadmap's unchecked line, "scale from the parent output".

**The fix is one number read once.**  `BIND-PARENT-GLOBALS` now binds the parent's
`wl_output` (version 3, which also carries the connector name) and keeps the last `scale`
event on the backend.  `ADOPT-PARENT-SCALE` runs after the first roundtrip -- the events
arrive with it -- and before `CREATE-BUFFERS`, and sets the inner compositor's scale from
it, so the output this session offers its clients, the buffers it hands the parent and
the scene it draws are one number again (`NESTED-SCALE`).  `START-NESTED`'s `:scale` now
defaults to NIL, meaning "the parent's"; a number still overrides it, and rattoon's own
`--scale` still does too, because the CLI only passes one when a person said so.
Headless and VT sessions keep 1, and nothing else about them changed.

**Why an integer is the right answer even at 1.5.**  A nested output has one scale for
its clients, its buffers and its scene, and `wl_output.scale` is an integer, so the
parent reports the value it asks a client without `wp_fractional_scale_v1` to draw at:
2.  Taking it means the inner clients rasterize at density 2 and the parent downscales
2 -> 1.5, which is a supersampled frame: sharp text at the right apparent size, at four
times the buffer memory of scale 1.  The alternative -- a fractional inner scale -- would
need the inner output to carry 120ths and its clients to use viewporter, which is a
larger change than the blur was worth here.  `wp_fractional_scale_v1` on the *parent*
side, to read 180 rather than 2, is what a later slice would add if a 1.5-scale parent
ever reported something other than the ceiling.

**Evidence.**  Nested inside Umbriel, from the session's own log:

```
wayland-server [info] nested: the parent draws at scale 2, so this session does too
wayland-server [info] nested: the parent gave us 1264x1386
rattoon: nested session on /run/user/1000/rattoon-scale-test, 1264x1386, 9 workspaces
```

and `wayland-info` inside that session: `interface: 'wl_output', ... scale: 2`.  The
session stopped cleanly on SIGTERM (exit 0).  Suite: 43 suites / 1354 tests green.

**Not in this slice.**  Fractional scale from the parent (above); more than two buffers
and a merged reactor wait, which are the same roadmap line's other two clauses; and a
VT's scale, which comes from the mode the connector is programmed with and is already an
integer.

**Corrected by D213.**  The scale this entry adopts was never passed on to the parent
surface's `buffer_scale`, so the nested window was drawn at twice its size with quarter
damage: waybar clipped and cursor trails.  D213 also records a registry race this entry's
probe did not hit.
