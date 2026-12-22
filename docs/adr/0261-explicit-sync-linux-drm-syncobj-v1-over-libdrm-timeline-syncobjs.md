# D261 — Explicit sync: linux-drm-syncobj-v1 over libdrm timeline syncobjs

**Context.**  The next Phase 7 item had no implementation: `linux-drm-syncobj-v1.xml` was
vendored under `protocols/wayland-protocols/staging/linux-drm-syncobj/` but not compiled, the
server had no syncobj manager or surface state, the framework had no wait/signal integration,
and the DRM backend had no timeline syncobj calls.  The roadmap note guessed this would be
the first Rust shim (D4); that guess turned out to be wrong for this API, because libdrm's
`drmSyncobj*` helpers are plain C ABI calls with no struct layout to transcribe or
`va_list`-shaped arguments.

**The decision.**
1. **CFFI over libdrm is enough; no Rust shim is needed.**  `cl-compositor-framework/src/drm.lisp`
   gains CFFI stubs for `drmSyncobjCreate`, `drmSyncobjDestroy`, `drmSyncobjHandleToFD`,
   `drmSyncobjFDToHandle`, `drmSyncobjTimelineWait` and `drmSyncobjTimelineSignal`, wrapped in
   generic kernel-call functions so a recording device can stand in for a card.  The wait
   helper converts the relative millisecond bound to the absolute `CLOCK_MONOTONIC`
   nanosecond deadline the kernel ioctl expects (a relative value is refused as EINVAL), and
   maps `ETIMEDOUT` to NIL while other refusals remain `DRM-ERROR`.  `drm-syncobj-create` and
   `drm-syncobj-export-fd` exist for the gate and tests; the server path only imports a
   client's descriptor, waits and signals.
2. **The protocol state machine lives in the server and never touches DRM.**
   `cl-wayland-protocols` compiles `linux-drm-syncobj-v1`; a new
   `cl-wayland-server/src/sync-drm.lisp` implements `wp_linux_drm_syncobj_manager_v1` version 1,
   `wp_linux_drm_syncobj_timeline_v1` and `wp_linux_drm_syncobj_surface_v1`.  The manager's
   codec is four backend generics -- import, destroy, wait, signal -- plus a handle identity
   predicate and a buffer-supported predicate.  `import_timeline` closes its received
   descriptor on every path and raises `invalid_timeline` when the backend refuses; a
   timeline handle is reference-counted so destroying the timeline resource leaves points set
   by surfaces alive, as the spec requires.  `get_surface` makes one object per wl_surface
   (a second raises `surface_exists`); requests on an object whose surface died raise
   `no_surface`.  Acquire and release points are double-buffered on the wl_surface and
   checked at `wl_surface.commit` in the XML's error order: `unsupported_buffer` for a
   non-dmabuf buffer, `no_buffer` for a point without a non-null buffer, `no_acquire_point`
   and `no_release_point` when a buffer lacks either point, and `conflicting_points` when
   both points name one timeline and acquire is not strictly below release.  Destroying the
   surface object discards only pending points; destroying the manager leaves the objects it
   made working.  The surface hooks `surface-sync-check-commit`, `surface-sync-commit` and
   `surface-sync-buffer-released` are integrated into `APPLY-SURFACE-COMMIT` and the buffer
   release path.
3. **The framework binds the backend and advertises only when both halves exist.**
   A new `cf.syncobj` module defines a DRM backend whose handles carry the device that
   imported them; wait and signal compare that device with the output's current device so a
   VT switch reopening a card does not apply an old handle number to a new descriptor, and
   `drm-syncobj-backend` accepts a device-function so the global survives a VT switch.  The
   backend marks `render:dmabuf-buffer` as supporting explicit sync.  `ensure-syncobj-global`
   registers the manager only when the display already offers `zwp_linux_dmabuf_v1` and the
   card advertises `DRM_CAP_SYNCOBJ` and `DRM_CAP_SYNCOBJ_TIMELINE`; a headless or pixman
   session without a dma-buf path does not advertise a global it cannot keep.
   `install-vt-frame-hooks` calls it for the VT card.  `render-output-frame` waits on each
   drawn surface's committed acquire point once per commit before any renderer samples it
   (both compositing and direct scanout); `render-frame` calls `render:flush-target` on
   painted outputs when a drawn surface has an un-signalled release point, and
   `release-surface-buffer` signals that release point exactly once.  Wait and signal
   refusals are logged once per point; a wait times out after 1000 ms rather than freezing
   the session.
4. **Tests, gate and docs.**  `tests/unit/syncobj.lisp` drives the protocol through a raw
   client and a recording backend (global, import/close, `invalid_timeline`, single surface
   object, double buffering, every commit error, once-per-commit wait and release, timeline
   reference counts, object/manager/surface destruction, DRM backend forwarding, stale
   handles, timeout conversion, supported-buffer predicate and the advertising rule).
   `scripts/syncobj-gate.sh` exercises create/export/import/signal/wait/destroy on a real
   render node with no master.  `docs/framework.md`, `docs/memory-and-rendering.md`,
   `docs/roadmap.md`, `docs/testing.md` and `PLAN.md` record the contract.

**Consequences.**  A client can import DRM syncobj timelines, set per-commit acquire and
release points on a surface, and expects the compositor to wait before sampling and signal
when done; on a VT session with a GPU renderer the manager global is advertised, and a
headless or pixman session does not advertise it.  The wait is a bounded CPU wait rather
than an EGL native-fence wait, so a client whose GPU is still rendering blocks the
compositor up to one second before the frame continues; the release point is signalled after
the renderer finishes, with an explicit finish only on frames that have one pending.
Destroying a timeline handle after a VT switch is inert.  Two separate imports of the same
client syncobj are not recognised as the same timeline for `conflicting_points`; a client
using one timeline object for both points is checked.  The D4 note no longer lists explicit
sync as shim territory.

**Evidence.**  `wayland.test.syncobj` adds 19 tests covering the protocol state machine,
commit validation, acquire waits/release signals, timeline lifetimes, the DRM backend, the
advertising gate and timeout conversion.  `scripts/syncobj-gate.sh` reports
`syncobj-gate: 9 checks, 0 failed` on `/dev/dri/renderD128`.  The full suite reports 46
suites, 1410 tests, 0 failed, 0 skipped.  `./scripts/purity-check.sh` reports `purity: ok`
and `./scripts/check-loads.sh` loads all six systems and reports
`purity: no libwayland or libwlroots in the image`.
