# D90 — A teardown that finds its descriptor closed is not a failure

**Date:** 2026-11-29
**Status:** accepted and tested: 560 tests, 0 failed. Not yet walked on hardware (needs a
VT switch away with a card in hand).
**Slice:** phase 4, exit-gate item 2 -- the first of D86's two open switch-path defects

D86 put the `close(2)` where it belongs, in the seat's disable path, and that path runs
**before** this compositor's own disable hook: `NULL-SEAT-DISABLED` closes every device the
seat handed out, acknowledges, and only then calls the on-disabled hooks, because libseat's
header says an unacknowledged disable is a disable the provider enforces by revoking the fds.
So the order is right and the consequence is unavoidable -- by the time `DISABLE-VT-OUTPUT`
runs at a VT switch, the card's descriptor is already closed, and `DRM-CLOSE-SCANOUT` takes a
dead number to the kernel.  Every ioctl it makes answers EBADF: the restore, the cursor
hide, each `RMFB`, each buffer destroy, the drop of master.  EBADF is not EACCES, so D84's
not-master tolerance did not cover it: all five went into `failures` and the first was
signalled, where `%call-hooks` swallowed it into `session-callback-errors` where nobody read
it.  A teardown that fails on every switch and is never reported is worse than one that
crashes.

**The fix, in three parts.**

1. `DRM-DESCRIPTOR-OPEN-P` is a new generic function, and the question it asks is not
   `DRM-DEVICE-OPEN-P`'s.  The latter is this object's bookkeeping -- `fd` is a number, so
   "open" -- and nothing tells the DRM object that the seat closed the file.  The new one
   asks the descriptor itself (`FFI:FD-OPEN-P`), and it is generic because it is a kernel
   fact a recording device has to be able to answer (D85's pattern).
2. `DRM-CLOSE-SCANOUT` asks it once, before the first attempt.  A closed descriptor means
   the card is not this process's any more: the kernel freed what the descriptor held when
   the seat closed it, the console programs the screen for itself, and there is nothing left
   to put back.  The teardown records the fact on the scanout
   (`DRM-SCANOUT-DESCRIPTOR-CLOSED`), corrects the two master bits that the missing
   `DROPFB`/`DRM_IOCTL_DROP_MASTER` would have cleared, and does no ioctl at all.
3. The `attempt` handler also judges EBADF, for the descriptor that was open when the
   teardown asked and closed by the seat before the next call reached the kernel.  That is
   the same fact arriving late, so it is recorded the same way and not signalled; a refusal
   that is neither `not master` nor `EBADF` is still a bug somebody has to see.

`VT-OUTPUT` counts these teardowns (`VT-OUTPUT-SEAT-CLOSED-COUNT`), and the statistics line
grew one field for them:

    tinywl: stats ... switches=1 lost=0 seatclosed=1 seat=10 input=9 ...

`seatclosed` should equal `switches` on this hardware, because D86 ordered the close before
the hook; a walk where it does not is a walk whose teardowns still had a descriptor, and that
is worth knowing before its frame numbers are read.  The descriptor itself is not closed
here: `CLOSE-VT-DEVICE` drops the number by hand for exactly this case, because a second
`close(2)` on a number the kernel has since reused would close somebody else's file (D86).

**Evidence.** Four new tests (560 total, 0 failed). A scanout whose descriptor is gone closes
with no restore attempted, no buffer destroyed, no refusal recorded, and both master bits
cleared; an EBADF mid-restore is recorded as the descriptor closing and is *not* mistaken for
a card another master took (D84's slot stays NIL); a refused restore on a card this session
never held is still signalled, so the tolerance did not widen into silence; and an output's
disable counts one seat-closed teardown while still counting the disable.

**What this does not do.** It does not fix D86's second defect: a client that can stall after
a switch back, leaving a stale screen, is untouched, and gate item 2 stays open until that is
understood and walked.  It takes nothing away from D84: a flip refused with EACCES is still a
*lost* frame, counted in `lost=`, because a frame that was drawn and not shown is a fact about
the frame, while a teardown with no descriptor is a fact about the descriptor -- the two are
counted separately on purpose.

**The lesson.** "The seat closed it already" is not an error to tolerate narrowly; it is the
*ordinary* state of a descriptor at the moment this teardown runs. D84 widened the tolerance to
one errno and the second errno arrived on the next switch, which is what a tolerance chosen from
the errno of the observed failure always does. Ask the resource what it is before asking the
kernel five times.
