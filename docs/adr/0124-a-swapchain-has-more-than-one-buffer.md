# D124 — A swapchain has more than one buffer

**Date:** 2026-11-30
**Status:** the actual reason `direct=` was 1 and every later frame was lost, measured from
`/tmp/console16.log` and `/tmp/console17.log`.
**Slice:** the freeze D122 could not repair, because it was never reached

D121 remembered the client buffer whose commit the plane refused, so the next frame would
composite instead of retrying a refused commit.  It remembered **one** buffer.  A Vulkan
swapchain is two or three buffers in rotation, so the sequence was:

    frame n:   buffer A -> direct commit -> refused -> A remembered
    frame n+1: buffer B -> direct commit -> refused -> B remembered, A forgotten
    frame n+2: buffer A -> direct commit -> refused ... for ever

Every frame was a direct attempt, each one refused, and the composited path -- where D122's
repair lives -- was never reached.  The logs fit exactly: `/tmp/console16.log` 4552 refusals in
two long runs (2246 + 2302, the two buffers) and `/tmp/console17.log` 1982 (988 + 994), with
`flips=3` and `direct=1`.

**What changed:** the memory is a **list** of refused buffers, newest first, deduplicated, so a
buffer that comes back is composited, and the whole swapchain is retired after one refusal each.
A buffer the client has not shown us yet is still a fresh question, because a refusal can be
about that buffer's memory rather than the card's mood.

**Measured (in-process, no card):** 603 -> 604 tests, 0 failed.  Two buffers refused in turn are
both remembered, and the first one's return is composited rather than retried.

**What this does not do.**  It does not explain why card1 accepted the *first* client buffer's
commit and refused every later one -- that is the next run's question, and with this fix the
composited path is reachable, so D122's repair (and D123's line) will be what answers it.  It
does not bound the list beyond the swapchain's own length, which is what it is for.

**The lesson.**  "The next buffer is a fresh question" is true of a client that allocates per
frame and false of every client with a swapchain, which is every client that draws at a frame
rate.  One slot is a cache that assumes what the next frame will ask.
