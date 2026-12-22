# D168 — Presentation feedback is bound to a commit and answered by the frame

**Date:** 2026-12-05
**Status:** implemented (phase 6).
**Slice:** `presentation-time`, version 3

The protocol order after idle-inhibit put `presentation-time` next.  It is the first slice
whose answer is a timestamp rather than a state: a client asks how long its frame took to
become visible, which is what video players need to keep audio and video together and what
a compositor's frame pacing is measured by.

**A feedback belongs to the next commit, not to a frame in the abstract.**  The spec says
`wp_presentation.feedback` associates with `wl_surface.commit`; the object is created
armed and the commit that follows is the submission it times.  The state lives on the
surface in two lists -- armed and submitted -- because a client may ask several times for
one submission and every feedback must receive the same answer.  A newer commit answers
the previously submitted set with `discarded` before submitting its own: the older pixels
will never be seen.  An unmapping commit presents nothing, so its armed feedback is
discarded at once too.

**The event is the destructor.**  The feedback interface has no destroy request; a client
cannot withdraw a feedback.  `presented` and `discarded` are destructor events, and the
server destroys the resource after queueing one, which also releases the client's id.  A
feedback whose surface is destroyed is answered `discarded` while its id remains valid;
there is nothing to present and the client is still connected.

**The clock is CLOCK_MONOTONIC, and the claims are the ones the compositor can support.**
`clock_id` is announced once at bind as 1, the clock the event loop already uses, so the
timestamp is sampled from the same epoch as every deadline and a client can query it with
`clock_gettime`.  The timestamp is sampled once per presented surface and shared by all
feedbacks of that submission.  `refresh`, the retrace sequence and the `kind` flags are
zero: a headless target has no vertical retrace to count and makes no vsync,
hardware-timestamp or zero-copy claim it cannot prove.  Zero is the protocol's "no useful
prediction", and it is honest rather than a guess.

**Which output is a compositor question.**  `sync_output` must name each bound `wl_output`
instance that matches the output the surface was shown on.  The server cannot know, so it
asks `presentation-sync-outputs`, with NIL as the transport-only default.  The framework
answers with the `wl_output` resource that client bound: one output is the framework's
model, so that instance is the right one.  A client that never bound `wl_output` gets no
`sync_output` and still gets its `presented`.  Multi-output placement and the DRM
backend's real refresh interval are later work; the second is a method on
`presentation-refresh`, which currently returns 0.

**Two new surface hooks, and a teardown aggregator.**  `surface-commit-noted` runs after
the commit is current and before the compositor's `surface-committed`, so a compositor
that presents synchronously from its hook sees the feedback already submitted.
`surface-presented-noted` runs from the default `surface-presented` after the frame
callbacks fire; a compositor that specialises `surface-presented` must call the next
method at its real presentation moment.  The idle-inhibit slice had already put one method
on `surface-destroyed`; CLOS keeps only one method per specializer, so the per-protocol
teardown work moved into `forget-surface-idle-inhibitors` and
`forget-surface-presentation-feedbacks`, and `src/surface-teardown.lisp` -- compiled after
both modules -- is the single method that calls them.

**What is not claimed.**  Occlusion is not modelled: a mapped surface the compositor draws
gets its feedback even if another window covers it, because the framework has no
occluded-surface state.  The timestamp is the compositor's presentation moment (the frame
that painted the surface), not a hardware flip completion; the DRM backend can later
supply `hw_clock` and a real retrace count.  No toolkit was driven live for this slice:
the tests use raw connections and one real render, and the clients that typically bind
this protocol (video players) are not installed here.

**Landed.**  `cl-wayland-protocols` generates `presentation-time` from the vendored XML.
`cl-wayland-server/src/presentation-time.lisp` holds the global, the feedback state
machine, the timestamp encoding and the two compositor hooks; `objects.lisp` holds the two
classes and the surface lists; `surface.lisp` adds `surface-commit-noted` and
`surface-presented-noted`; `events.lisp` sends the four events.  `cf.backend.headless`
advertises the global and `src/presentation-time.lisp` answers `presentation-sync-outputs`
with the client's bound output.  Eleven tests cover the clock announcement, arming,
submission, a valid shared timestamp, supersession, an unmapping commit, surface
destruction, manager destruction, the `invalid_object` refusal, a request made after a
commit, and a real render that sends `sync_output` before `presented`.  The full suite is
27 suites and 975 tests, all passing.
