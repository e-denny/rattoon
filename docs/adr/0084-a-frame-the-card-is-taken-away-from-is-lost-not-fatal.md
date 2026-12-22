# D84 — A frame the card is taken away from is lost, not fatal

**Date:** 2026-11-29
**Status:** accepted; the crash was measured on `card1` and the fix is seven unit tests and the
suite at **547 tests, 0 failed** in twenty suites. Hardware confirmation is the four-hour soak
that follows (D85): every frame of it is a frame a VT switch could have killed.
**Slice:** phase 4, exit-gate item 2 — the half the soak found before the soak ran

The first attempt at the four-hour soak died four seconds in, and the log is the whole
diagnosis:

```
09:40:35  tinywl: drm session on /run/user/1000/tinywl-1, 3840x2160
09:40:35  tinywl: stats uptime=0s rss=147856kB fds=34 frames=1 partial=0 flips=1 ...
09:40:35  client 1: toplevel 10 mapped (title "simple-shm")
09:40:39  simple-shm exiting / client 1: disconnected
09:40:39  tinywl: DRM-MODE-ATOMIC-COMMIT on /dev/dri/card1 failed: Permission denied (errno 13)
```

and the kernel's and the desktop's logs say what was happening in that fourth second: the VT
was switched away from tty2 back to the session on tty1, `umbriel` re-enumerated the connector
and modeset it again (`connector HDMI-A-1: Requesting modeset`, then one `Failed to destroy
blob: Operation not permitted` from *its* side), and the tinywl that was presenting on tty2
lost the screen.

**A VT switch drops DRM master in the kernel before any userspace is told.**  The console's
`drm_vt_switch` releases the master of the file whose VT went inactive, and logind's
`PauseDevice` -- the thing libseat turns into a disable callback -- arrives afterwards, over
D-Bus.  So there is a window, milliseconds wide, in which the screen is somebody else's and the
compositor has not been told, and *every* ioctl that needs master in that window answers
EACCES: a flip's commit, a cursor plane's commit, a restore.  This project treated all of them
as errors.  The frame path signalled the EACCES straight out of `run` and `main` exited 2; the
teardown would have signalled the same thing a moment later, because the restore it performs
after a switch away is guaranteed to be refused.  So the compositor died either way, and it did
so **without giving the screen back** -- the shape of failure the whole VT backend exists to
prevent.

The 2026-11-27 walks (D60, exit-gate item 2) survived it because an idle desktop has almost no
frames in flight: `--drm` was walking keystrokes and `Alt+Esc`, and the chance of a switch
landing between a draw and its flip was tiny.  A client animating at 60 fps makes that window
the *steady state*: 60 attempts a second, one of which will be in flight when the key is
pressed.  The soak did not fail because it ran for four hours; it failed because it was the
first test that ever drew continuously while a VT switch happened.  Item 2's gate is an
impression until this is fixed, and the fix is D84's decision.

**Decision.**

1. **"Not master" is one predicate, and it is asked of the condition.**  `drm-error-not-master-p`
   answers whether a `drm-error` carries EACCES, which on a commit, a restore or a drop can only
   mean this descriptor is not the master.  It is deliberately not EINVAL: a drop-master answers
   that when *nobody* holds the master either, and a caller may only explain it with other
   evidence, which is what the close does below.
2. **A flip refused or never retired is a lost frame, and a lost frame is counted.**
   `vt-output-present` is the presenter's present: a commit refused with EACCES, or a flip whose
   completion the display never delivered (`:await-flip`, no errno), answers `:lost` and
   increments `vt-output-lost-frames`.  Everything else the kernel refuses is still signalled --
   a commit it could not parse is a bug somebody has to see, and a compositor that treats every
   refusal as "the card left us" would hide exactly the class of defect a soak is for.
3. **`sequence - flips` is what makes a lost frame visible.**  The statistics line already
   prints frames prepared and flips completed, so a lost frame widens the same gap a page-flip
   stall does: the run's own numbers say whether it lost none.  The frame log says `flip=lost`
   in the line, because "drawn and not shown" is not "nothing to show" (`flip=none`) and a log
   that could not tell them apart could not describe this failure.
