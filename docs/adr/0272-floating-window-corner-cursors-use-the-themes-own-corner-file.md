# D272 — Floating-window corner cursors use the theme's own corner file

**Context.**  Resizing a floating window showed the right diagonal-resize cursor at the
top-left and top-right corners but the wrong corner at the bottom two.  `rattoon`'s
gesture shapes had only two corner names, `:nwse` and `:nesw`, and looked up
`top_left_corner` and `top_right_corner` respectively.  X cursor themes such as Adwaita
distinguish four corner files -- `top_left_corner`, `top_right_corner`,
`bottom_left_corner` and `bottom_right_corner`, each pointing out of its own corner --
so using the top-right and top-left files for the bottom-left and bottom-right corners
showed a NE arrow at the bottom-left and a NW arrow at the bottom-right.

**Decision.**  Give floating-window corners four oriented shapes in
`rattoon/src/cursor.lisp`: `:nw`, `:ne`, `:sw` and `:se`.  `cursor-shape-for-edges` now
returns the exact corner rather than collapsing onto the two diagonals.  Each corner's
theme search list names its own X cursor file first (`top_left_corner`,
`top_right_corner`, `bottom_left_corner`, `bottom_right_corner`), then the corresponding
`nw-resize`/`ne-resize`/`sw-resize`/`se-resize` alias, then the shared CSS diagonal
(`nwse-resize`/`nesw-resize`) for themes carrying only the CSS names.  The built-in
tables keep the two symmetric diagonal pictures, and the four corner names share them
(`:nw` and `:se` use `:nwse`; `:ne` and `:sw` use `:nesw`), so a session without a theme
draws the same diagonal arrows as before.

**Consequences.**  A theme with distinct corner cursors now draws the bottom-left with
`bottom_left_corner` and the bottom-right with `bottom_right_corner` while the top
corners keep their correct files; a theme lacking one of those falls back to its
resize alias or shared diagonal, then to the built-in diagonal.  The older `:nwse` and
`:nesw` names remain accepted by `cursor-image` for callers that used them.

**Evidence.**  `wayland.test.rattoon` adds a theme fixture with four differently
coloured corner files and asserts each `:nw`/`:ne`/`:sw`/`:se` picture comes from the
matching file, and the floating-window pointer test now checks all four corners
select `:nw`, `:ne`, `:sw` and `:se`.  The rattoon suite reports 305 tests, 0 failed;
the full suite reports 52 suites, 1542 tests, 0 failed, 0 skipped.
