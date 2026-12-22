# D83 — Atomic KMS, and the pointer on a plane

**Date:** 2026-11-29
**Status:** accepted and measured: clause 21's forty-nine checks without master on `amdgpu`, and
clause 22's **42 checks, 0 failed** on `vkms` -- the atomic modeset, the cursor plane shown, moved
and hidden, a scene frame, three atomic flips, the restore and the master drop. Four defects were
found on the way, two in the cursor plane's commit (its disable shape, its flag) and two in the
gate's own checks (a comparison that raced the kernel's console, a question asked after the
descriptor was closed)
**Slice:** phase 5f — atomic KMS and the cursor plane

Phase 5's list had "atomic KMS: property enumeration, test/commit, rollback" and
"planes: primary, cursor, overlay (cursor plane first)" as separate items, because they
are one interface at two sizes.  The screen was programmed with SETCRTC and moved with
PAGE_FLIP, and the pointer was composited into the same dumb buffer the CRTC scans out
of -- which works, and charges every pointer motion a whole frame: the scene is drawn
again, the buffer is flipped, and one vblank is spent showing a 24x24 image in a new
place.  A cursor plane is what the hardware has for exactly that, and there was no way
to reach it without atomic commits.

**Decision.**

1. **Atomic is asked for, not assumed.**  The kernel has no capability query for it: the
   only question is `drmSetClientCap(DRM_CLIENT_CAP_ATOMIC)`, so a device asks once,
   remembers the answer, and when the answer is no says why on the scanout
   (`drm-scanout-atomic-note`) instead of falling back silently.  Universal planes are
   asked for next to it, because a plane list without them is only the primary planes
   and a cursor plane then looks like hardware the card does not have.
2. **No property name is an assumption.**  Every atomic commit names properties that
   live in the driver's own table: the CRTC's `ACTIVE` and `MODE_ID`, the connector's
   `CRTC_ID`, the plane's `CRTC_ID`, `FB_ID`, `SRC_*` and `CRTC_*`.  They are read per
   object, cached on the device keyed by *object and object type* (an id is shared
   between kinds, and a plane's table read as a connector's is a wrong answer that
   caches), and a missing one is a refusal to try rather than a zero in a commit.
3. **A modeset is one request, tested before it is made.**  The connector's CRTC, the
   CRTC's mode blob and `ACTIVE`, and the primary plane's framebuffer and two
   rectangles go into one request; `TEST_ONLY` runs every check the kernel would and
   changes nothing, and the commit is *that request* with `ALLOW_MODESET`, so "the test
   passed" and "the commit is the one tested" are one statement.  The blob is destroyed
   after the commit, which holds its own reference.
4. **A flip is one property.**  The plane's `FB_ID` changes and nothing else does, with
   `PAGE_FLIP_EVENT|NONBLOCK` and no `ALLOW_MODESET`: a request the kernel would have to
   reprogram the timing for is refused rather than flashing the screen.  The completion
   carries the same per-device counter the legacy flip stamps, so the wait cannot be
   satisfied by an older flip's event.
5. **The fallback is a recorded answer, and rollback uses the same state.**  A driver
   without atomic commits, or a commit the kernel refuses, gets SETCRTC and PAGE_FLIP --
   and the scanout keeps the condition that caused it.  A failed atomic attempt is
   cleaned up by the same restore path a close uses, so a half-programmed screen is not
   a state this code can leave behind.
6. **The cursor plane is an ARGB8888 frame of the plane's own size.**  It is found by
   type among the CRTC's planes; its buffer is a dumb buffer at
   `DRM_CAP_CURSOR_WIDTH/HEIGHT` (256x256 on this card) created with **depth 32**,
   because `ADDFB` takes depth and bits-per-pixel and the pair picks the format -- 24/32
   is XRGB8888, whose fourth byte is padding, and a cursor drawn from one is an arrow in
   a black box.  An image is copied row by row out of a client's mapping (its stride, not
   ours) or out of our own arrow's octets, and shown with `SRC_*` over the image and
   `CRTC_W/H` at the size it should appear, which is what makes output scale and a
   client's buffer scale the same two numbers.  Hiding it is `FB_ID` 0.
7. **The compositor asks a mover, and the mover may say no.**  `compositor-cursor-mover`
   is the backend's function; `sync-hardware-cursor` answers `:plane` (the plane has the
   pointer: moved, shown or hidden) or `:scene` (the frame must paint one).  A motion the
   plane handled does **not** dirty the output, which is the whole point; a frame draws a
   pointer only when told to; and a change of hands invalidates the output once, because
   the frame on screen may hold the other kind of pointer in the other place.  A
   dma-buf cursor image, a wl_surface transform, or an image larger than the plane
   answers `:scene` and the software cursor draws it.  The scene grew a *second* flag for
   this rather than reusing the first: `cursor-visible-p` says whether a pointer should
   be seen (a nested session sets it to NIL because its parent draws one, D39) and still
   lets a client's own cursor image through, while `cursor-drawn-elsewhere-p` says a
   plane is drawing it and the frame must contain neither kind -- two questions that
   looked like one until a cursor plane asked the second.

