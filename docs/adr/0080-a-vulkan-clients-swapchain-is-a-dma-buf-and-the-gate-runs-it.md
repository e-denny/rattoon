# D80 — A Vulkan client's swapchain is a dma-buf, and the gate runs it

**Date:** 2026-11-28
**Status:** accepted, confirmed on hardware and gated headless
**Slice:** phase 5d — GPU clients

The phase-5 exit gate names two kinds of GPU client for a reason: the toolkit defaults
moved.  A GL client (weston's, nautilus) proves that Mesa's *EGL* path can import and
export our way; a Vulkan client never asks a compositor for EGL at all — its swapchain
images are dma-bufs from `wsi_wayland`'s own `zwp_linux_dmabuf_v1` path, and `vkcube` is
the smallest such client.  D78 and D79 had tested the GL half; `vkcube` is not installed
by default here, so the Vulkan half was the open one.  The user installed
`extra/vulkan-tools` (1.4.363.0-1) and walked it on VT 2 with `--wsi wayland --c 600`:
the cube rendered, RADV reported `AMD Radeon Graphics (RADV RENOIR)`, and the log held no
Vulkan error.

**Decision.**

1. **Do not take "a Vulkan window appeared" as evidence of the dma-buf path.**  Mesa's
   Wayland WSI can also present through `wl_shm`, so the claim "the swapchain came through
   linux-dmabuf" has to be made by the *buffer's type*, not by the client's success.
2. **Run it in clause 29, skipped when it is not installed.**  `vkcube --wsi wayland` is
   started against the same headless gles2 compositor as weston's client (the Wayland WSI
   named explicitly, because XCB is its default when X is around), and the gate requires
   its surface buffer to be a `DMABUF-BUFFER`, its window to be on screen, and its next
   frame to differ.  A Vulkan client is a different allocator, a different WSI and a
   different driver path; a gate that only ever runs GL clients would not notice it going
   away.
3. **The shared third-party checks are one function.**  "Buffer type, non-black pixels,
   next frame differs" is now `third-party-frame-checks`, used by both the GL and the
   Vulkan case, so a fix to one is a fix to both.

**Evidence.**  Headless, in `scripts/render-dmabuf-gate.sh`: `vkcube` selects RADV, maps a
toplevel, and its surface's current buffer answers **`DMABUF-BUFFER`** — not shm — with
30,000 non-black pixels in the captured frame (the 500x500 cube filling the 200x150 output)
and a second frame that differs.  **33 checks, 0 failed**, up from 30.  On the VT the user
saw the cube and the log shows the client connecting, mapping `vkcube`, taking focus and
presenting for its 600 frames with no `VK_ERROR`.  So version 3 is enough for RADV's WSI as
well as for EGL: the feedback objects of v4+ are still unimplemented, and still not
required by any client tested here.  Suite unchanged at **530 tests in twenty suites**;
gate **27 passed, 0 failed, 2 skipped**; parity headless **53**, nested **62**, descriptors
`4 -> 4`; `loaded cl-rattoon`; purity clean.

What this does not do: it does not test `vkcube`'s *presentation modes*, explicit sync or
direct scanout (none of which phase 5 has); it does not raise the advertised
`zwp_linux_dmabuf_v1` version, so a client that insists on feedback objects is still
unserved; and it does not turn `vkcube` into a dependency — the case skips when the binary
is absent, because it is the Vulkan SDK's, not ours.

The lesson: the second kind of client is not a second opinion, it is a second path.  The
toolkits' defaults moved to Vulkan, and a compositor that only ever sees GL clients over
EGL is testing the path the applications no longer take.
