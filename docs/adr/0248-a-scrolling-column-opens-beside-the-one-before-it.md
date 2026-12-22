# D248 — A scrolling column opens beside the one before it

**What was wrong.** With one half-width terminal on workspace 4 and a second launched,
the strip scrolled the second column to the left edge, so the two terminals overlapped
nothing and the right half of the screen stayed empty. The offset was `sum of the widths
before the focused column`, which put the focused column at the region's left inset no
matter how much of the strip would have fitted to its left: a strip of two half-width
columns was laid out at `-640` and `0` in a 1280-wide region, with the focused window on
the left and nothing on the right.

**The decision.** The strip is shifted by the focused column's overflow, not by everything
before it: `offset = max(0, (widths and gaps up to and including the focused column) -
region-width)`. While the columns fit, the offset is zero, so the strip starts at the
region's left inset: a first half-width window takes the left half, a second opens beside
it on the right, and the screen is full. Once they do not fit, the focused column ends at
the region's right edge: a third half-width column puts the second on the left and takes
the right, pushing the first off the left edge. `scrolling-strip-offset` is that one
arithmetic, used by `layout-frame-rects` and `layout-boundaries` so the draggable line and
the rectangles cannot disagree. Moving the focus follows the same rule -- the focused
column is the one the strip scrolls to show -- so there is still nothing cached: the
offset is a sum of widths recomputed from the focus.

The boundary line follows the anchor. The focused column's left edge is the line when it
has a column before it (the right-anchored case), and its right edge is the line when it
is the first column; `layout-boundaries` returns `:side :left` or `:right` and the
focused column's other edge as `:origin`, and `resize-boundary` measures the width the
drag writes from that edge -- dragging the left edge leftward widens the column, the same
pixels `adjust-column-width` writes.

**Consequences.** On a scrolling workspace the screen fills from the left: the first
window is on the left, every new window opens to the right of the previous one, and the
strip only scrolls once the columns no longer fit. A half-width third column hides the
first and leaves the second and third side by side. A column whose extent is less than
half still starts at the left inset while the strip fits, so a strip of three third-width
columns is shifted only when the fourth arrives. The overview uses the same arithmetic,
so its picture is still of the strip rather than of the visible part of it.

**Evidence.** `wayland.test.rattoon`'s `a-new-scrolling-column-opens-beside-the-one-before-it`
takes a 900-wide region with `:default-extent 1/2` and checks the three client nodes at
x = `0`, `450` and `-450` with the focus on the newest;
the strip's own tests in `wayland.test.windows` now expect the right-anchored offsets
(`-500/0/500` for three half-width columns in 1000, `-400/300` for 700-wide columns in
1000). A headless session with the user's configuration and three `kitty` clients reports
frames at `(0 8 1272 1424)`, `(1280 8 1272 1424)` and `(-1280 8 1272 1424)`, each
client's node inside its frame and the focused column's frame active. What is still owed
is the walk: open two then three terminals on workspace 4 in the session and see the
second fill the right half and the third push it left.
