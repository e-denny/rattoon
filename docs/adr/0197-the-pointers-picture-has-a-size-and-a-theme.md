# D197 — The pointer's picture has a size and a theme

**What a person asked for.**  A cursor size, and a theme: which art the pointer is drawn
from.  The last group of the configuration slice, and the one the plan called the heaviest
because a theme means reading Xcursor files.

**The section.**  `(cursor :size 24 :theme "Adwaita")`.  `:size` is the picture's side in
layout pixels, from 8 to 256; `:theme` is a theme directory name, refused if it contains a
path separator so a configuration cannot walk out of the icon directories.  A session with
no section keeps the built-in 16-pixel tables, which is what every session had before, and
a section is applied at startup and on the reload that changes it.

**The reader.**  The framework gained `cf.backend.xcursor`: no library, no fork, the format
read as bytes.  Three facts decide whether it works, and all three are unit-tested against
files the tests write: every word is little-endian whatever the machine; the pixels are
ARGB32 with *straight* alpha and are premultiplied on the way in, because Wayland's shm
format is premultiplied and a translucent cursor that is not multiplied glows; and a theme
files its art by *nominal* size, so a request picks the nearest picture (a tie goes to the
larger) rather than demanding an exact one.  A file that is not an Xcursor file, a chunk
that points past the end, a truncated image and a file with no image are conditions --
`xcursor-error` -- which the compositor catches and answers with its own art.

**Sizes and themes together.**  A cursor picture is presented in a `size` x `size` layout
box, and the renderer scales it by the output scale as it scales any cursor image.  The
theme's picture is therefore chosen for SIZE times the largest output scale: a 24-pixel
cursor on a 2x screen takes the theme's 48-pixel art and is presented at 24 layout pixels,
so the renderer never enlarges a picture -- which is the whole point of asking for a size.
Built-in tables are resampled to the size by nearest neighbour, at the hotspot's pixel, so
the pixel-art arrows stay sharp and an arrow that points with its corner still does.

**Names.**  A theme's files are named the X cursor names, so the mapping is a table: the
gesture shapes look for `sb_h_double_arrow`, `sb_v_double_arrow`, `top_left_corner`,
`top_right_corner`, `fleur` and `left_ptr`, with the CSS names (`ew-resize` and company)
as second choices; `cursor-shape-v1`'s keywords look for `xterm`, `hand2`, `crosshair`,
`watch` and the rest.  A name the theme does not carry, or a file it cannot read, falls
back to the framework's table -- a theme is a preference not met, never a session without a
pointer.  The directories searched are `$XCURSOR_PATH`, `~/.icons`, `$XDG_DATA_HOME/icons`,
each `$XDG_DATA_DIRS/icons` and `/usr/share/pixmaps`; a test binds the list, so the answer
never depends on the machine it runs on.

**The seam.**  `cursor-shape-image-for (compositor shape)` is what `sync-cursor-image`
asks for a client's named shape, and rattoon's method answers from the theme and the size.
The scene's own override picture is unchanged: the compositor's gesture shape still wins
while the modifier is held (D159), and a configuration change redraws both pictures --
`refresh-cursor` forces the compositor's shape and forgets the client-named one.

**Not in this slice.**  Theme inheritance (`index.theme`'s `Inherits=`), animated cursors
(the files' per-image delay), a size per output, and the `$XCURSOR_THEME`/`$XCURSOR_SIZE`
environment defaults.

**Shipped file and docs.**  `rattoon/config/init.lisp` gains a commented `(cursor ...)`
example, `docs/config-and-control.md` the section in its sample, a paragraph and the schema
list, and the framework doc the module and the named-shape seam; the roadmap's "themed
cursor" item is closed.

**Evidence.**  Twelve framework tests (a file read into its pictures, the little-endian byte
order and premultiplication, a transparent pixel, the nearest picture and the tie, a file
that is not a cursor, a short file, a file with no image, a truncated image, resampling and
its hotspot, a bad size, a theme directory and its refusal of a walking name, and a file
read at a size), two configuration tests (the section kept with a symbol name, and refusals
for the size range, a path in the theme, a wrong type and a second section), and five
rattoon tests (the session's size reaches the shapes and the arrow, a theme's file supplies
the picture with its hotspot, a shape the theme lacks comes from the table, a broken file is
a fallback, a client-named shape is themed, and a reload redraws the scene's cursor).
Suite: 42 suites / 1320 tests green; loads and purity green.