Four defects were found while building it, and three of them were invisible in a passing
frame.  `drmSetClientCap` returns **0 on success**; a `plusp` test made every driver that
said yes look like one that said no, and the first probe reported `atomic: no` on a card
that commits atomically -- the fallback would have been the only path anybody measured.
The property cache was keyed by object id alone, so a plane's table read as a
connector's poisoned the answer for the caller that asked the right question.  And
`drm-failed` filled in a *stale* errno when a caller meant "the kernel did not name one",
so "object 60 has no property CRTC_ID" was reported with whatever the previous syscall
left behind (`errno 13`); it now takes `:errno nil` as a statement.  The fourth was a
defined-but-unexported `+eperm+`, which is one line and one reader error.

**Evidence.**  Clause 21 -- the no-master half, which runs on this machine -- grew twelve
checks and is **49 checks, 0 failed** on `amdgpu` (card1, 3840x2160, another master
presenting): universal planes list **11 planes** whose kinds come from each plane's own
`type` property (4 primary, 3 overlay, 4 cursor); the connected connector's CRTC has a
primary plane (60) that can sample XRGB8888 and has all ten properties an atomic commit
names, and a cursor plane (109) that takes ARGB8888 and nothing else; the CRTC has
`ACTIVE` and `MODE_ID`, the connector has `CRTC_ID`; a **complete modeset request** --
the same one `drm-atomic-set-mode` builds -- is marshalled and committed `TEST_ONLY`,
where the kernel answers **EACCES** because this process does not hold master, which is
the expected answer on a machine in use and proof that the request got as far as the
kernel's permission check; and the cursor plane's picture is **256x256**.  Nothing was
applied: the connector state in sysfs is identical before and after, the device reports it
was never master, and no descriptor leaked.  Clause 22 -- the master-taking half -- gained
the checks that can only run with a screen: that the mode was set atomically through a
named primary plane, and that an 8x8 ARGB image uploaded into the cursor plane, put down
at (8,8) and hidden again, with one upload and one move counted and no second upload.
Clause 22 **skips in the agent's own session** (it cannot take master), and the user ran it
on vkms: the screen was programmed by **one atomic commit through primary plane 35**, the
cursor plane (40, 256x256) took an 8x8 ARGB image, showed the pointer at (8,8), and counted
one upload and one move -- so the modeset, the flip-capable plane state and the cursor
plane's show path are measured.  **Hiding the pointer failed**, and the two
runs found two different defects in the same commit, one behind the other.  First:
`drm-scanout-hide-cursor` cleared only `FB_ID`, and the kernel refuses a plane with no
framebuffer that still names a CRTC and a rectangle (`enabling inactive plane without
framebuffer`, **EINVAL**) -- disabling a plane means clearing *everything* that makes it
enabled, `CRTC_ID` and both rectangles included.  Second, with that fixed: **EBUSY**, because
the commits were `NONBLOCK`, and the kernel's rule (DRM_ATOMIC_HELPER_SETUP_COMMIT,
`drm_atomic_helper.c`) is that *"userspace is not allowed to get ahead of the previous commit
with nonblocking ones"* -- a cursor plane gets exactly that traffic (show, move, hide, faster
than a commit completes), so a nonblocking hide straight after a nonblocking show is refused.
Cursor commits now **block**: the helper's only stall for a blocking commit is the commit
before last, so nothing waits for a vblank or for the previous flip, and what the ioctl costs
is the plane's own update.  A refusal that still happens is not allowed to reach the frame
path: `vt-output-sync-cursor` answers `:scene` (the frame paints the pointer), hides the plane
best-effort, and counts the refusal on the output (`vt-output-cursor-errors`).  The same run exposed two defects in the gate itself, both of the same kind: the
flip loop compared the event's user-data against the loop index and the frame count against
3, although the scene's own present had already taken one of each (`drm-device-flips` and
`drm-scanout-frames` are device counters, not loop counters), and the restore check expected
the saved framebuffer back even when the card no longer had it.  The second is the wreckage
of the first crash: a killed session leaves a CRTC naming a framebuffer the kernel freed with
the descriptor, so `drm-restore-crtc` now treats a saved framebuffer the card does not list as
a state that cannot be put back and restores the CRTC as off -- the same answer an
inconsistent state gets, for the same reason.  Suite **532 -> 540 tests** in twenty suites; gate **27 passed,
0 failed, 2 skipped**; clauses 26/27/28/29 = 13/30/12/33; parity headless 53, nested 62;
purity clean.

