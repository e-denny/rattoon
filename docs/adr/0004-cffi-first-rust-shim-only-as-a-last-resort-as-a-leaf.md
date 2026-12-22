# D4 — CFFI first; Rust shim only as a last resort, as a leaf

**Status:** accepted (user requirement)

**Context.** Some kernel/driver paths are painful through CFFI: atomic KMS property
blobs, DRM syncobj/fences, EGL extension loading, va_list-shaped APIs, struct-by-value
returns. The user prefers a Rust shim over C when one is needed.

**Decision.** Everything is CFFI until a specific, documented path is proven hostile.
Any shim is: Rust, `cdylib`, plain C ABI, POD structs + fds only, versioned, no state
machine, no Wayland knowledge, and optional at build time. A Lisp fallback must exist
for every shim function or the shim must be confined to a phase-gated feature.

**Consequences.** No shim is required for phases 0-4 (protocol, shm, pixman, dumb-buffer
DRM, libinput). Candidate shim territory: explicit sync (phase 7), HDR metadata blobs
(phase 7), and possibly atomic-commit batching (phase 5).
