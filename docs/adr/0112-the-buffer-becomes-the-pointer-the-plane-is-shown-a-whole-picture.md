# D112 — The buffer becomes the pointer: the plane is shown a whole picture

**Date:** 2026-11-29
**Status:** changed and tested (586 tests, 0 failed); the card's answer is the next run's.
**Slice:** the cursor plane -- D110's rule, implemented as a commit shape

D110 measured the rule: picture and destination of **at least 64x64**, at most 256x256, and
this plane scales.  Every refusal this session chased follows from the size, and the framework
had been sending `SRC 16x16` cropped out of a 256x256 buffer -- a shape no plane on this card
accepts, because a whole framebuffer shown at its own size is the only thing the plane takes.

**What changed.** `DRM-SCANOUT-COMMIT-CURSOR` now commits the **whole buffer**:

    SRC  = 0,0,<buffer width>,<buffer height>
    CRTC = pointer - hotspot, <buffer width>, <buffer height>

One buffer pixel to one device pixel, no crop and no scale.  The pointer's image is written
at the buffer's origin, so a 16x16 arrow reaches the screen as a 16x16 arrow in the corner of
a 256x256 picture whose other 240x240 pixels are transparent -- the buffer *becomes* the
pointer instead of the pointer being cut out of the buffer.  Three supporting pieces:

- the buffer is cleared to transparent once, because the plane now scans the padding and a
  fresh dumb buffer is not promised to be zero;
- it is cleared again whenever the picture **shrinks**, because a smaller image cannot cover
  the larger one before it -- a count of clears (`cursor-clears`) makes that observable, and
  growing needs no clear;
- the method answers **true or NIL**: NIL when the size the pointer should appear at is not
  the size of the picture, because showing the buffer whole would then scale it by a factor
  nobody asked for.

**What the NIL costs, and why it is the honest trade.**  The plane shows a picture at its own
pixel size, so a pointer that needs a scale -- an output at scale 2, a client whose cursor is
buffer-scale 2 -- would appear at the wrong size on it.  Those pointers keep the scene's
cursor, which scales them correctly, and the run says so once:

    vt: the pointer would appear 12x12 but its picture is 24x24, so it is painted: the plane
    shows a picture whole (D112)

That is a decision and not a refusal, so it does not touch `cursorerr`.  The measured scaling
D110 found is what the *next* slice can use: pre-scaling the image into the buffer at its
device-space size makes the commit stay 1:1 and lets those pointers onto the plane too, which
is why this shape is the right one to build on.

**Evidence.** Six cursor tests (586 total, 0 failed).  The two new ones are D112's: a
buffer-scale 2 pointer answers `:scene` with `cursor-scaled-p` set and `cursorerr` untouched,
and the shrink rule is a sequence -- clear on first write, no clear on growth, clear on
shrink, no clear when the same size repeats.  `check-loads` clean; `drm-gate` 55 checks.

**What this does not do.** It does not scale, so scaled pointers stay composited.  It does not
shrink the buffer to the smallest legal square: 256x256 is committed for a 16x16 arrow, which
the card accepts (D110 measured exactly that shape) but which clears and scans more than it
needs to.  And nothing here has been run on the card yet -- the shape is the one D110 accepted
`TEST_ONLY`, which is strong evidence and still not a measurement.

**The lesson.** Three probes went into deciding whether to change the *pictures*, the
*rectangles* or the *plane*, and the answer was none of those: it was that this framework has
one rule for every plane ("show the buffer") and had made an exception for the cursor plane
without ever having measured the exception.  The commit that works is the boring one.
