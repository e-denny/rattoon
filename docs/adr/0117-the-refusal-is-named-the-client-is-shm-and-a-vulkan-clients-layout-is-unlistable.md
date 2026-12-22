# D117 — The refusal is named: the client is shm, and a Vulkan client's layout is unlistable

**Date:** 2026-11-30
**Status:** measured. `direct=` is still 0, and both remaining reasons are now measured rather
than guessed: the client's buffer kind (shm) and, for a dma-buf client, our own dmabuf feedback.
**Slice:** the first card run with D116's refusal line

Same command, `/tmp/console13.log` and `/tmp/frames13.log` (3840x2160, atomic, 30 fps):

    vt: no direct scanout (items): 0 things are drawn, not one client window   frame 1
    vt: no direct scanout (shm): the client's buffer is a SHM-BUFFER; ...      once, after it mapped
    cli=0,0,3840,2160        1112 of 1114 frames
    cursor=plane             1114 of 1114
    direct=t                 0 frames

Two lines in the whole run, one per kind, which is what D116 built: the empty first frame gets
its own reason, and the client's kind is named once.  So `weston-simple-egl` is the shm client
D116 predicted, from the card this time.

**The client that can be scanned, and the reason it is still refused.**  `weston-simple-vulkan`
is installed and takes the same `-f -o`: against an 800x600 headless GL session it is configured
`800x600 states (2 4)` and its draw item is a real dma-buf -- opaque, `XRGB8888`, modifier
`#x20000044051BA01`, 800x600 at the origin.  The primary plane's `IN_FORMATS` (read from
`card1` without master, D96's probe) does **not** list that modifier:

    XRGB8888 + #x20000044051BA01   refused by the table
    XRGB8888 + #x0 (LINEAR)        listed, with 19 other formats

So the Vulkan client would be refused with `:layout`, for a reason that is **ours**: the
dmabuf global advertises the *renderer's* format and modifier list (what EGL can import), and
the client picks from it -- DCC modifiers included -- while the scanout plane can only scan the
subset its own table names.  A client cannot choose a scannable layout if nobody tells it one.
`RADV_DEBUG=nodcc` moves the client to `#x200000000401A01`, which the table also does not list
for `XRGB8888`, so this is not a client flag anyone can paper over.

**What this does not do.**  It does not change the feedback yet (that is the next slice), so no
card run can show `direct=1` with either client as things stand.  It does not claim the card
would *accept* a LINEAR client buffer: the table says it will, and that is a reading of the
table, not a commit the card has made.  It does not touch the shm path: a shared-memory client
is still composited, correctly, and the phase-5 gate needs a GPU client either way.

**The lesson.**  Advertising what we can *import* and scanning what we can *show* are two
different lists, and the client sits between them.  The refusal list found it in one run; the
reason it found was a table we published ourselves.
