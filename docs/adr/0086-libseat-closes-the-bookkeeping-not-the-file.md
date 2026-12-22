# D86 — libseat closes the bookkeeping, not the file

**Date:** 2026-11-29
**Status:** accepted and measured on `card1`: a VT cycle went **fds 25 → 14 → 25 → 14 → 25** with
`seat=` and `input=` returning to 10 and 9, where the same cycle before the fix went 34 → 53 → 72.
Three tests, suite **553 tests, 0 failed**. Two defects it uncovered are open and named below.
**Slice:** phase 4, exit-gate item 2 — "no leaked fds" across a VT switch

D84 made the switch *survivable*. The soak's own numbers then said the descriptor count grew by
nineteen for every VT cycle, and this is that number, traced at 100 ms resolution with `fd number →
target` snapshots taken across four switches driven by `loginctl activate` (no keypresses, so the
trace and the compositor's own counters are on the same clock):

```
sample  n=33   (away: the screen given back)
+20     53     /dev/dri/card1, 18× /dev/input/eventN, socket:[50055]
-1      52     socket:[50055]
+1, +19 53→72  /dev/dri/card1, then 18× /dev/input/eventN
```

An enable opened the card and eighteen device nodes; a disable closed exactly one socket. The
compositor's own two counts across the same switch read `seat=10 input=9` **before** and
`seat=0 input=0` **after** — so the seat believed it had given ten devices back and libinput
believed it had closed nine, while the descriptors were all still open. **Every close in this
project was bookkeeping**: `libseat_close_device()` drops the provider's record of a device and
closes no file, and the header says nothing about it either way. The fd is the caller's, and
nothing was calling `close(2)`.

One close path made that invisible for a year of tests: `close-vt-device` nils the descriptor
before closing the device object, on the theory that "the seat closes what the seat opened", and
`%close-restricted` skips its seat close while the session is disabled -- which, on a disable hook,
is always. Both were right about the seat's bookkeeping and wrong about the file.

**Decision.**

1. **The session remembers the descriptor and closes it.**  `cf.session` keeps `id → fd` beside
   `id → path`, and `close-session-device` does both closes: `%close-device` for the provider, then
   `close(2)` for the kernel. The descriptor is checked with `fd-open-p` first, because a caller
   whose *open* already failed has closed it itself (`ADOPT-DRM-DEVICE` does), and a number closed
   twice is a close of whatever the kernel has since handed to somebody else.
2. **One close path, because there was already one.**  `close-all-session-devices`,
   `%close-restricted` and `close-vt-device` all delegate to `close-session-device`; the leak was
   one function's, and the fix is one function's. `close-all-session-devices` now also clears the
   descriptor map, so a disable cannot leave an id whose fd nobody can find.
3. **The diagnostic is permanent.**  The statistics line grew `seat=` and `input=`: `fds` alone
   cannot say which side opened something and kept it, and that was exactly the question this took
   three console runs to answer. A soak that prints all three can tell a leak from a cache.
4. **The test fixture hands out real descriptors.**  The session suite's fake seat used to return
   fabricated fd numbers (`11`, `12`, ...), which made "closing a device closes the file"
   unassertable and would have closed an unrelated descriptor of the test process had the new code
   run against it. It now returns `memfd`s, and the tests assert that the descriptor is closed --
   by `close-session-device`, by a disable (before any hook sees the session disabled), and only
   once by two closes.

**Evidence.**  `closing-a-device-closes-its-descriptor`,
`a-disable-closes-every-descriptor-the-seat-handed-out`,
`closing-a-device-twice-closes-one-descriptor`; suite 550 → **553 tests, 0 failed**. On `card1`
(3840x2160, a 60 fps client): two full VT cycles with `fds` 25 → 14 → 25 → 14 → 25, `seat=` 10 → 0
→ 10, `input=` 9 → 0 → 9, and no descriptor left behind.

**What this uncovered, and does not fix.**  With the descriptor really closed at disable, the
teardown that runs afterwards -- `disable-vt-output` gives the screen back once the seat has
already taken the descriptor -- now fails with **EBADF** where it used to fail with EACCES, and
D84's tolerance covers only the second. And the cycle exposed a second, worse symptom: after a
switch back the animating client **stalls** (frames prepared, no flips, screen stale until the
console or the session compositor modesets it) -- `frames=483 flips=20` in the last second of the
run. Both are the same subsystem and the same next slice: a disable must be able to tear down
against a card the seat has already closed, and a client's committed damage must survive a frame
that could not be presented. The four-hour soak does not switch VTs and is unaffected by either.

**The lesson.**  An API that says nothing about who owns a file descriptor reads as "the library
does it" to everyone who wants it to. The measurement that settled it was not in the code, the
header or the docs; it was `ls -l /proc/<pid>/fd` around four `loginctl activate` calls, and the
one number that made it readable was the split the statistics line did not yet have.
