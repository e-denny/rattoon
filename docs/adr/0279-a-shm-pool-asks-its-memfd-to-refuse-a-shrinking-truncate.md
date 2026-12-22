# D279 — A shm pool asks its memfd to refuse a shrinking truncate

**Context.**  `docs/memory-and-rendering.md` §4 promised that a `wl_shm` pool
fd created with `MFD_ALLOW_SEALING` would opportunistically receive
`F_SEAL_SHRINK`, closing most of the SIGBUS hole left by a client that
`ftruncate`s its file after the compositor maps it.  The code had only the
study and the `lseek` check on `wl_shm_pool.resize`; no code added the seal, and
our own client did not create pool memfds with `MFD_ALLOW_SEALING`.

**Decision.**  `wayland.ffi` gains the seal constants, `file-seals` and
`seal-file-shrink`; `memfd-create` accepts `:allow-sealing`, and the client's
`make-client-pool` passes it.  The server calls `seal-file-shrink` on the fd
when `wl_shm.create_pool` succeeds.  Failure is expected for a plain file or a
descriptor whose creator did not allow sealing and is ignored.  `F_SEAL_SHRINK`
forbids shrinking but permits growth, so the seal is added once at creation and
does not interfere with `wl_shm_pool.resize` or with buffers still mapped from
the pool; the previous documentation's caution about resize was based on a
misreading of the seal.

**Consequences.**  Pools from libwayland-style clients and our own client
cannot be truncated below their current size after the compositor maps them,
removing the common `ftruncate` path to SIGBUS while keeping pool growth legal.
A client that creates a plain file or a memfd without sealing permission still
has the residual risk documented in §4; full mitigation remains out of scope.

**Evidence.**  `wayland.test.server` gains
`a-pool-is-sealed-against-shrinking-but-can-still-grow`, which observes the
seal through `file-seals`, confirms a shrinking `ftruncate` is refused with
`io-error`, and then grows the sealed pool through `wl_shm_pool.resize`; the
existing pool-resize tests still pass.  The full suite reports 55 suites, 1,593
tests, 0 failed, 0 skipped; `./scripts/purity-check.sh` reports `purity: ok`.
