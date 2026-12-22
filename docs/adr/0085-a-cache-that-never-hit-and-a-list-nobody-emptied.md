# D85 — A cache that never hit, and a list nobody emptied

**Date:** 2026-11-29
**Status:** accepted and measured in-process: **194,000 frames grew the live heap by 65 kB**
(0.3 bytes a frame) where the same workload had grown it by 18 MB in 20 seconds. Three tests,
suite **550 tests, 0 failed** in twenty suites. The four-hour run is still owed (D84's fix and
this one are what it needs to survive its own length).
**Slice:** phase 4, exit-gate item 4 — what the soak found in ten minutes

The second soak attempt ran well and then died of a Lisp heap exhaustion at ten minutes. The
numbers it left are the whole of the diagnosis, because they are the numbers the soak exists to
print:

```
uptime=0s   rss=148496kB fds=34 frames=1     partial=0     flips=1     switches=0 lost=0
uptime=60s  rss=164504kB fds=53 frames=3278  partial=3274  flips=2730  switches=1 lost=1
uptime=120s rss=300152kB fds=53 frames=6874  partial=6870  flips=6326  switches=1 lost=1
...
uptime=600s rss=863332kB fds=53 frames=35628 partial=35624 flips=35080 switches=1 lost=1
Heap exhausted during garbage collection: 0 bytes available, 16 requested.
```

`fds` was flat at 53, `partial` was `frames - 4` (four full frames, all at startup), `flips`
tracked `frames` to within the 548-frame gap the print moment explains, and the frame rate was
59.4. So the compositor was doing its job; it was *retaining* 70-90 MB a minute, and that is
1.4 MB a second at 58 frames a second -- 24 KB a frame. D84 held on the way: the one VT switch
in that first minute cost one frame (`lost=1`) and the session kept running, which is exactly
what D84 promised.

**Two leaks, and both were invisible from the outside.**  A heap histogram of the same workload
in-process (headless, a real `weston-simple-shm` client over a real socket, `map-allocated-objects`
after a full GC) named them in one line: one `WAYLAND.SERVER:CALLBACK` and one six-slot vector
per frame, retained, with `destroyed-p` T on every one of them.

1. **`client-resources` was append-only.**  `make-resource` pushes every new resource onto the
   client's creation-ordered list, which `teardown-client` walks in reverse to destroy everything
   in order -- and `destroy-resource` unlinked the id, recycled it, told the client, and left the
   object in the list.  So the list was a history of everything the client had ever created
   instead of what it holds: for an animating client that is one `wl_callback` per frame, 58 a
   second, ~835,000 live objects over four hours.  Nothing ever read them again, so the leak
   also survived every test: a resource that is destroyed *works*, and only a heap census can
   see it.  `destroy-resource` now deletes it, which is O(n) on live resources (the number of
   objects a client holds at once) rather than O(n) on the number it ever made.
2. **The property cache was keyed by a cons in an EQL table.**  `drm-property-table` caches an
   object's property names, ids and values on the device, keyed by "the object *and* the type it
   was asked about" (D83's lesson: drmModeObject's id space is shared).  The key was
   `(cons object-id object-type)` and the table was `:test #'eql` -- and a fresh cons is never
   EQL to a stored one, so **every lookup missed**: the cache grew an entry (with a table of
   eleven properties) per query, and it did the kernel read per query that it exists to avoid.
   An atomic commit names six properties, a flip and a cursor-plane commit happen every frame,
   so that is six reads, six entries and ~24 KB a frame on a VT -- the leak, and a syscall per
   property per frame, which is the "4% of a core" the cache was written to prevent.

Which of the two was which is worth being precise about: the callback leak is the one *every*
run had (it grew headless at 0.85 MB/s, 90 bytes a frame at 9,700 fps), and the property cache
is the one only a VT could have (there is no DRM in a headless session).  The soak found the
second; the second is what made the first fatal.

**Decision.**

1. **The property read is a generic function, and the cache is `EQUAL`.**  `drm-object-properties`
   is the syscall (`(id . value)` pairs from `drmModeObjectGetProperties`); `drm-property-table`
   is a cache of it, keyed by `(cons object-id object-type)` in a table with `:test #'equal`.
   Splitting them is not tidiness: the recording devices in the tests can answer the first and
   count it, which is the only way "the second frame asked the kernel again" is a statement a
   test can make.  The cache had had two defects in a row (wrong key shape, then a key no
   lookup could match) and both were invisible because it was untestable.
2. **`client-resources` is the client's live resources, and destroying one removes it.**  The
   invariant is the one `client-registries` already assumed when it filtered `destroyed-p` out
   of the list: this is what the client holds, not what it held.
3. **A leak is found by a census, not by a test.**  Nothing about a destroyed callback is
   observably wrong: the id comes back, `delete_id` is sent, the client animates.  What found
   it was `map-allocated-objects` after a full GC, grouped by `type-of`, compared between two
   moments of the same workload -- and the same tool is why the fix is believable: 194 k frames
   now grow the live heap by 65 kB, and the two types that grew a per frame grow nothing.

**Evidence.**  Three tests.  `a-destroyed-resource-leaves-the-clients-list` and
`destroying-a-resource-twice-removes-it-once` (the server suite, on a raw connection: create a
resource, destroy it, the client's list is what it was and the second destroy is the no-op it
claims).  `a-property-table-is-read-once-per-object-and-kind` (the DRM suite, against a recording
device that answers `drm-object-properties` and counts the asks: one read for two lookups,
eleven more lookups still one read, one cache entry, and the same id asked about as a plane is a
second object with its own entry and its own read -- D83's lesson kept as a test).  The suite is
**550 tests, 0 failed** in twenty suites.  In-process soak of the real client path: live heap
28,461 kB after 20 s and 28,526 kB after 40 s (389,677 frames), against 46,557 -> 64,826 kB before
the fix.

**What this does not do.**  It does not make the soak unnecessary: the numbers above are the
compositor's own, but four hours at 3840x2160 with real flips, a real cursor plane and a real
card is the measurement the gate wants, and it has not been run yet.  It does not fix a second
thing the same code does every frame: `sync-hardware-cursor` asks the backend where the pointer
is on every frame, and `vt-output-cursor-plane-update` re-uploads the image and commits the plane
*every* frame whether or not the pointer moved -- two syscalls and an image copy a frame that a
still pointer does not need (D83 says a *motion* costs one commit; it did not say a frame does).
That is a slice of its own, and the four-hour run should be read with it in mind: what it costs
is CPU and a little garbage, not memory.

**The lesson.**  Two caches that "could not" be wrong, and one list that looked like bookkeeping.
The property cache's first defect was found by a person reading the key; its second was found by
running the thing for ten minutes -- because a cache with the wrong key *shape* does not fail, it
becomes an allocator, and an allocator that also does the syscall it was caching is invisible
until something prints memory once a minute.  The list is the same story from the other side: an
object that is destroyed, recycled and reported correctly is indistinguishable from one that is
collected, except in a heap census.  What the soak bought in ten minutes was not a pass; it was
the only evidence in this project that would have shown either.
