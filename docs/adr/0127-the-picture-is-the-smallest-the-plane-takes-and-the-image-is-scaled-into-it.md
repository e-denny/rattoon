# D127 — The picture is the smallest the plane takes, and the image is scaled into it

**Date:** 2026-11-30
**Status:** changed and tested: **610 tests, 0 failed**; `drm-gate` 55 checks, 0 failed;
`check-loads` and purity clean.  The first run on card1 found a defect in the commit
itself (below) and drew the pointer from the frame; the vkms modeset gate was not run
(it needs a password).  The scale-2 walk has to be repeated after the fix.
**Slice:** the pointer on the cursor plane, both halves D112 left open -- the scaled
pointer, and a buffer shrunk from the plane's maximum to the size the pointer needs

D112 put the pointer on the plane by making its **buffer** the pointer: a 16x16 arrow is
written into the corner of a 256x256 picture whose other pixels are transparent, and the
whole buffer is committed 1:1.  Two sentences in its "what this does not do" were the
whole of the next job: a scaled pointer stays composited, and 240x240 of that picture is
cleared and scanned out for a 16x16 arrow.

**The rule this rests on is D110's measurement**, not a new one: this plane takes a whole
picture of at least 64x64 and at most 256x256, and it scales.  The floor is what makes a
small pointer's picture a *square on a ladder* rather than the pointer's own size.

**What changed.**

- **The picture is the smallest ladder step that holds the pointer.**  `DRM-CURSOR-PICTURE-SIZE`
  answers 64, 128 or 256 -- the three sizes D110 measured as accepted, and only those,
  because a driver that takes 100x100 and refuses 128x128 is a measurement nobody has
  made.  The capability is read once at open and kept on the scanout (`cursor-picture-max`):
  the question is asked per pointer change, and an ioctl per change is a syscall per motion
  for an answer that cannot change.  A pointer larger than the largest picture answers NIL
  and is painted, as before.
