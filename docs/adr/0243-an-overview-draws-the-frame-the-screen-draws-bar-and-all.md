# D243 — An overview draws the frame the screen draws, bar and all

**What was wrong.** On a session with `:bar :auto` and `:bar-height 26`, the overview drew
a lone window's title as text at the frame rectangle's top-left, *over* the picture, which
is the client's own pixels.  On a terminal that is text on text: the terminal's first line
and the frame's title occupied the same row.  The overview also drew a title for a frame
whose decoration draws no bar at all, so a configuration that switched titles off got them
back in the overview -- chrome that is not on the screen, invented by the thing whose job
is to show the screen.

**Why it happened.** The overview had no idea a frame has chrome.  `overview-tile-frames`
scaled the layout's frame rectangles and drew the picture into the whole of one; the title
was a decoration of the overview's own, painted wherever there was room for the font.  But
a frame is not its layout rectangle: `frame-content-rect` is what the shown client is
configured to and therefore what it owns, and `frame-bar-rect` is the bar the frame draws
above (or below) it -- both functions of the frame's decoration, which is the
`(decoration ...)` section or a window rule's `:decoration`, resolved per frame.

**The decision.** A tile's frame carries three rectangles, all scaled the same way from
the region: the frame itself (drawn as the frame colour, and what the pointer hit-tests),
the content rectangle (where the picture goes), and the bar (where the title goes, or NIL
when the decoration draws none).  A lone window's title is drawn inside the bar and
nowhere else; a frame with no bar draws no title.  The picture is the content rectangle
exactly -- no extra one-pixel inset -- so a frame with no border and no bar has a picture
that is exactly the client's share of the tile, which is what the screen shows.

**The title's size belongs to the picture, and so does the close box.** The first version
drew the title in the overlay's 5x7 bitmap font, which in a dense grid (a nine-tile grid on
a 2560x1440 output is a 0.33 scale) filled seven of the bar's eight pixels, against ten of
twenty-six on the screen: text twice the size the bar it sat in was drawn at.  A title is
now *shaped* (`cf.text`, which the frame's own bar uses) at a font size derived from the
scaled bar: the size in the decoration's `bar-font`, times the share of the bar that
survived the scaling, in the decoration's own family -- "Inter 3" for an eight-pixel bar, so
the title is a smudge in a dense grid and a name in a sparse one, which is what the screen
looks like from the same distance.  A description with no size to scale, or a bar shorter
than three pixels, draws no title; Pango's absence falls back to the bitmap font, which is
the one case where the old oversize comes back.  The close box is the frame's scale too
(`max 2 (round (* 8 scale))`, so three pixels in a dense grid), inset from the bar's right
end and centred in it, because an eight-pixel square in an eight-pixel bar is a red block
the height of the bar rather than a control.

**What this does not change.** A *stacked* frame still draws the overview's own tab strip
along the bottom of the frame, one segment per window, because that is how a stack's other
windows are chosen without a keyboard (D206) -- the one place the overview still draws
something the screen does not.  If a stack should instead show only its shown tab, that is
a separate decision about how to choose a tab.

**Evidence.** `wayland.test.rattoon` gains three tests: a frame whose decoration draws no
bar has no title in the overlay and a picture that is the whole frame; a frame with a bar
draws its title inside the bar, the picture starts where the bar ends, the title node sits
above the picture rather than over it, and the font it is shaped at is smaller than the
decoration's ten; and a close box is smaller than eight layout pixels but at least two, and
lies inside the bar.  The test that used to assert the opposite
(`an-overview-frame-carries-its-window-s-title`, "draws it over the picture") is gone: it
encoded the behaviour this replaces.  The walk owed is Super+o on a real session with
`:bar :never` and again with `:bar :always`, and a look at a dense grid to say whether a
three-pixel title is worth drawing at all.
