# D164 — Text is shaped by Pango and cached as an image; the bitmap font stays as the fallback

**Date:** 2026-12-04
**Status:** implemented (phase 6).
**Slice:** the font stack behind title bars, tab strips and any later drawn text

The user asked whether FreeType, HarfBuzz and Pango are the right choice.  They are the
right *family*, with one addition and one caveat.

**Decision.**  Text is laid out and shaped by Pango, rasterised through PangoCairo into an
ARGB32 cairo image surface, and composited as a cached image by whichever renderer the
session uses.  Underneath, FreeType rasterises glyphs, HarfBuzz shapes them (Pango uses it),
and fontconfig selects fonts.  The pieces have one job each: fontconfig answers *which
font*, HarfBuzz answers *which glyphs and where*, FreeType answers *which pixels*, Pango
answers *in what order, with what fallback, and how to ellipsise* -- and that last answer is
the one that is expensive to write and easy to get wrong.

**Why not FreeType and HarfBuzz alone.**  Shaping one Latin title is easy; the hard parts
are itemisation (a title that mixes scripts), bidi, per-glyph font fallback (a CJK name in a
Latin font), and ellipsis at a pixel width.  Pango already has all four, and a title bar is
exactly single-line text with a maximum width.  Writing those ourselves is more code than
the whole decoration slice and would be worse for every non-Latin user.

**Why Cairo, and what it costs.**  PangoCairo is the least code between a layout and pixels:
render into an image surface, copy the result out, and composite it with the existing image
node.  Text is drawn when a title or a tab changes, not per frame, so the cairo surface is
off the hot path and the cost is the dependency, not the time.  The dependency is real:
Pango brings GLib and Cairo.  The purity rule forbids libwayland and libwlroots, not
libraries with a job, and this one has a job the project should not reimplement.  If GLib is
later judged too heavy, `cf.text` is the seam that hides it: Pango can give glyph runs and
positions that FreeType rasterises directly, at the cost of writing the compositor's own
layout for the one-line case.

**The alternatives, and why they lost.**  HarfBuzz + FreeType + fontconfig with our own
layout avoids GLib but reimplements fallback and ellipsis -- the two things a title bar
needs.  libraqm (HarfBuzz + FriBidi + FreeType) removes GLib but not the fallback problem.
`stb_truetype`, `libschrift` and friends are Latin-only and would fail the first CJK window
title.  Skia is a 2D engine where a text shaper is wanted, and its size is not paid for by
anything else in this slice.  Pango is the smallest stack that is correct for the desktop
the project is for.

**Caching.**  `CF.TEXT` owns a bounded cache keyed by (text, font description, colour,
scale, maximum width, ellipsis mode); a hit is an image node to composite, a miss renders
one image and inserts it.  The cache is per compositor, freed on stop, and invalidated when
the configuration's font changes.  Rendering is at the output's integer scale in v1, so a
retina title is sharp rather than resampled; fractional scale joins it when the output
does.  The key includes the colour because the cheapest correct approach is to render the
glyphs in their colour once, not to tint a mask per frame.

**Configuration.**  `:bar-font "Inter 10"` (a Pango description: family, size, style,
weight), with fontconfig doing substitution.  Plain text only: no Pango markup, no styled
runs, no rich text, because a window title is a client's string and interpreting it as markup
is an injection the compositor does not need.  The font is a value the schema checks for
shape, and a font Pango cannot resolve falls back through fontconfig and is logged, not
fatal.

**The bitmap font stays.**  `CF.FONT`'s 5x7 table is small, dependency-free and already
tested; it remains the fallback when Pango is not present, the reference font in headless
tests that must not depend on the host's fonts, and the switcher's font until the switcher
is moved over.  A session whose `libpango` is missing logs that titles use the fallback and
draws them anyway, which is better than a compositor that will not start over a font.

**Not in this slice.**  Rich text or markup, multi-line layout, text input, colour emoji
beyond what Pango and the font provide, and a font chooser UI.  The first three are phase 7
or later; the last is a configuration file.

**Landed.**  `cl-compositor-framework/src/text.lisp` is `CF.TEXT`: CFFI bindings for Pango,
PangoCairo, cairo and GObject, loaded on first use so a machine without them simply answers
`NIL`; the layout is shaped at `96 * scale` dpi, measured from its logical pixel extents,
and drawn into an ARGB32 image whose rows are copied out tightly packed.  A maximum width
is `PANGO_ELLIPSIZE_END` in single-paragraph mode, so a title is one line cut with an
ellipsis rather than wrapped.  Two bounded caches memoise measurements and images, keyed
by text, font, colour, scale and maximum width; `CLEAR-CACHE` is called when a
configuration is applied and when a session stops.  The scene's `text-node` gained `font`
and `max-width` slots: a node with a font is shaped when `CF.TEXT` is available and falls
back to the bitmap font (truncated with `CF.FONT`'s own ellipsis) when it is not, and
`node-width`/`node-height` follow the path actually taken.  The frame bar's title and tabs
pass their font and the room inside the tab, which is what makes a narrow tab ellipsise.
`CF.TEXT:*PANGO-ENABLED*` is the switch the headless tests bind to `NIL`; the shaped path
has its own tests, guarded by `AVAILABLE-P`, and the bitmap path is still the pixel
reference.
