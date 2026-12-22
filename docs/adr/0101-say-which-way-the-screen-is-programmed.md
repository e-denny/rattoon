# D101 — Say which way the screen is programmed

**Date:** 2026-11-29
**Status:** added and tested (574 tests, 0 failed); the line answered a question on its second run.
**Slice:** the hardware attempt at direct scanout (D98) that did not engage

D98's first run on the card with `weston-simple-egl` drew 859 frames at a steady flip rate
(`flip=ud` on every one, no lost frames, no stalls) and never once said `direct=t`.  The frame
log says why, in two fields:

| evidence | meaning |
|---|---|
| `cli=0,0,250,250` on 856 of 859 frames | the client's surface is **250x250**; `-f` was asked for and ignored |
| `cursor=frame` on **all** 859 | the pointer is painted into the frame, so no cursor plane is in use |

Both refuse by design (D97): the buffer does not cover the output, and a pointer the scene has
to paint is a reason to composite.  And both trace back to one unanswered question -- *did this
screen take the atomic path?*  The atomic path is what reads the plane list, the plane's
`IN_FORMATS` and the cursor plane; the legacy `SETCRTC`/`PAGE_FLIP` fallback carries none of
them, so every plane-shaped feature is silently absent.  `DRM-SCANOUT-ATOMIC-NOTE` has held the
reason since D83 -- and nothing logged it.

**What landed.** `LOG-SCREEN-PATH`, called when the output opens and again whenever a cable
change reprograms it, writing one line:

    tinywl: screen by atomic commits
    tinywl: screen by legacy SETCRTC/PAGE_FLIP (the driver has no atomic commits)

That line is the difference between "the cursor plane does not work" and "this run never had a
cursor plane", and it is the reason the next run is worth thirty seconds.

**The second finding, and it is a feature gap rather than a bug.** Nothing in the tree maps
`xdg_toplevel.set_fullscreen` to anything: the server's method logs `set_fullscreen ignored: no
layout yet` at `:debug` and returns, on purpose, since phase 3 had no output layout.  So a client
that asks for fullscreen stays whatever size it was, which is why `weston-simple-egl -f` is a
250x250 window.  Direct scanout's first clause -- "a fullscreen client" -- needs that implemented:
the request recorded on the toplevel, a policy hook dispatched on the surface (D7's pattern, as
popups do), a configure carrying the `fullscreen` state at the output's size, and unset restoring
the size.  That is its own slice and the natural next one.

**What this does not do.** It does not implement fullscreen, and it does not put the pointer on
the plane: it makes both visible.  Until the line says `atomic commits`, `cursor=plane` and
`direct=t` cannot appear at all, whatever the client does -- and that is worth knowing before
anybody reads a frame log looking for them.

**The lesson.** A fallback that works is a feature set that disappears quietly; D83 wrote that
down after the atomic capability probe was read backwards, and the same shape recurred here with
nothing logging the choice at all.  The evidence a fallback needs is one line, said once, in the
run it happened in.
