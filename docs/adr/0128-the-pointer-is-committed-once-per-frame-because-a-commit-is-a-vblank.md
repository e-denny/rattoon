# D128 — The pointer is committed once per frame, because a commit is a vblank

**Date:** 2026-11-30
**Status:** changed and tested: **611 tests, 0 failed**; `drm-gate` 55 checks, 0 failed;
`gate.sh` 27 passed, 2 skipped; `check-loads` and purity clean.  The card has not yet been
asked again -- the run that confirms it is D127's walk, repeated.
**Slice:** the asynchronous cursor update, which D83 listed as a leftover and D127 turned
into a requirement

D127's first successful walk put the pointer on the plane -- `cursor=plane` on all 9 frames
of `/tmp/cursor-scale2b.log` -- and made the session unusable in a new way:

    libinput error: event17 - PixArt Dell MS116 USB Optical Mouse: client bug: event
    processing lagging behind by 581ms, your system is too slow

**The cause is in D83's own docstring, and it is wrong.**  It says "a blocking commit does
*not* wait for a vblank or for the previous flip (...) what it costs is the plane's own
update and nothing else".  Measured against a moving pointer: a blocking atomic commit
completes when the change it made is on the screen, i.e. at the vblank that shows it --
~16 ms at this mode.  D83 got away with it because a *frame* already waits a vblank (the
page flip's event), so the cursor's wait hid inside the frame's; D112's tests are
`TEST_ONLY`, which programs nothing and waits for nothing; and D114's 641 on-plane frames
came from a compositor that was drawing at the card's rate anyway.  What had never
happened was an *idle* compositor with a plane-drawn pointer.

Then `inject-pointer-motion` did what D83 asked it to do -- "after a motion that no frame
will follow", call the backend so a drag does not wait for a client to damage something --
and every motion event became a vblank.  A 1000 Hz mouse is 16 s of waiting per second of
movement; libinput saw 581 ms of backlog and said so.  The pointer was correct, the plane
was working, and the loop was unusable.

**What changed.**

- **A motion asks for a frame; the frame asks the plane.**  The pointer's commit happens in
  `RENDER-FRAME`'s `SYNC-HARDWARE-CURSOR`, at the position the burst of motion events
  ended on.  A frame is already coalesced to one per reactor cycle (D24), so a burst costs
  one commit, at the last position, and that is the cadence the output has anyway: a
  pointer cannot be shown faster than the vblank it is shown at.  `INJECT-POINTER-LEAVE`
  follows the same rule.
- **`MARK-DIRTY` queues one idle per cycle, not one per ask.**  A 1000 Hz mouse asking for
  a frame per event would push a thousand idle closures into one cycle to do one render,
  which is consing on the input path.  The new `frame-idle-queued-p` flag is cleared when
  the idle *runs*, so a second ask in the same cycle costs a store -- and a mark that
  arrives while the frame is being drawn still queues the frame after it.
- **The wait is a number now.**  `DRM-SCANOUT-COMMIT-CURSOR` (and the dma-buf sibling) times
  its atomic commit: `cursorwait=` in the statistics line is the worst one in milliseconds,
  `cursor-slow-commits` counts the ones over 4 ms, and the first of them says once what the
  wait means (`format-cursor-commit-wait`).  D127's lesson about a silent NIL applies to a
  latency too: a cost nobody can read is a cost nobody fixes.

**What this costs, honestly.**  The plane no longer updates faster than the frame cadence.
A compositor with a plane-drawn pointer now prepares a frame per motion burst -- a frame
that paints nothing (`px=empty flip=none cursor=plane`) because the pointer is not in it.
That is the pre-D83 behaviour for the compositor and the plane's CPU saving is kept; what
is given up is "the pointer moves without the compositor doing anything", which is exactly
the thing a *synchronous* commit cannot afford.

**What this does not do.**  It does not make the commit asynchronous, which is the real
answer: `drmModeSetCursor`/`drmModeMoveCursor` (the legacy cursor ioctls, which exist to be
asynchronous and which every compositor uses for a hardware pointer) or an atomic commit
with `DRM_MODE_ATOMIC_NONBLOCK` and a completion event to coalesce against.  That is a slice
of its own with its own measurement -- can this card's legacy ioctl take a 64x64 picture and
a client's dma-buf handle? -- and this decision deliberately does not guess at it.  Nor has
any run yet shown `cursorwait=` on the card; the number is in place for the next one.

**The lesson.**  A synchronous syscall inside an event handler converts the *event rate*
into the loop's rate, and an input device's rate is not a compositor's.  The cadence of a
compositor is its frame: anything that must wait for the hardware belongs there, where the
wait is already being paid, and anything that cannot wait belongs in a commit that does not
wait at all.
