# D105 — The atomic modeset works on card1; the cursor plane is the last refusal

**Date:** 2026-11-29
**Status:** measured: **`screen by atomic commits` is now the first programming line on card1**, no
legacy fallback. The cursor plane still refuses with EINVAL (1138 times in 10 s).
**Slice:** direct scanout on the card -- D104's candidate, confirmed

D104 changed which CRTC is programmed -- the one the connector's encoder is bound to (108 here),
rather than an idle one (114) -- on the theory that moving a connector away while its old CRTC
stays active is an inconsistent atomic state.  The run confirms it: the modeset is accepted on
the first program, so the screen is atomic from the start, with the plane list, the plane's
`IN_FORMATS` and the cursor plane all present.  **That is the unlock**: `direct=` becomes
reachable at all, and `cursor=plane` becomes possible.

**What follows from it, in the same log.**  The primary plane on CRTC 108 is **68** (it was 60
for 114), the cursor plane is **103** (was 109), and the cursor plane is refused with EINVAL on
every frame -- 1138 of them, `cursorerr=897` at 15 s.  The request is:

    103/PLANE CRTC_ID=108 FB_ID=161 SRC_X=0 SRC_Y=0 SRC_W=1048576 SRC_H=1048576
              CRTC_X=0 CRTC_Y=0 CRTC_W=16 CRTC_H=16

**What is now ruled out, each by measurement rather than reading:**

| candidate | how it was cleared |
|---|---|
| the plane does not take ARGB8888 | gate: `the cursor plane takes ARGB8888` -- on the plane this request names |
| the plane is not 256x256 | gate: `the cursor plane's picture is 256x256` |
| the rectangles are malformed | `SRC_W=1048576` is exactly `16<<16`, `CRTC_W=16`, both from the same helper that works on the primary plane |
| the framebuffer is not ARGB8888 | created by `DRM-CREATE-DUMB :DEPTH 32` with `ADDFB` at 32/32, which is ARGB8888 (D83) |
| the CRTC is not ours or not active | it is the CRTC this scanout programmed atomically, one line earlier |
| the request omits a property | the trail prints every property the plane has |

So the remaining candidates are driver-specific requirements no property list can show: an
alignment or size rule amdgpu applies to a cursor framebuffer that vkms does not, or a plane
property with a default value the DM check rejects.  vkms accepting the identical request in
D83's clause 22 is now the anomaly to explain, not the evidence to trust.

**The next probe is a bisection, not a reading.**  On the first refusal, retry the same commit
`TEST_ONLY` in two shapes and log each errno: `CRTC_ID`+`FB_ID` alone, then adding the two
rectangles.  If the bare pair is accepted, the rectangles are the trigger and the numbers in
them are the subject; if it is refused too, the framebuffer or the plane is.  Two commits, one
run, and the answer is the kernel's.

**The lesson.** A fallback that has been working for months can be hiding a feature set that has
never once engaged, and the difference between "the cursor plane does not work" and "there has
never been a cursor plane in this run" was one log line (D101).  The chain here was four
diagnostics deep before a five-line behaviour change fixed the first half: log the path, log the
refusal, log the request, then change the one thing the request named that was wrong.
