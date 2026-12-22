# D99 — The pointer can be a client's dma-buf, not a copy of it

**Date:** 2026-11-29
**Status:** accepted and tested: **574 tests, 0 failed**; gate 55 checks, 0 failed. The plane
commit itself is unexercised without a card -- see what this does not do.
**Slice:** phase 5, step 5h -- D83's dma-buf cursor, which D95/D96/D98 unblocked

D83 refused this in one sentence: a dma-buf cursor "needs a GEM handle and a framebuffer over
the client's buffer, and a lifetime to argue about". Both halves now exist -- the import and
`ADDFB2` with format and modifier (D95, D96), and a lifetime rule that arrives with them (D98) --
so the refusal is out of date rather than wrong.

**What landed, in three pieces.**

1. `DRM-SCANOUT-COMMIT-CURSOR-FRAMEBUFFER` -- the cursor plane's commit with a *given*
   framebuffer: `SRC` is the image's own size and `CRTC` the size it should appear at, so a
   24x24 pointer is sampled from a 24x24 corner of the client's allocation and scaled by output
   scale and buffer scale the same way the copied path was. Blocking, for `COMMIT-CURSOR`'s
   reason (two nonblocking commits on one plane are EBUSY, D83).
2. `VT-CURSOR-IMAGE` answers a fourth shape, `:DMABUF` beside `:BUFFER` (shm), `:OCTETS` (our
   arrow) and NIL (draw it in the frame): the client's buffer, its pixel size, its buffer scale
   and its hotspot -- the same six numbers the shm path gives, so the geometry below is one code
   path and not two.
3. `ENSURE-VT-CURSOR-FRAMEBUFFER` / `RELEASE-VT-CURSOR-FRAMEBUFFER` -- imported once per image,
   released when the image changes or the output disables, in its own slots so the pointer and
   a direct-scanout frame can be different clients' memory at once.

**What is unchanged, deliberately.** Every refusal still answers `:SCENE`, so the frame paints
the pointer: no cursor plane, an image larger than the plane, a refused import or `ADDFB2`, a
turn transform (which still keeps the composited path). A refusal in this area must not cost a
session, and `VT-OUTPUT-CURSOR-ERRORS` already counts the ones the kernel makes (D83).

**Evidence.** Two new tests (574 total). The first pins the shape: a dma-buf pointer answers
`:DMABUF` with the client's own buffer, its 24x24 size, its scale 2 and its hotspot -- not the
arrow, not `:BUFFER`. The second pins the lifetime: the descriptor is imported once, named in
ARGB8888 (the format a pointer has transparency in) with the stride and offset its plane
carries, asking again returns the same framebuffer with no second import, and releasing gives
the import back. The recording device answers the import and `ADDFB2`, so both are asserted
without a card.

**What this does not do.** The `:PLANE` show path -- the commit that actually puts a client's
dma-buf on the cursor plane -- is **not** covered by a test: `DRM-SCANOUT-COMMIT-CURSOR-FRAMEBUFFER`
makes raw atomic ioctls, and the recording device cannot answer `DRM_IOCTL_GET_CAP` for the
plane's maximum cursor size, so the fit check refuses before the commit is reached. That is the
same gap `COMMIT-CURSOR` has had since D83, and the honest cure is the one this project keeps
choosing: make those commits generics and give the recording device recording versions. Until
then the pointer's GPU path is a hardware check: a GTK or Vulkan client setting a dma-buf cursor,
`cursor=plane` in the frame log and `cursor=` uploads *not* climbing. Also not done: no in-fence
on the cursor commit, no async cursor motion (still two syscalls per motion), and a turned
cursor image still composites.

**The lesson.** A refusal that names its reason is worth more than one that does not: D83 wrote
"needs a GEM handle, a framebuffer and a lifetime to argue about", and eighteen decisions later
two of those arrived for another reason and the third was already written down. The refusal was
a to-do list that aged into a design.
