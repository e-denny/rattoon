# D283 — Triple buffering: a queued flip drawn while the previous one waits

**Context.** The phase-4 roadmap left triple buffering out because the VT presenter
waited for every flip synchronously: two buffers already avoided drawing into the
displayed buffer, and a third buffer only pays off when the next frame can be drawn
while the previous flip is still in flight.  The user asked for triple buffering, so
the presenter needed to be decoupled from the vblank wait rather than merely allocating
a third buffer and increasing every buffer's damage debt.

**Decision.** Make three scanout buffers the VT default and queue composited flips.

1. **The scanout separates queued flips from completed ones.** `drm-scanout` keeps a
   `pending` flip (buffer index, user-data and async flag); `DRM-SCANOUT-QUEUE-FLIP`
   queues without waiting, `DRM-SCANOUT-AWAIT-FLIP` retires it and makes it FRONT, and
   `DRM-SCANOUT-POLL-FLIP` retires it non-blockingly when the card descriptor is
   readable.  `FRONT` stays the buffer the display is still reading until the flip
   retires.  The atomic path gained `DRM-ATOMIC-QUEUE-PAGE-FLIP`; the legacy path
   already had `DRM-QUEUE-PAGE-FLIP`; `DRM-SCANOUT-PRESENT` remains synchronous as the
   two calls in sequence.  `DRM-AWAIT-FLIP` now sets foreign-CRTC completions aside and
   puts them back instead of dropping them, so several outputs sharing one card keep
   their completions.  `DRM-OPEN-SCANOUT` still accepts one to four buffers; the VT
   output defaults to three.  `DRM-SCANOUT-NEXT-BUFFER` chooses the first index that is
   neither `FRONT` nor `PENDING`; with only two buffers it waits for the pending flip
   first and keeps the old double-buffered behaviour.
2. **The VT presenter draws ahead and queues.** Each frame is still drawn into the
   target chosen by the preparer, so drawing overlaps the previous flip's wait.  In the
   presenter the previous pending flip is settled first (updating FRONT/FRAMES and
   firing its deferred presentation callbacks), then a composited frame with three or
   more buffers is queued and the presenter answers `:deferred`.  Direct scanout stays
   synchronous and settles a pending composited flip before its client framebuffer
   flip; a frame with nothing to present still settles the pending flip so its callbacks
   are not delayed until something changes.  A refused asynchronous flip is remembered
   and retried as a vsync queue; other refusals go through the existing recovery and
   lost-frame path.
3. **Callbacks wait for the flip that carried the frame.** `RENDER-OUTPUT-FRAME` passes
   the presenter's `:deferred` answer back to `RENDER-FRAME`; a surface drawn on a
   deferred output is queued on that output and its `SURFACE-PRESENTED` (frame callbacks
   and presentation feedback) fires from `COMPLETE-OUTPUT-PRESENTATION` when the flip
   retires.  A surface drawn on several asynchronous outputs is presented once, after
   every such output completes.  Buffers are still released immediately after drawing,
   as before.  Synchronous backends -- headless, nested and two-buffer VT -- never defer
   and are unchanged.
4. **Completion wakes the loop through the card descriptor.** `DRM-WATCH-DEVICE` lazily
   registers one reactor source per card descriptor, shared by every output on that
   card, and calls each watcher on readability; the watcher polls its pending flip
   without blocking.  The source is removed when the screen goes back.  Disable and
   blank answer any deferred callbacks and forget the queued flip; `DRM-CLOSE-SCANOUT`
   forgets a pending flip rather than waiting for a completion a VT switch may have
   taken away.  A reader's non-pollable fixture descriptor falls back to synchronous
   settlement and manual `VT-OUTPUT-SERVICE-PENDING`.
5. **Damage and copy repair follow the newest buffer.** The per-buffer accumulated debt
   from D133 already works for any buffer count.  `VT-OUTPUT-Copy-REPAIR` now finds the
   source buffer whose recorded frame is `NEXT-FRAME - 1` rather than the first buffer
   not equal to the target: with three buffers the buffer one frame old is not always
   the nearest in the vector.  The copy ceiling (D132) is unchanged.
6. **The frame log names a queued flip.** `FORMAT-VT-FRAME-LINE` gained `flip=queued`
   for a flip still in flight; its wait and gap fields remain the time spent in the
   presenter and since the previous queue.

**Consequences.** A VT session gets three scanout buffers by default, draws frame N+1
into the free buffer while frame N's flip is pending, retires frame N at the next
presenter or when the reactor source reports its completion, and fires frame N's
callbacks at retirement.  Two buffers remain available through `open-vt-output`'s
`:buffer-count` and retain the fully synchronous presenter.  Direct scanout remains
synchronous.  Known limits: a queued flip's frame-log line has no kernel completion
sequence until it retires and presentation timestamps still come from the compositor
clock rather than the kernel's tv_sec/tv_usec (the existing frame-timestamp roadmap item);
no CLI/configuration option exposes the buffer count beyond the framework keyword; and
no real-card walk was run for this slice -- the evidence is the synthetic and recording
device tests.

**Evidence.** `wayland.test.drm-modeset` grows by eight tests to 178: a three-buffer
scanout keeps a free buffer while a flip is pending, foreign-CRTC completions survive a
wait in arrival order, a triple-buffered frame defers callbacks until the flip retires
and a service wake completes it, three scanout buffers copy the debt from the newest
buffer, a queued frame line says so, disabling a triple output answers its deferred
callback, a VT output opens with three buffers by default, and the card descriptor's
shared reactor source wakes a watcher and unregisters with the last one.  The targeted
`drm tinywl multi-output tearing rattoon output-management` run reports 9 suites, 621
tests, 0 failed, 0 skipped; the full suite reports 57 suites, 1,623 tests, 0 failed,
0 skipped; `./scripts/purity-check.sh` reports `purity: ok`.
