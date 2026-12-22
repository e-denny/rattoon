# D266 — Pointer constraints: lock or confine a pointer over the seat's focus and position

**Date:** 2026-12-19
**Status:** accepted and tested: 48 suites, 1462 tests, 0 failed. Not yet exercised with a
real game or 3D client.
**Slice:** phase 7, pointer constraints (`pointer-constraints-unstable-v1`)

**Context.**  `pointer-constraints-unstable-v1.xml` was vendored under
`protocols/wayland-protocols/unstable/pointer-constraints/` but not compiled, the server
had no `zwp_pointer_constraints_v1` or its lock and confine objects, and the framework's
pointer path had one absolute position with no way for a client to freeze it or keep it
inside a region.  A game could not capture the pointer and a 3D view could not confine it
to its window.

**The decision.**
1. **The protocol state machine lives in the server.**
   `cl-wayland-protocols` compiles `pointer-constraints-unstable-v1`.  A new
   `cl-wayland-server/src/pointer-constraints.lisp` implements
   `zwp_pointer_constraints_v1` version 1, `zwp_locked_pointer_v1` and
   `zwp_confined_pointer_v1`: the manager makes one object per request, a surface may have
   at most one constraint per seat (`already_constrained` is error 1 on the manager), the
   initial region and the double-buffered `set_region` are snapshotted at request time and
   intersected with the surface's committed input region, the lifetime is oneshot
   (spent by its first deactivation) or persistent, and the locked pointer's cursor
   position hint is double-buffered.  `set_region` and the hint become current in
   `surface-pointer-constraint-commit`, a new commit hook called after the input region
   is current.  Destroying the constraint releases the pointer (no event on the destroyed
   id), a destroyed surface or pointer leaves the object inert but destroyable, and a
   destroyed manager leaves its constraints working.
2. **The seat evaluates constraints at focus, motion and commit.**  `set-pointer-focus`
   deactivates the old surface's active constraint after the wl_pointer leave and checks
   the new surface after enter; `send-pointer-motion` suppresses `wl_pointer.motion` and
   freezes the seat's position for a locked pointer, clamps the position into the region
   for a confined one, and then re-evaluates the surface's constraints so moving into a
   region activates a pending constraint.  The events are the protocol's:
   `locked`/`unlocked` and `confined`/`unconfined`.  A region that no longer contains the
   pointer after a commit deactivates the constraint (the spec lets a compositor do this
   instead of warping).  `active-pointer-constraint`,
   `pointer-constraint-effective-region`, `pointer-constraint-contains-p` and
   `pointer-constraint-clamp-point` are the questions the framework asks.
3. **The framework freezes or clamps the scene cursor.**  `make-headless-compositor`
   advertises the pointer-constraints global.  In
   `cl-compositor-framework/src/headless.lisp`, `inject-pointer-motion` checks the active
   constraint on the focused surface: under a lock it does not move the scene cursor node
   (hit testing and drawing keep agreeing) and emits only relative motion; under a
   confinement it clamps the requested position into the region in surface-local
   coordinates (through the surface node's scene transform) before moving the cursor node,
   so the pointer stops at the region's edge.  While a compositor grab holds the pointer,
   grabs still decide and no constraint applies.
4. **Tests and docs record the contract.**  `tests/unit/pointer-constraints.lisp` adds a
   suite of 34 tests: the globals, object creation and wrong-type refusals, the
   `already_constrained` rule, activation on focus and motion, locking and clamping,
   oneshot and persistent deactivation, double-buffered region and cursor hint, the region
   intersection with the input region, inert objects on surface/pointer/manager
   destruction, and the framework's cursor freeze and clamp.

**Consequences.**  A client can lock its pointer (no `wl_pointer.motion`, position
frozen, buttons and axis unaffected, relative motion still delivered) or confine it to a
region of its surface (the cursor clamps at the edge), and the constraint ends when the
pointer leaves or the region moves off it.  `docs/framework.md`, `docs/roadmap.md` and
`PLAN.md` describe the resulting behaviour.  Known limits: the cursor position hint is
recorded but no compositor warps the pointer to it on unlock; an active confinement whose
region stops containing the pointer deactivates rather than warping into the new region;
and a constraint is not considered while a compositor grab owns the pointer.  The
protocol is driven by the headless compositor's injected motion, not by a real game.

**Evidence.**  `wayland.test.pointer-constraints` adds 34 tests (30 protocol-level, four
driving `cf:inject-pointer-motion`), and the full suite reports 48 suites, 1462 tests,
0 failed, 0 skipped.  `./scripts/purity-check.sh` reports `purity: ok` and
`./scripts/check-loads.sh` prints `loaded rattoon` with
`purity: no libwayland or libwlroots in the image`.
