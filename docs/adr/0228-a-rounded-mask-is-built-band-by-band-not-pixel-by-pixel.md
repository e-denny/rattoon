# D228 — A rounded mask is built band by band, not pixel by pixel

**What was wrong.**  Maximizing a window was slow the first time and fast the second, which
is not a thing a layout change should be.  The pixman renderer draws a rounded rectangle
through a coverage mask it builds once per (width, height, radius, thickness) and caches on
the renderer (`ROUNDED-MASK`), and `MAKE-ROUNDED-MASK` computed the coverage of **every
pixel** of the shape in Lisp -- a float `SQRT` per pixel, twice for a border, because a
band's coverage is the outer shape's coverage minus the inner one's.  A frame's background
at 1900x1000 with the shipped `:radius 6` cost 107 ms and its 2-pixel border 224 ms, and a
maximize is exactly the moment a *new* size appears: the tiled sizes were already cached
from the first frame, the maximized size was not.  The second maximize found it in the
cache, which is the asymmetry the person noticed.  Nothing about the shape had changed --
only the order in which its sizes were first seen.

**The fix.**  The coverage of a pixel depends on the shape only through its distance to the
outline, and `ROUNDED-COVERAGE` computes that distance per axis from the pixel's centre
clamped to the shape's flat middle: a pixel whose centre is at least the radius from both
ends has **zero** distance on that axis.  The mask is therefore built in bands, and a row
or a column of a side is one coverage computation and one `FILL`:

1. `FLAT-SPAN` gives the pixels of an axis whose coverage does not depend on it.  For a
   filled shape that is `[RADIUS, EXTENT - RADIUS)` after the clamp `ROUNDED-COVERAGE`
   already applies.  For a border the span is where the outer shape **and** the band's
   inner shape are both flat -- the hole ends the span before the corner does -- and a band
   thick enough to have no hole leaves the outer shape to decide alone.
2. Between the two flat bands every pixel has one coverage: the fill's 255, the band's 0.
3. A column outside the flat columns crosses the flat rows, where the coverage depends on
   that axis alone, so one answer fills the column.
4. A row outside the flat rows has one coverage between the flat columns and the corner
   squares at its ends.  Those four squares -- `(WIDTH - |JX|) × (HEIGHT - |JY|)` pixels --
   are the only ones asked individually.

`COVERAGE-AT` is now the one place the pixel-centre-and-half-pixel-ramp question is asked,
so a mask is a statement about the coverage function rather than a second implementation of
it.  At 1900x1000 the background mask went from 107 ms to 0.7 ms and the border from 224 ms
to 0.34 ms; at 3840x2160 the border is 1.7 ms.

**Why the exact band geometry, and not a bigger cache.**  A cache only moves the cost to
the first frame at each size, which is the frame somebody is waiting for -- the complaint
was about that frame.  Nor was the per-pixel loop made cheaper (a table of distances, a
compiled inner loop): the loop was the wrong shape for the problem, because a rounded
rectangle's coverage is constant along almost all of its rows and columns.  The bands are
derived from the same clamped radius and the same inner shape `ROUNDED-RING-COVERAGE` uses,
so the two paths cannot drift.

**Evidence.**  `a-mask-is-the-coverage-of-every-pixel` in `wayland.test.render` compares
`MAKE-ROUNDED-MASK` against a scan of the shape with `ROUNDED-COVERAGE` and
`ROUNDED-RING-COVERAGE` for eighteen shapes chosen for what the bands get wrong when they
are wrong: no radius, a radius smaller than the border, a border as thick as the radius, a
border as thick as the shape, an axis too short for two radii, and odd and even extents.
`a-flat-span-is-the-part-of-a-shape-beside-its-straight-edge` pins the span itself,
including the clamping and the no-hole case.  A throwaway sweep of 60,000 shapes (extents
1..25, radius 0..11, thickness 0..7) found no differing byte.

The same headless session, three windows at 1900x1000, `:border-width 2 :radius 6`, one
`run-idles` per draw:

```
                          before D228    after D228
first draw, tiled layout      294 ms        25 ms
draw of the maximized frame   341 ms         2 ms
draw after restore              1 ms         1 ms
draw of the second maximize     2 ms         1 ms
```

which is the reported behaviour reproduced and then removed: the slow draw is the one that
builds a mask for a size nothing has drawn at yet.  Suite: 43 suites / 1282 tests green.
