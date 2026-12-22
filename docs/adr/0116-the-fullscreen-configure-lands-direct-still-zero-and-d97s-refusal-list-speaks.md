# D116 — The fullscreen configure lands; `direct=` still zero, and D97's refusal list speaks

**Date:** 2026-11-30
**Status:** measured on card1 -- fullscreen works, direct scanout still does not engage, and the
reason it does not is now a log line instead of a guess.
**Slice:** the first hardware run of D115

`TINYWL_FRAME_LOG=/tmp/frames12.log ./scripts/tinywl.sh --drm --card /dev/dri/card1 --gl
--stats 5 --launch weston-simple-egl -f -o` (`/tmp/console12.log`).  A 3840x2160 screen,
`screen by atomic commits`, 30 fps.

**What D115 did on the card,** which is the half that was owed:

    client 1: surface 13 fullscreen at 3840x2160      the request reached the compositor
    client 1: toplevel 15 mapped                      and the client came back
    cli=0,0,3840,2160      945 of 947 frames          its buffer covers the screen
    cursor=plane           947 of 947 frames           still on its own plane, 0 refusals
    direct=0               30 seconds, every stats line

So the phase-5 sentence's first clause -- "a fullscreen client that covers the output" -- is
now true on real hardware, and the compositor is still painting the whole 8,294,400 pixels of
it every frame (`px=8294400/1`).

**Why direct=0, and the change this decision makes.**  D97 is a list of refusals, and on the
card every one of them was silent: a run with `direct=` at zero could not say *which* clause
refused, which is exactly the defect D113 fixed for `cursorerr=`.  `vt-direct-scanout-decision`
now answers `(values BUFFER ITEM)` or `(values NIL NIL REASON DETAIL)`, naming the first clause
that failed -- `:no-scanout`, `:no-plane`, `:no-formats`, `:pointer`, `:items`, `:not-a-buffer`,
`:shm`, `:not-drawable`, `:transparent`, `:offset`, `:covering`, `:layout` -- and
`vt-output-present-frame` logs it **once per kind per run**:

    vt: no direct scanout (shm): the client's buffer is a WAYLAND.SERVER:SHM-BUFFER, and
    only a dma-buf can be scanned

Once per kind, not per frame: the reason repeats thirty times a second, and a reason that
changes is when it is news.  Three tests cover every clause and the once-per-kind rule; the
suite is 594 tests, 0 failed.

**The measured shape of the client, which is the finding that matters.**  `weston-simple-egl`
in this image is a **shared-memory client**.  Measured twice, without the card in the way:
its buffer in our own --gl session is a `WAYLAND.SERVER:SHM-BUFFER` (a throwaway probe printing
the draw item's buffer class), and against **Weston 15** as the compositor the same client
prints `{mesa egl swrast display queue}` and creates its buffers with `wl_shm_pool.create_buffer`.
Mesa's Wayland platform is picking the software path, so neither compositor is offered a
dma-buf, and no plane can scan `wl_shm` memory.  The card run's own log does not record the
buffer's class -- that is what the new line adds -- so `:shm` is the *likely* clause for
`/tmp/frames12.log` and the next run says so outright.

**What this does not do.**  It does not make `direct=` leave zero: the remaining blocker is no
longer the compositor but the *client* -- the walk needs a client that hands us a dma-buf that
covers the output (a dmabuf client, a Vulkan client, or an EGL client on a driver that does
not fall back to swrast).  It does not explain why Mesa chooses swrast here (client-side, not
ours; the buffer class is the part that matters to this project).  It does not change any
clause of the decision, only whether the clause is audible, so no behaviour on the card
changed except that one line.

**The lesson.**  A refusal list that a person cannot read is a design that has to be
re-diagnosed on every run: twelve clauses, one `direct=0`, and nothing in the log to choose
between them.  The list was right; it was mute.