4. **The history is forgotten when the screen stops being trustworthy.**  The frame drawn into
   the buffer when the flip failed holds pixels nobody saw, while the display still shows the
   frame before it, so `forget-vt-screen-contents` drops the two buffer tables and the two-frame
   change history and keeps the frame count.  The next frame paints whole and presents.  This is
   the answer D63's resume already gives ("the pixels on the screen belong to memory that may
   not have survived") for the same reason, and the first version of the fix did not give it:
   the presenter test showed the next frame deciding it had nothing to do, because the buffer
   *did* hold the frame -- the display had simply never taken it.
5. **The teardown records rather than signals, and only for a card it had.**  `drm-close-scanout`
   still attempts everything in KMS's order and still signals the first failure -- except when it
   has taken master and a refusal says it no longer has it.  Then the restore and the drop are
   the switch doing its job: the screen is already somebody else's, the console programs it for
   itself, and the kernel frees what the descriptor held.  Those refusals go on the scanout
   (`drm-scanout-master-loss`, `drm-scanout-release-refusals`) as evidence and are not signalled.
   D55's rule is preserved where it was written for: a restore refused on a card this session
   *never* held is still an error, and there is a test for each half.
6. **The seat's pause is still what gives the screen back, and no fourth state was invented.**
   The first design for this was a `screen-lost-p` flag with `enabled-p` answering NIL through it,
   so that frames would stop until the enable hook ran again.  It was dropped: logind's pause
   arrives within a millisecond or two and `disable-vt-output` is what
   `vt-output-enabled-p` is defined by, so a flag would have been a second answer to "is this
   screen ours" -- and the flag would also have been the thing that let `enable-vt-output`
   early-return on an output that still needed programming.  What the window costs instead is a
   few lost frames, counted.
7. **The statistics line says `switches=` and `lost=`.**  A four-hour run whose VT was taken away
   halfway is not four hours of flips, and the log should say so rather than leaving it to be
   inferred from a frame rate: `switches` is the seat's disable count and `lost` is the frames
   drawn and not shown.

**Evidence.**  Seven new tests in `wayland.test.drm-modeset` and one extended stats test:
EACCES-is-not-master (with EINVAL and a plain error as the negatives); a flip refused with EACCES
is a lost frame, the scanout does not claim a flip the display never got, the frame log says
`flip=lost`, and **the next frame flips** once the screen is ours again; a flip whose completion
never comes is lost too (`:await-flip`, `timeout-ms 0`); a flip refused with EINVAL is still
signalled and is *not* counted as a lost card; a teardown on a card the switch took closes without
signalling, attempts the restore, records `drm-scanout-master-loss`, and still gives master up; a
teardown refused on a card this session never held is still an error; the frame line's
`flip=lost`.  The whole suite is **547 tests, 0 failed** in twenty suites (540 before), the image
is purity-clean, and the recording card's flip refusal grew an errno so that "refused" and
"refused because the card is not ours" are different tests.

**What this does not do.**  It does not make a soak survive an *arbitrary* card theft: if
something takes master and the seat never delivers a disable, the compositor loses one frame per
attempt for as long as it lasts, counted and visible, and recovers only when an enable callback
programs the screen again.  It does not change what happens when the *enable* finds a card it
cannot program -- `enable-vt-output` still closes the descriptor and re-signals, because a screen
that cannot be taken on a VT we own is a different failure from one that was taken away.  And it
does not explain the one spurious `cables=1` in that first second: the soak's own poll found the
connector's key different from what was recorded when the screen was programmed, reprogrammed it
once, and never again -- the kernel re-probes a connector after a modeset and the mode list it
answers with is not always the one it answered with before.  A single reprogram at startup is
benign and counted; if a later run shows it recurring, it is its own slice.

**The lesson.**  The failure mode was named in D59's own words -- "a VT switch revokes the screen
under a running compositor" -- and every test of it was written as a *sequence*: switch away, then
switch back, then check.  The bug lived in the part a sequence cannot express, the microseconds
where the revocation has happened and the notification has not, and only a workload that never
stops drawing could keep that window occupied long enough to hit it.
