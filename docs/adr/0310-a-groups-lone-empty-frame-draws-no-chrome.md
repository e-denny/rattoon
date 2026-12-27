# D310 — A group's lone empty frame draws no chrome

**Date:** 2026-12-27
**Status:** accepted; unit tests only, no hardware needed.
**Slice:** screen settle (`rattoon/src/settle.lisp`, `tests/unit/rattoon.lisp`,
`docs/config-and-control.md`)

**Context.** Every group is born with one empty frame so the first client has somewhere
to go (D144), and closing the last client leaves that same frame behind.  The settle
pass treated every empty frame as a slot to paint, so a fresh desktop — or a fixed empty
workspace — drew a full-region frame background, border and bar over the wallpaper.
With translucent chrome and a wallpaper behind it, the user reported the first desktop
as an empty frame obscuring the picture.  The empty slot the user makes by splitting is
different: that frame is a visible target the next launch can fill.

**Decision.**

1. **`PLACEHOLDER-FRAME-P` names the implicit frame.** A frame is a placeholder when it
   is empty, is not one of the group's floating frames, and the group's tiled tree has
   exactly one frame.  That is the group's starting frame and the frame a closing client
   leaves behind, not a leaf the user split.
2. **The settle pass hides a placeholder's chrome.** `SETTLE-GROUP` and `REFRESH-GROUP`
   pass `CHROME-VISIBLE` to `SYNC-FRAME-CHROME` as the layout's visibility and not a
   placeholder.  The frame still exists in the model, still takes a layout rectangle,
   and still appears in `SHOWN-FRAMES` and the arrangement with the layout's `:VISIBLE`,
   so placement, hit-test queries and the overview keep their one answer.  When the
   first client joins, `PLACEHOLDER-FRAME-P` turns false and the chrome is drawn as
   usual.
3. **Split empty slots keep their chrome.** A group with two or more tiled frames draws
   every empty leaf, because those are slots the user arranged and may focus or drop a
   window into (D144).

**Consequences.** A fresh desktop shows the wallpaper and panels with no frame overlay,
and switching to an empty fixed group likewise leaves the desktop alone.  Splitting an
empty frame still shows the two slots with their borders and bars.  No model or protocol
state changes; only chrome visibility in the settle pass.

**Evidence.** `wayland.test.rattoon` adds
`a-placeholder-empty-frame-draws-no-chrome` and updates the existing empty-slot tests:
`a-split-empty-frame-still-shows-its-bar`, `a-hidden-group-takes-its-chrome-with-it`,
`a-commit-in-a-hidden-group-does-not-bring-its-chrome-back`,
`a-group-drawn-for-the-first-time-puts-its-frame-at-the-margin` and
`a-requested-focus-change-with-nil-clears-an-empty-group`.