The third run went through: `hiding it turned the plane off`, `without uploading anything
again`, the scene's frame retired, **three atomic flips** with user-data 2, 3, 4 (the counter,
not the loop index), monotonic sequences 54735/54736/54737 and vblank timestamps, `the scanout
counted three more completed frames`, `closing the scanout restored and released: ok`, master
dropped, and the CRTC restored as off because it had been naming a framebuffer from a dead
process.  **42 checks, 1 "failed"**, and the failure was the gate's own last invariant, which
turned out to be wrong in two ways.  vkms has **kernel fbdev emulation** (`vkmsdrmfb` with
fbcon attached): dropping the last DRM master makes the console re-program the screen
*asynchronously*, so reading sysfs immediately afterwards reads the intermediate state (this
gate saw `disabled/Off`, then `enabled/On` a second later), and the console's restore itself
fails on a card whose CRTC names a framebuffer that has already been freed -- which is the state
vkms is in after *any* master exits, ours included, and the reason every run starts from
"framebuffer 56, 1024x768" with no framebuffers listed.  Two fixes, both about asking a
question that has an answer: the scanout now records `drm-scanout-restored-state` -- GETCRTC
taken by the close, while the process still holds the card -- and the gate compares that with
the saved state instead of racing the console; and the sysfs comparison waits until the state
stops changing, and when the saved framebuffer was dead it checks the part that is ours (no
connector's identity, plug state or mode table changed) and prints what the console did with the
power state.  A card whose previous session was killed is not a state anybody can restore, and
a safety check that races the kernel is not evidence of anything.

The fourth run went through the atomic sequence again -- hide, the scene's frame, three atomic
flips with user-data 2/3/4 and sequences 80624/80625/80626, the restore, master dropped -- and
then died on a one-line ordering mistake in the gate: the stale-framebuffer question asks the
card for its framebuffer list, and it was being asked *after* `close-drm-device`, so the answer
was `DEVICE-CLOSED` rather than an answer.  The question is now decided where the restore is --
the descriptor is open there -- and remembered for the comparison at the end.

The fifth run is the measurement: **42 checks, 0 failed**.  `a scanout opened on Virtual-1`, `the
mode was set atomically, through primary plane 35`, `the pointer has a plane 40 of its own
(256x256)`, `an 8x8 ARGB image fit the plane's buffer`, `the pointer is on the plane at (8,8)`,
`one upload and one move were counted`, `and hiding it turned the plane off`, `without uploading
anything again`; both buffers painted and read back at pitch 4096 with the driver's padding
untouched; `the scene's frame was retired: sequence 80623`; three flips retired with user-data
**2, 3, 4** and sequences **80624, 80625, 80626**, timestamps that only go forward, and `the
scanout counted three more completed frames`; `closing the scanout restored and released: ok`,
`master was dropped`, `the CRTC was naming framebuffer 55 from a dead process: restored as off`,
`and with no mode`, `the descriptor is closed`, `no descriptor leaked (6 before, 6 after)`, and
`no connector's identity, plug state or mode table changed` -- with the note that the card was in
the wreckage of a killed session and the console re-took the screen (`enabled` -> `disabled` on
the connector we had to switch off).  Four defects on four runs before that, two of them in the
checks rather than the compositor, which is the argument for running a gate somewhere it can
fail.

What this does not do: it does not measure the atomic path on a **real screen** -- vkms is a
kernel KMS driver with a virtual output, so the commits, the flips and the cursor plane are the
kernel's, but no hardware planes or display are involved, and card1 belongs to the session this
runs in; it does not measure the **compositor** using the cursor plane (`cl-tinywl --drm` with a
moving pointer), which is the `cursor=plane` half of the frame log and the next hardware run;
it does not use **overlay planes** (the third kind is listed and typed, and nothing assigns
one), so a fullscreen client still goes through the compositor's frame; it does not ask for
**async flips**
(`DRM_MODE_PAGE_FLIP_ASYNC`), **in-fence** commits, explicit plane **rotation**, `pixel
blend mode` or `zpos`; it does not give a **dma-buf cursor image** to the plane (that
needs a GEM handle and a framebuffer over the client's buffer, and a lifetime to argue
about); and it does not make a cursor update asynchronous -- a motion is one blocking-on-
completion-free commit per motion event, which is two syscalls and no frame, not zero
syscalls.

The lesson: a fallback that works hides a success test that is inverted.  The first probe
of this slice said `atomic: no` on a card whose driver is amdgpu, everything still drew,
and only reading the capability's *convention* (0 means yes) explained it -- so a
fallback needs its own evidence, which is why the reason is now on the scanout and in the
gate.  And the second half: a property table belongs to an object *and* its type, which is
the kind of key a cache gets wrong quietly and a `(BUFFER . SHM-TEXTURE)` cache gets right
because it never had a second kind in it.
