# D3 — shm-first: `wl_shm` is the primary buffer path and the reference renderer is CPU/pixman

**Status:** accepted (user requirement)

**Context.** `wl_shm` is mandatory for every client, needs no GPU, and gives the
compositor a plain mmap'd window of pixels. wlroots treats it as the fallback path
behind dmabuf; that ordering drags in EGL, GBM, modifiers and explicit sync before
anything works.

**Decision.** Build `wl_shm` pools/buffers first and completely (memfd, mmap, format
table, validation, release). Implement the renderer interface with a **pixman** backend
as the reference implementation. Render targets are shm-backed (headless/nested) or
dumb-buffer-backed (DRM). GLES2/GBM/dmabuf arrive later behind the same interface.

**Consequences.** A fully functional real-hardware compositor with **zero** EGL/GL/GBM
dependency (dumb buffers + page flips). Golden-image tests run on any machine, including
CI without a GPU. Cost: CPU compositing caps throughput — acceptable at 1080p, tight at
4K with many overlapping windows and blur; the mitigation ladder is documented in
`docs/memory-and-rendering.md` §7.
