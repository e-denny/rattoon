# D284 — Frame callbacks report the kernel's real presentation timestamp

**Date:** 2026-12-20
**Status:** accepted; unit/recording tests only, no real-card walk.
**Slice:** frame callbacks with the kernel's real timestamps (phase 5 leftover)

**Context.** `wl_callback.done` and `wp_presentation_feedback.presented` are supposed to
tell a client when its pixels became visible.  The DRM page-flip completion event already
carries the vblank's `tv_sec` and `tv_usec` in CLOCK_MONOTONIC, parsed by
`parse-drm-events`, but `surface-presented` ignored it and sampled `monotonic-now` when
the compositor got around to firing callbacks.  That includes event-loop wakeup latency
and, with D283's queued flips, the delay until the next presenter or reactor watcher reads
the completion -- so the clock a client schedules from was the loop's, not the display's.

**Decision.** Carry the completion event's timestamp to both presentation consumers and
keep the compositor clock as the fallback.

1. **One presentation instant, optional at the server seam.** `SURFACE-PRESENTED` and
   `SURFACE-PRESENTED-NOTED` take `&key time` in CLOCK_MONOTONIC seconds; `NIL` means
   the current `monotonic-now`.  The default method samples it once and gives the same
   value to `FIRE-FRAME-CALLBACKS` (converted to 32-bit milliseconds) and to
   presentation feedback (converted to seconds/nanoseconds), so the two answers for one
   presentation agree.  Callers that omit `:time` keep the previous behaviour.
2. **DRM converts the event in one place.** `DRM-EVENT-PRESENTATION-TIME` returns
   `tv_sec + tv_usec / 10^6` for a `:FLIP-COMPLETE` event and `NIL` for anything else
   (a lost flip, a vblank, a missing event).  The float keeps the kernel's microsecond
   resolution in the CLOCK_MONOTONIC range the presentation clock uses.
3. **The VT presenter passes it through both routines.** Synchronous composited frames
   and direct scanout return the completion event, and the presenter returns its
   timestamp as the second value; `RENDER-OUTPUT-FRAME` forwards that to `RENDER-FRAME`.
   Queued flips have no event at queue time, so `VT-OUTPUT-COMPLETE-SERVICE` converts the
   retirement event and passes `:time` to `VT-OUTPUT-COMPLETE-PRESENTATION`, which passes
   it to `COMPLETE-OUTPUT-PRESENTATION`.  Disable, blank and lost-flip paths still call
   completion without a time and fall back to the compositor clock.
4. **Several outputs present a surface once, at the latest time.** Each output's pending
   completion records its timestamp per surface; a surface drawn on more than one
   asynchronous output is answered when the last output retires, with the later of the
   timestamps reported (NIL ignored).  A synchronous output's kernel time is included
   when the same surface was drawn on it, for the same reason.
5. **What is not claimed.** `refresh`, the retrace sequence and the
   `hw_clock`/`hw_completion` flags remain as D168 left them: zero (except `vsync` from
   the real-retrace/tearing answer).  This slice reports the kernel's timestamp for the
   protocols' time fields; it does not add a refresh prediction or a sequence counter.
   The frame log's queued line still has no kernel sequence at queue time.

**Consequences.** On a real scanout, `wl_callback.done` and presentation feedback report
the moment the display retired the frame rather than when the reactor read the event.
That removes loop-scheduling jitter from a client's frame pacing and makes the
presentation-time timestamp reflect the vblank.  Headless and nested sessions, a frame
with nothing to present, a disabled output and a lost/refused flip have no kernel event
and keep the CLOCK_MONOTONIC sample at presentation.  The server's public contracts are
backward compatible (the new argument is optional), and the presenter's second value is
additive, so existing backends and tests that ignore values are unchanged.

**Evidence.** `wayland.test.drm-modeset` grows by four tests to 182: the event converter
(timestamp, non-completion, lost, missing), a synchronous VT callback receiving the
recording card's 5.25 s completion time, a queued triple-buffered callback receiving it
on both the presenter settle and the reactor watcher retirement, and a direct scanout
flip carrying its completion timestamp.  `wayland.test.presentation-time` grows by one
test to 12: an explicit presentation time reaches both `wp_presentation_feedback.presented`
(12 s, 345678000 ns) and `wl_callback.done` (12346 ms) from one instant.  The targeted
`presentation-time drm-modeset` run reports 2 suites, 194 tests, 0 failed, 0 skipped;
the full suite reports 57 suites, 1,628 tests, 0 failed, 0 skipped;
`./scripts/purity-check.sh` reports `purity: ok`.  No real-card walk was run: the
kernel event fields are exercised through the recording device and parser, not a physical
vblank.
