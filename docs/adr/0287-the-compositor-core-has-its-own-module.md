# D287 — The compositor core has its own module

**Date:** 2026-12-21
**Status:** accepted; unit tests only, no hardware needed.
**Slice:** `cf.compositor`, the shared compositor core and the thin headless adapter

**Context.** The shared compositor mechanism and the memory backend were one
implementation inside `cf.backend.headless`.  VT and nested reached the shared
accessors and frame hooks through a package named for another backend; the policy
modules that answer protocol seams for every backend lived in that package too; and
tests and gates built the mechanism by calling `make-headless-compositor`, which also
allocated a memory target that a backend with its own scanout or parent buffers did
not use.  The 279-export interface blurred which names are the compositor core's and
which belong to the memory output.

**Decision.** Split the shared compositor core out into `cf.compositor`
(`cl-compositor-framework/src/compositor.lisp`), and leave
`cf.backend.headless` as the thin adapter for memory outputs (D286's "one owner"
style: retire the old names, no aliases).

1. **One shared core.** `cf.compositor` owns the classes `compositor` (renamed from
   `headless-compositor`) and `output` (renamed from `headless-output`), the protocol
   resource classes `cf-surface`, `cf-compositor` and `cf-output`, `make-compositor`
   and `make-output`, the display and globals, scene and seat wiring, focus stack,
   keybindings, grabs, damage accounting, the frame loop, synthetic input injection
   (`inject-*`, `handle-touch-input`, `handle-tablet-input`), readback
   (`frame-pixel`, `frame-octets`, `frame-pixel-device`, `output-damage-bounds`,
   `write-frame-png`) and the PNG writer (`write-png`; `cf.backend.headless.png` is
   gone).  The policy modules that were in `cf.backend.headless` move to
   `cf.compositor`: color, cursor-shape, diagnostics, idle, idle-inhibit,
   input-method, layer-shell, logind, output-management, presentation-time,
   session-lock, tablet, tearing and touch.  The `cf` package imports and re-exports
   the new surface (`cf:compositor`, `cf:output`, `cf:make-compositor`,
   `cf:make-output`, `cf:write-png`); the old type names are gone.
2. **The target seam is explicit.** `make-compositor` and `make-output` take
   `:target`: `T` allocates a renderer target of the output's device size, `NIL`
   leaves the target absent for a backend frame preparer, and a render target object
   is used as given.  `make-headless-compositor` and `make-headless-output` simply
   call the shared constructors with `:target T` and the `HEADLESS-1` output name;
   the shared default name is `output-1` and its description is
   `cl-compositor-framework output`.  `set-output-scale`, `resize-output` and
   `resize-compositor` rebuild only a target the framework already owns, so an
   output created with `:target NIL` stays the backend's.
3. **Backends use the core without naming headless.** `cf.backend.nested` builds a
   compositor with `make-compositor :target NIL` (no throwaway memory target),
   installs its frame preparer/presenter, and calls the shared injection and
   readback names through the `compositor` nickname; `cf.backend.vt` and
   `cf.switcher` do the same.  `make-tinywl` and `make-rattoon` gain `:target`
   (default `T` for headless sessions), and the VT entry paths pass `:target NIL`
   before installing the VT frame hooks.  `make-rattoon` also passes `output-name`
   to the framework output, and rattoon's `output-headless` accessor becomes
   `output-framework`; the `cf-compositor` resource slot `headless` becomes `core`
   with accessor `cf-compositor-core`.
4. **Tests exercise the seam directly.** Existing test and gate fixtures now build
   the core with `cf:make-compositor :target T` (and `cf:make-output :target T`);
   `make-headless-compositor` is checked only as the headless adapter.  The new
   `wayland.test.compositor` suite builds `cf:make-compositor` with an explicit
   target, a caller-supplied render target, no target, injects a keybinding, and
   checks that the headless adapter supplies a memory target, without naming
   `cf.backend.headless`.

**Consequences.** VT and nested no longer depend on a package named for the headless
backend, and neither allocates an unused memory target on start-up.  The compositor
mechanism has one interface and one home; a test can construct and drive it with
`cf:make-compositor` and `cf:make-output` alone, and the memory backend is a
two-function adapter plus its default output name.  The shared core's default output
name is now `output-1`; code that relied on a framework output being called
`HEADLESS-1` should use `make-headless-compositor` or name the output explicitly.
`GLOSSARY.md` redefines **Compositor** as the shared framework object/module and
calls rattoon and cl-tinywl compositor programs whose policy classes extend it;
`docs/framework.md`, `docs/architecture.md`, `docs/memory-and-rendering.md`,
`docs/protocol-layer.md`, `PLAN.md`, `README.md` and
`docs/rattoon-architecture.html` describe the split.

**Evidence.** The new `wayland.test.compositor` suite passes 5 tests; the targeted
`compositor rattoon tinywl` run passes; the full suite reports 58 suites, 1,643
tests, 0 failed, 0 skipped.  No hardware gate or purity check was run for this
change.
