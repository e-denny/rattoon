# D130 — A configure is sent once per cycle, because a configure is a buffer allocation

**Date:** 2026-11-30
**Status:** changed and tested: **614 tests, 0 failed**; `gate.sh` 27 passed, 2 skipped
(including tinywl parity, which failed on the first version of this and found the defect
below); `drm-gate` 55 checks; `check-loads` and purity clean.  Not yet walked on the card.
**Slice:** the resize path, found by the fourth walk (D129)

The fourth walk (`/tmp/cursor-scale2d.log`) answered the pointer question -- `cursor=plane`
on all 641 frames, `cursorwait=0.0ms` (the atomic fallback was never used), and the window
moved with damage and flips instead of not moving at all -- and left one complaint:

    when resizing the terminal, a significant delay while the terminal resize
    catches up to the position of the mouse

**A configure is not a message, it is a buffer allocation.**  `xdg_toplevel.configure`
tells a client what size to be, and a client that honours it allocates a pool and a buffer
that size and redraws.  At 1000 Hz a drag asked for a new size on every motion event --
`grab-resize` fires whenever the size changes, and during a drag it changes every pixel --
so weston-terminal was sent hundreds of configures a second for a 3228x2252 surface.  It
spent the drag reading sizes and allocating buffers, and caught up with the hand only after
the drag stopped.  That is the delay the fourth walk reported, and it is *worse* than the
pointer ever was: the compositor was fast, the client was drowning.

**What changed.**  `REQUEST-CONFIGURE` replaces the immediate `SEND-CONFIGURE` on the
resize and activation paths: the *size* is remembered on the shell, one idle per reactor
cycle sends it, and the cycle is the frame -- so a drag sends one configure per frame, at
the size the burst of motions ended on.  The serial, the pending-ack list and the event
itself are still made by `SEND-CONFIGURE` at send time, so a coalesced configure is an
ordinary configure in every other way.

**The defect the parity gate caught in the first version.**  `SET-TOPLEVEL-ACTIVATED` built
its configure from `XDG-TOPLEVEL-CONFIGURE-WIDTH/HEIGHT` -- the size *last sent* -- so a
focus change in the same cycle as a pending resize shipped the old size and superseded the
drag's (the client came back 200x150 in a 240x180 drag).  Two sources of truth, again.
`TOPLEVEL-WANTED-SIZE` answers the pending request's size when there is one, and the state
array is now taken by `REQUEST-CONFIGURE` at *send* time rather than at request time, so a
focus change between the ask and the end of the cycle is in the configure that goes out.

**What the tests show.**  A new unit test drives three requests in one cycle and asserts one
configure, carrying the *last* size, and nothing queued afterwards; the tinywl activation
test now advances a cycle before reading the configure (that is the interface now), and the
full-parity gate -- a real client, a real drag, `resize width: 240, height: 180` printed by
the client -- is the end-to-end check that caught the stale-size bug.

**What this does not do.**  It has not been on the card.  It does not coalesce *motion*
events to a client (a pointer must see every motion; a resize only needs the last size), and
it does not stop a client from allocating per configure -- it stops asking so often.  A
client that is slow to redraw still trails the drag by its own redraw time; what is gone is
the queue.

**The lesson.**  "Coalesce to the frame" is the same rule three times now -- the plane's
commit (D128), a configure (D130) -- and the reason is always the same: a compositor has one
clock, and anything that causes a *client* to allocate or a *device* to wait belongs on it.
The parity gate was worth more than any of the unit tests here: the stale-size bug lived
between two functions that each looked right.
