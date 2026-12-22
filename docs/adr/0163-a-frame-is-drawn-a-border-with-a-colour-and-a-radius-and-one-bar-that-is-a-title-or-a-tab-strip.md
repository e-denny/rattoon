# D163 — A frame is drawn: a border with a colour and a radius, and one bar that is a title or a tab strip

**Date:** 2026-12-04
**Status:** implemented: the `(decoration ...)` section with per-rule overrides, the content
inset, the rounded border and background in the active and inactive colours, the title bar,
the tab strip with click-to-select, and `zxdg_decoration_manager_v1` negotiation behind
`:bar :auto`.  Rich text and window buttons remain out of the slice, as this record says.
**Slice:** borders, corner radius, title bars and tab strips, all configured by the user

D144 made a frame the unit of arrangement: a stack of clients with one shown, so one
client is a window, two or more are tabs, and zero is an empty slot.  The frame is also the
right unit of *drawing*.  A border belongs around a frame; a title belongs to the client a
frame is showing; a tab strip is the frame's stack made visible.  Drawing them per client
would draw three borders around a tab group and lose the tab strip entirely.

**Geometry is outer and inner.**  A layout still divides the region's rectangle into frame
rectangles; decoration does not change the layout.  `FRAME-CONTENT-RECT` insets a frame's
outer rectangle by the border width and the bar height, and that inner rectangle is what
the shown client is configured to (`PLACE-WINDOW`).  Floating, the overview, drag clamping
and hit testing all use the same helper, so a floating window's border is part of where it
may be dragged to, and an empty frame's bar is still visible.  The bar is at the top in v1;
the key is `:bar-position` so a bottom bar is a value, not a rewrite.

**One bar, two readings.**  A frame's bar shows the title of the shown client when the frame
holds one, and one tab per client when it holds several.  That is the same bar because it is
the same question -- "what is in this frame?" -- and it is what makes "show the window name"
and "show tabs" the same configuration key rather than two features.  A tab is focusable:
a press selects the client under the pointer's tab, which is exactly `ROTATE-FRAME` choosing
an index, so a click and a key do the same thing.

**What the configuration says.**  A `(decoration ...)` section gives the defaults, and a
`(rule ...)` may override any of the keys for the windows it matches (D157):

```lisp
(decoration :border-width 2
            :border-active "#4a90d9"      ; CSS order: #RRGGBB or #RRGGBBAA
            :border-inactive "#2a2a2a"
            :radius 8
            :background-active "#1e1e1e"
            :background-inactive "#181818"
            :bar :auto                    ; :auto, :always, :never
            :bar-height 26
            :bar-font "Inter 10"
            :title-colour-active "#ffffff"
            :title-colour-inactive "#a0a0a0"
            :tab-max-width 220
            :tab-gap 2)

(rule :app-id "firefox" :bar :never :radius 0)
```

`:bar :auto` (the default) draws a bar for a client that asks for server-side decoration
and no bar for one that draws its own, so a GTK header bar is not doubled; `:always` draws
it anyway, and `:never` does not.  The border is independent of the bar: a client-side
decoration still gets the frame's border unless `:border-width` is 0.  Colours are written
in CSS order and converted to the compositor's premultiplied `0xAARRGGBB` at apply time;
a colour is a value the schema checks, not a number a user has to derive.

**Server-side decoration is a protocol, not a guess.**  `zxdg_decoration_manager_v1` is
vendored and planned as `cf.types.decoration` (framework.md §1); this slice implements it so
a client can ask for server-side decorations and a compositor can answer.  `:auto` reads
that negotiation.  A client that never binds the manager is treated as "no preference" and
gets the bar, because a window with no title at all is worse than a doubled one; `:never`
exists for the person who disagrees.

**Rounded corners are a renderer primitive, not four pictures.**  The seam gains
`FILL-ROUNDED-RECT` and `STROKE-ROUNDED-RECT`; pixman builds an antialiased mask once per
(width, height, radius), caches it, and composites it, and GLES2 draws the same shape in a
shader (a signed-distance rounded rectangle) or as a tessellated fan, with the same cached
geometry.  Radius 0 takes the existing rectangle path, so every current test keeps its exact
pixels.  The frame's background and border are rounded; the client's pixels stay rectangular
inside the inset content rectangle in v1, because clipping a client to a rounded mask is a
separate effect with its own damage rules (and phase 7's subject).

**Damage is small.**  A decoration is scene nodes like any other: a background, a border and
one text image per bar row, updated in one place when the frame's geometry, focus, title or
tab order changes.  A focus change damages the border and bar of two frames, not the screen;
a title change damages one bar.  The scene's existing diff does the rest.  Decoration
objects live with the frame, so hiding a group hides its decorations with its clients.

**Not in this slice.**  Window buttons (close, maximize, minimize) and their hit regions; a
vertical bar or a tab strip on the side; dragging a tab out of a frame (D155's consume and
expel are the keyboard path); rounded clipping of a client's own pixels; and per-window
decoration not driven by a rule or the client's negotiation.  Each is a value or an edge of
the model above, not a redesign.
