# D268 — Cursor theme directories join their relative part onto a directory pathname

**What was wrong.**  After `(set-cursor :size 24 :theme "Adwaita")` was enabled in the
live configuration, the pointer became the built-in 24x24 table scaled by nearest
neighbour -- blocky and with two alpha values -- instead of the theme's anti-aliased art.
The live TTY2 session's eval channel showed `cursor-theme` was `"Adwaita"` and the output
was 3/2, yet `cursor-image :arrow` answered 24x24 octets with two distinct alpha values and
`cursor-theme-directories` answered
`("/home/.icons/edgar" "/home/.local/share/icons/edgar" ... "/usr/icons/share" ...)`.
`merge-pathnames` had read the bare strings from `$HOME` and `$XDG_DATA_DIRS` as *file*
names, putting the relative part before the last component, so `/home/edgar/.icons` and
`/usr/share/icons` were never searched and the theme lookup always missed.

**The decision.**  `cursor-theme-directories` now makes each base a directory pathname
before merging the relative part, through one small `under` helper, and the output is
normalised to trailing-slash directory strings.  The search order is unchanged:
`$XCURSOR_PATH`, `$HOME/.icons`, `$XDG_DATA_HOME/icons`, `$HOME/.local/share/icons`,
each `$XDG_DATA_DIRS/icons`, and `/usr/share/pixmaps`.

**Consequences.**  A configured theme is found where XDG and XCursor put it; the pointer
draws the theme's 36-pixel picture at 24 layout pixels on the 3/2 output with its
anti-aliasing intact, and Xwayland's own themed pointer is no longer the only smooth one.

**Evidence.**  `wayland.test.xcursor` adds
`theme-directories-join-onto-each-base` (exact directory list from controlled environment
variables) and `a-theme-is-found-through-the-default-directories` (files written under a
temporary `$HOME/.icons`, `$XDG_DATA_HOME/icons` and `$XDG_DATA_DIRS/icons`, found by
`cursor-theme-file` with no explicit directory list).  A fresh load on this machine reports
the correct directories and resolves `"Adwaita"`'s `left_ptr` under `/usr/share/icons`.
The full suite reports 48 suites, 1464 tests, 0 failed, 0 skipped.
