# D260 — VRR / adaptive sync and tearing control

**Context.**  The next Phase 7 item had no support in the stack: `tearing-control-v1` was
vendored under `protocols/wayland-protocols/staging/tearing-control/` but not compiled, the
server had no `wp_tearing_control_manager_v1`, framework outputs had no `adaptive-sync-p`
state, and the DRM flip path had no asynchronous flag and no way to program a connector's
`VRR_ENABLED` property.  A client could not ask for lower-latency tearable presentation, and
a configuration could not request variable refresh.

**The decision.**
1. **Tearing control is a server state machine with a double-buffered surface hint.**
   `cl-wayland-protocols` compiles `tearing-control-v1`.  A new
   `cl-wayland-server/src/tearing-control.lisp` implements
   `wp_tearing_control_manager_v1` version 1 and its per-surface object: one live object per
   surface (a second raises `tearing_control_exists` on the manager), `set_presentation_hint`
   accepts the XML's `vsync` (0) and `async` (1) values and writes a pending hint, and
   `surface-tearing-commit` makes it current at `wl_surface.commit`.  Destroying the object
   queues a revert to `vsync` for the next commit rather than changing the current hint;
   destroying the manager leaves its objects alive; destroying the surface makes the object
   inert while keeping its id destroyable.  `surface-presentation-hint` is the answer a
   compositor reads.
2. **The framework records adaptive sync and decides per frame whether tearing is allowed.**
   `headless-output` gains `adaptive-sync-p` (default NIL), `adaptive-sync-hook`,
   `frame-tearing-p` and `vertical-retrace-p`; `make-headless-output` and
   `add-output-global` accept `:adaptive-sync-p`.  `set-output-adaptive-sync` records the
   request and calls the backend hook, and `make-headless-compositor` advertises the
   tearing-control manager global.  `render-output-frame` sets `output-frame-tearing-p` only
   when the frame is not blank and every surface the output drew has an `:async` hint.
   `presentation-vsync-p` answers the presentation-time flag: a VT output claims vsync only
   for a synchronous real-retrace frame, while headless and nested outputs make no claim.
3. **The VT backend and DRM scanout carry the request to the card.**  `vt-output` remembers
   `set-vt-output-adaptive-sync` across a VT switch, re-applies it on enable and logs a
   refusal once; `install-vt-frame-hooks` installs the framework output's adaptive-sync hook
   and marks its vertical retrace.  `drm.lisp` discovers `VRR_ENABLED` by property name on
   the connector or CRTC and programs it with one atomic commit through
   `drm-scanout-set-adaptive-sync`, recording a missing property or refusal rather than
   failing the session.  `drm-scanout-present` and `drm-scanout-present-framebuffer` take
   `:async-p`, passed down as `PAGE_FLIP_ASYNC` on the legacy path and as the same bit
   alongside `ATOMIC_NONBLOCK` on the atomic path; the scanout caches the device's
   `DRM_CAP_ASYNC_PAGE_FLIP` or `DRM_CAP_ATOMIC_ASYNC_PAGE_FLIP` answer.  A driver that
   advertises async flips but refuses one falls back to a synchronous flip and stops asking
   on that scanout.  `rattoon`'s `configure-output` accepts `:adaptive-sync t|nil` (and the
   `:adaptive-sync-p` spelling), stores it with the output's other settings and applies it
   through the framework setter.
4. **Tests and docs record the contract.**  `tests/unit/tearing-control.lisp` covers the
   global, duplicate-object error, double buffering, destroy revert, surface destruction and
   manager destruction, adaptive-sync metadata/hooks and the per-frame tearing decision;
   `tests/unit/drm-modeset.lisp` covers the async flag on both scanout present paths, VRR
   property discovery on connector and CRTC, legacy refusal, async-flip capability, the VT
   hook wiring and the async flip through a VT frame; `tests/unit/rattoon.lisp` covers
   `configure-output :adaptive-sync`.  `docs/framework.md`, `docs/config-and-control.md`,
   `docs/memory-and-rendering.md`, `docs/roadmap.md` and `PLAN.md` describe the resulting
   contract.

**Consequences.**  A client using `wp_tearing_control_v1` can request asynchronous
presentation and a configuration can enable VRR on a screen; on a driver with the property
and capability the VT backend programs `VRR_ENABLED` and flips asynchronously for an
`:async` frame, reverting to vsync when a surface asks for it or when a driver refuses an
async flip.  A headless session still records both pieces of state but presents nothing.
The common desktop path is unchanged: the default hint is `:vsync`, so ordinary frames keep
their synchronous flips and their presentation passes no vsync claim on a headless target.
Hardware exercise of VRR on a real panel and a driver's async-flip path remains a manual
card run; the unit tests cover the state machine, property lookup and flag plumbing.

**Evidence.**  `wayland.test.tearing-control` adds eight tests and `wayland.test.drm-modeset`
and `wayland.test.rattoon` add six and one respectively, covering the protocol state
machine, output adaptive-sync metadata and hooks, connector/CRTC `VRR_ENABLED` discovery,
the legacy refusal note, asynchronous flip flags, and the VT presenter passing a tearing
surface through to an async flip.  The full suite reports 45 suites, 1391 tests, 0 failed,
0 skipped.  `./scripts/purity-check.sh` reports `purity: ok` and `./scripts/check-loads.sh`
loads all six systems and reports `purity: no libwayland or libwlroots in the image`.
