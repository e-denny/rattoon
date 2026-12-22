# D125 — The triangle: direct scanout engages, a modeset repairs the screen, and the cause is ours

**Date:** 2026-11-30
**Status:** measured on card1 -- **direct scanout engaged, the picture was correct, 30 fps for
25 s**, `lost=3` total.  The refusal behind D122 is now identified and fixed; whether per-frame
direct scanout works is the next run's question.
**Slice:** the run that showed the client's rotating triangle

`/tmp/console18.log`, `/tmp/frames18.log`, the D118-D124 command.  The whole run in four lines:

    vt-frame f=3 ... cli=0,0,3840,2160 ... flip=ud=3/3 cursor=plane direct=t
    vt: the card refused an atomic commit (errno 22); it named: 68/plane FB_ID=150     x3
    vt: no direct scanout (commit): DRM-MODE-ATOMIC-COMMIT ... Invalid argument (errno 22)
    vt: the card refused an atomic commit (errno 22); it named: 68/plane FB_ID=160
    vt: a flip was refused (...); repairing the screen with a modeset
    vt: a modeset put our buffer back (the screen had shown #x34325258 + #x200000000401901,
        3840x2160) -- the flip before it was refused (...)

That is **four** refusals in total, one repair, and then:

    flips 145, 296, 446, 597, 748     at uptime 5, 10, 15, 20, 25 s   (30 fps)
    lost=3 (constant)   direct=1   cursorplane=151 ... 751   switches=0   fds=36 (constant)

and a client's rotating triangle on the screen.  So D122's repair works exactly as intended,
D123's line names the layout the screen had been showing, D124's list keeps the refusals from
repeating, and the session is stable afterwards.

**The cause, measured by what the log does not have to guess at.**  The three refusals of 150
are our own `ensure-vt-direct-framebuffer` replacing a buffer -- and it called
`release-vt-direct-framebuffer` *before* naming the next one, which released the framebuffer
**the plane was scanning**.  `drmModeRmFB` on a framebuffer in use makes the kernel clear the
plane, and from then on every commit for that CRTC is EINVAL until a modeset: that is why the
refusal names our own framebuffer (160) and why the modeset is what fixes it.  The detail that
confirms it is in D122's log rather than this one: `103/plane` -- the **cursor** plane -- was
refused in the same run, and nothing about a primary-plane framebuffer can refuse a cursor
commit; a cleared plane/CRTC can.

**What changed:** an on-screen framebuffer is now *retired*, not released, and freed only after
a flip has replaced it -- a direct flip, a composited one, or the repair's modeset -- and freed
immediately when the output is disabled.  Measured (in-process, no card): the recording device's
call log shows the flip before the `remove-framebuffer`, the replaced framebuffer is not
released while it may still be on the plane, and nothing is left retired after a frame reaches
the screen.  605 tests, 0 failed; `check-loads`, purity and `drm-gate` (55 checks) unchanged.

**What this does not do.**  It has not yet been shown that a client's *second* buffer can go to
the plane: the refusals in this run may have had that one cause, or two, and the next run's
`direct=` is what says.  It does not explain the flip back (160) separately; if that refusal
also had the same cause it is gone, and if not, the repair and the line are what remain.  It
does not test the other half of the gate -- direct scanout letting go on a popup -- which needs
a client that opens one.

**The lesson.**  "No longer needed" is a statement about the *last reader*, and for a
framebuffer the last reader is the plane, which reads it until the flip that replaces it
retires.  Freeing it one call early is not a smaller version of the right thing; it is the
kernel clearing the screen.
