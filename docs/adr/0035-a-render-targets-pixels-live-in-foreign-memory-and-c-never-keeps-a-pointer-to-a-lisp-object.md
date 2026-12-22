# D35 — A render target's pixels live in foreign memory, and C never keeps a pointer to a Lisp object

**Status:** accepted

**Context.** Phase 2a put a render target in a Lisp octet vector: convenient to allocate, easy to
read back, and pixman draws into it in place. The pixman image is created once, in `make-target`,
and holds the vector's address for the life of the image. Phase 3e's nested backend needed a
target over a `wl_shm` mapping, which prompted a second look — and a unit test that forced a full
GC between creating a target and drawing into it failed 100% of the time: the vector had moved,
pixman was still writing to the old address, and `frame-pixel` read the new one, so the frame was
background with no error anywhere. The same latent bug had been producing a rare flaky failure in
the cursor tests (about one run in ten under CPU load) since phase 3c.

**Decision.**

1. **Targets own foreign memory** (`make-target` uses `cffi:foreign-alloc`), and
   `make-target-over-pointer` is the same shape over memory someone else owns (a `wl_shm`
   mapping). The two differ only in who frees the memory; `destroy-target` releases the image and
   only frees what `make-target` allocated.
2. **Readback copies** (`target-octets-copy`) instead of returning a vector that is the target.
   The PNG writer and tests use it; the render path never does.
3. **A Lisp vector may be handed to C only inside the call that uses it.** The cursor bitmap is
   the remaining case: it is copied through `with-pointer-to-vector-data` for the duration of one
   `composite32`, and the pixman image over it is unref'd before the block ends. Nothing keeps a
   SAP to Lisp memory across calls.
4. **The regression is a test, not a comment**:
   `a-target-survives-a-full-gc` runs a full GC between creating the compositor and rendering, and
   asserts the cursor's white pixel is still there. It is in the suite because this failure is
   invisible without forcing it.

**Evidence.** Before the change, a script that allocates, calls `(sb-ext:gc :full t)`, then
renders reported `stored #x12024C2A40 vector-now #x1200D23FC0 image-data #x12024C2A40` — the
image pointed at the old address after the vector moved — and `frame-pixel` returned the
background; the same script after the change returns `#xFFFFFFFF`. The new unit test fails on the
old code and passes on the new. The unit suite is 201 tests and passes repeatedly under CPU load,
where the cursor flake used to appear.

**Consequences.** A target is no longer a Lisp vector, so anything that wants to read pixels does
a copy; `target-octets` is gone. `fill-target` writes word at a time through `cffi:mem-aref`
(slower than a vector loop, and invisible next to compositing). The nested backend and the
headless backend now share one target representation, which is why the nested path could render
straight into the parent's buffer with no copy in the first place.
