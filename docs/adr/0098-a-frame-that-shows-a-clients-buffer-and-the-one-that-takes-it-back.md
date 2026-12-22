# D98 — A frame that shows a client's buffer, and the one that takes it back

**Date:** 2026-11-29
**Status:** accepted and tested: **572 tests, 0 failed**; gate 55 checks, 0 failed; purity clean.
Not yet run against a real GPU client (that is `vkcube` on the card).
**Slice:** phase 5, step 5g -- direct scanout, acting on D97's decision

D97 wrote the decision and nothing used it. This is the frame: when the decision engages,
the import of the client's dma-buf is named to the CRTC and flipped to, and the screen shows
the client's memory rather than a composite of it.

**What landed.**

- `DRM-SCANOUT-PRESENT-FRAMEBUFFER` -- a flip naming *any* framebuffer id, on both the atomic
  and legacy paths. It sets `DRM-SCANOUT-FRONT` to **NIL**, which is the honest answer: the
  index says which of *our* buffers the display is reading, and a direct frame is none of them.
- `ENSURE-VT-DIRECT-FRAMEBUFFER` / `RELEASE-VT-DIRECT-FRAMEBUFFER` -- the import's lifetime is
  the *screen's*, not the frame's: a descriptor is imported and named once while the client's
  buffer is what the plane shows, and both are given back when it stops being. A refused
  `ADDFB2` after the plane's own table said yes (a driver disagreeing with itself) drops the
  import and composites.
- `VT-OUTPUT-PRESENT-FRAME` -- the one call the presenter makes: the direct flip when D97
  allows it, `VT-OUTPUT-PRESENT` otherwise, with the lost-frame behaviour unchanged (D84).
- **Both transitions forget the buffer history** (`FORGET-VT-SCREEN-CONTENTS`): while the plane
  shows a client's memory, our buffers are not a description of the screen, so the first
  composited frame after the screen comes back paints whole -- the rule a lost frame gets.
- The frame log says `direct=t` on exactly the frames that were direct; the statistics line
  carries `direct=` beside `switches=`/`lost=`.

**The bug the test found.** `DRM-SCANOUT-NEXT-BUFFER` computed `(1+ front)` and crashed on the
first composited frame after a direct one, because `front` is NIL by design now. It answers
buffer 0 when the screen is showing none of ours: nothing is being read, so any will do, and 0
is the one `OPEN-SCANOUT` left programmed.

**One correction to D97.** The predicate required `DRM-SCANOUT-ATOMIC-P`; the requirement is
the *plane*, which is what carries the `IN_FORMATS` table the decision is made against. A screen
with no plane object is the legacy path, where a layout cannot be checked and direct scanout is
therefore not offered -- but that is the table's absence, not the commit call's.

**Evidence.** Two new tests (572 total). The first drives the presenter with a fullscreen
dma-buf client: the descriptor is imported once, named with the client's own width, fourcc,
stride, offset and modifier, and flipped to; `front` goes NIL; a second window ends it, the
framebuffer and the import are released, and the history is empty; nothing imports again while
something else is on screen. The second pins the log's shape both ways -- `direct=t` present on
a direct frame and absent (not false) on a composited one, with the front index rendered as
unknown rather than crashing.

**What this does not do.** It has not run against a GPU client: `weston-simple-shm` is shared
memory, which can never be a direct scanout, so the first real subject is `vkcube` and the first
real check is on the card. It also can never engage on a pixman session -- the pixman renderer
refuses to draw a dma-buf and the protocol is not advertised, which is D72's rule working, and
it means this feature waits on the GL renderer being the one in use. No damage-clip reporting to
the kernel, no async flips, no in-fence commits: those are D83's remaining leftovers and each is
its own slice.

**The lesson.** Making the screen show a client's memory is a change to *whose* buffer the
display is reading, so every piece of state that assumed "it is always one of ours" has to be
asked again -- here, the front index and the buffer choice, and the frame history that no longer
describes the screen. The test that found the crash was the one that walked the transition in
both directions, which is why it is worth writing the disengage path even when the engage path
is the interesting one.