- **The plane's buffer is right-sized, and replacing it is D125's rule.**  `DRM-SCANOUT-ENSURE-CURSOR-PICTURE`
  is a generic function (D111's seam, used for the buffer this time) that makes the
  buffer the picture's size, replacing a different one: the old one is **hidden** before it
  is destroyed, because a framebuffer a plane is reading is not ours to release -- for the
  primary plane that mistake cleared the CRTC and refused every commit after it.  A fresh
  dumb buffer resets the clear bookkeeping, since a new mapping is not promised to be zero.
  `cursorbuf=` in the stats line counts the replacements, because right-sizing that churns
  is not a saving and the number is the only way a run can say which happened.
- **An image that is not the size it appears at is scaled into the picture.**  `CF.RENDER.PIXMAN`'s
  `SCALE-PREMULTIPLIED-BITMAP` (octets) and `SCALE-PREMULTIPLIED-BITMAP-ROWS` (a client's
  mapping and its stride) write the image at its device size into a vector kept on the
  output, which the existing upload then copies into the picture.  The op is SRC, not OVER:
  the vector is reused between motions, and a smaller pointer over a larger one has to
  *replace* it rather than blend with it.  Nearest neighbour, for D70's reason -- an integer
  scale is what a pointer meets, and an arrow should stay an arrow.  The commit is
  unchanged in shape, which is the point: `SRC = the whole buffer`, `CRTC = the buffer's own
  size`, one buffer pixel to one device pixel.  The 1:1 case keeps its direct row copy and
  pays nothing (D112's D-rows path), so this costs a scale only where D112 refused to draw.
- **A GPU pointer image is the one thing this cannot do, and it says so.**  Pixman reads no
  dma-buf, so a client's dma-buf cursor cannot be padded or scaled here: the size it appears
  at has to be inside the plane's rule already (64x64 up to the capability).  Outside it --
  a 24x24 GPU pointer, which is what D99's test used -- the frame paints the pointer, the
  reason is logged once, and `cursorerr=` stays zero because nothing was *refused*.  That is
  a decision the run can read, which is D102's argument from the other direction.  *Inside*
  it, the picture is the client's own size and not a ladder step, because that size is the
  client's choice: the ladder is for pictures we make, and a size between the steps is
  offered as-is and a refusal is counted (D121's rule applied to a pointer).

**The first run on card1, and the second answer to one question.**  `--drm --scale 2` on
`HDMI-A-1`, `/tmp/cursor-scale2.log`, 616 frames: **`cursor=frame` on every frame,
`cursorplane=0`, `cursorerr=0`, `cursorbuf=1`**, and `vt: no direct scanout (pointer)`
said so too.  Nothing was refused -- the plane was never asked.  The cause was a duplicate
source of truth inside the slice itself: the *upload* made the picture (64x64) and the
*commit* called `DRM-SCANOUT-ENSURE-CURSOR-BUFFER` with no size, which is the plane's
maximum, so every commit replaced the 64x64 buffer with a 256x256 one, zeroed the
"what the buffer holds" bookkeeping, and answered NIL at its first check.  A refusal would
have been counted and explained; a *NIL* is silent, which is why the only symptom was the
frame log's `cursor=frame`.  The commit now takes no size at all: `DRM-CURSOR-COMMIT-PICTURE`
reads the buffer it is about to show and its size, and nothing else decides the picture.
The regression test (`the-cursor-commit-shows-the-buffer-it-was-given`) asserts that reading
it asks the card for nothing -- one `:create-dumb` for one picture -- and that a bigger
picture replaces the buffer once and leaves "nothing to show" until the upload says what is
in it.

**What the tests changed.**  Five new ones, and three old ones changed meaning rather than
wording:

| test | what it now says |
|---|---|
| the built-in arrow reaches the plane | the arrow is uploaded at its own 16x16 and committed in a **64x64** picture at the pointer -- not 256x256 and not 16x16 |
| a dma-buf pointer is named, not copied | a 64x64 image is shown 1:1; a **128x128** buffer-scale-2 image is scaled by the plane to 64x64 (D110 measured that shape accepted); a 24x24 image is below the floor and is painted, with the reason recorded and no refusal counted |
| the picture is the smallest the plane takes | 16x16 and 64x64 answer 64; 65x65 and 100x30 answer 128; 256x256 answers 256; 257x64 answers NIL; on a plane whose maximum is the floor, only the floor exists |
| a scaled pointer is scaled into its picture | a 24x24 buffer-scale-2 cursor is uploaded at 12x12 from the scaler, not the row copy, and committed in 64x64 |
| a pointer buffer is replaced only when its picture changes | the same picture twice makes nothing; a bigger one makes one replacement, counted |
| the commit shows the buffer it was given | reading the picture makes no buffer, the size is the buffer's, and a replacement leaves nothing to show until an upload fills it |
| the scaler writes its own destination | each source pixel becomes a 2x2 block, the vector's old contents are gone, and a padded source (stride > width) scales as itself and never shows its padding |

**What this does not do.**  It has not been on a card: the recording scanout and the
reference renderer's pixels are the evidence, and the pass that would close it is a
scale-2 output with `cursor=plane` on every frame and `cursorbuf=` flat.  It does not scale
a *GPU* pointer image (no GL sampling path yet, so those stay painted), does not shrink the
picture below 64x64 for a tiny pointer (the plane's floor is the floor), and does not touch
the per-frame commit D111 noted as an optimization.  `CURSOR-PICTURE-MAX` is the capability
capped at 256, so a card whose plane takes 512x512 pictures gets 256 as its largest here.

**The lesson, twice.**  D112's two leftovers were both answered by taking the *picture*
rather than the *commit* as the unit of the fix: once the picture is a size the plane has
been measured to accept, both "the image is too small" and "the image is the wrong scale"
become "draw the image into the picture", and the commit -- the shape that took ten
decisions to get accepted -- does not change at all.  When a rule is a measurement, the
cheapest way to satisfy it is to make the thing being measured rather than to ask for an
exception to it.

And the first run then showed that "the picture" has to be one place.  The slice introduced
the size in two calls, and the one I did not touch believed the old default -- which is
exactly D111's lesson one level up: a seam is only worth what the *unwritten* half of it is
asked.  The recording scanout answered the commit, so no test ever executed the commit's
first three lines; the card did, on the first frame, and the frame log is what said so.
