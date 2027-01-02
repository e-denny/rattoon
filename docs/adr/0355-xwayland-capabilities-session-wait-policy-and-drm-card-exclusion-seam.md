# D355 — Xwayland capabilities, session GPU wait policy, and the DRM card-exclusion seam

**Date:** 2027-01-01
**Status:** accepted; unit and configuration tests only, no hardware, VT, GPU or
real-client gate needed (no renderer/backend path changed; the DRM exclusion seam is
tested through fake card directories and a replaceable PCI-address question).
**Slice:** Umbriel configuration Phase 8.1 (`rattoon/src/xwayland.lisp`,
`rattoon/src/config.lisp`, `rattoon/src/compositor.lisp`, `rattoon/src/session.lisp`,
`rattoon/src/package.lisp`, `rattoon/config/init.lisp`,
`cl-compositor-framework/src/drm.lisp`, `cl-compositor-framework/src/vt.lisp`,
`cl-compositor-framework/src/package.lisp`, `tests/unit/xwayland.lisp`,
`tests/unit/config.lisp`, `tests/unit/drm.lisp`, `tests/unit/rattoon.lisp`, `docs/`).

**Context.**  Phase 8.1 in `docs/umbriel-config-plan.md` asks for Umbriel's Xwayland
general keys (`xwayland_native_resolution`, `xwayland_xsettings`,
`xwayland_primary_output`), the NVIDIA synchronization workaround, and DRM card
exclusions (`ignored_devices`, `ignored_pci_addresses`).  Rattoon's X11 support is the
external `xwayland-satellite` bridge (D12, D262), not an embedded XWM: the installed
0.8.3 satellite always draws X11 at the outputs' physical resolution, always claims the
XSETTINGS selection and reacquires it when the owner disappears, chooses the RandR
primary from the focused X11 window's output, and has no flags or control channel for
those behaviours.  Rattoon's GPU renderer likewise always waits with `glFinish` before
a scanout flip, so the NVIDIA workaround describes its current wait rather than a
switch; skipping it would need an explicit-sync renderer fence the render path does not
have.  Card selection is `cf.backend.vt:choose-cards` (D231, D275), but rattoon
evaluates the configuration file after the VT session has already opened its cards.

**Decision.**

1. **`SET-XWAYLAND` accepts the satellite's fixed capabilities and refuses alternatives
   by name.**  New compositor slots
   `compositor-xwayland-native-resolution` (default T),
   `compositor-xwayland-xsettings` (default T) and
   `compositor-xwayland-primary-output` (default NIL) are reset in
   `BEGIN-CONFIGURATION` and returned in the setter's plist.  `:NATIVE-RESOLUTION`
   accepts T and refuses NIL because xwayland-satellite always presents physical
   resolution; `:XSETTINGS` accepts T and refuses NIL because the satellite always
   claims the selection; `:PRIMARY-OUTPUT` accepts NIL or `""` as the unmanaged default
   and refuses a named output because the satellite follows the focused X11 window's
   output and exposes no pinning channel.  Non-boolean values, non-string primary
   outputs, odd plists and unknown keys are validated.  An omitted key keeps the
   default/previous value within a load, a reload resets them, and a refusal leaves
   the previous settings untouched.  Rattoon stays satellite-only rather than gaining
   built-in Xwayland semantics in this slice.
2. **`SET-SESSION` owns the general session policy.**  A new
   `compositor-nvidia-sync-workaround` slot (default T) is reset by
   `BEGIN-CONFIGURATION`; `(set-session :nvidia-sync-workaround t)` records the wait
   rattoon's GPU renderer already performs and NIL is refused by name until a
   renderer-level explicit-sync fence exists.  Values other than T/NIL and unknown
   keys are validated.  This is the seam Phase 8.2's `:focus-on-activate` and
   `:attach-modal-dialogs` will extend.
3. **The DRM card-selection seam accepts exclusions.**  `cf.backend.drm` gains
   `drm-sysfs-pci-address`, reading `PCI_SLOT_NAME=` from the card's uevent (NIL for a
   virtual or missing card).  `cf.backend.vt:choose-cards` and `choose-card` accept
   `:excluded-devices` (normalised through `truename` so `/dev/dri/by-path` symlinks
   match their `cardN` nodes), `:excluded-pci-addresses` (case-insensitive) and a
   replaceable `:pci-address` function designator for tests.  Exclusions are applied
   before the virtual-card preference and the no-screen fallback, so an excluded card
   can never be resurrected; excluding every card answers NIL.  `rattoon:start` takes
   `:ignored-devices` and `:ignored-pci-addresses` and passes them to `choose-cards`
   when no explicit `:card`/`:cards` was named.  Explicit card flags still win.
4. **The DRM exclusion configuration keys stay split off.**  Because the configuration
   file is evaluated after the VT session's cards are chosen, no `set-drm` setter is
   added in this slice: accepting one would silently do nothing at startup, which the
   plan forbids.  The plan leaves that sub-item unchecked and records the blocker as an
   early-configuration path (configuration must reach card selection before a session
   opens DRM).  The backend/session seam is implemented and tested so that path has a
   ready consumer.

**Consequences.**  A copied Umbriel `[general]` Xwayland block with the default
capability values loads, while asking for logical-resolution X11, no satellite
XSETTINGS manager or a pinned X11 primary fails with a message naming the missing
behaviour.  `SET-SESSION :nvidia-sync-workaround t` is explicit configuration for the
existing wait and `nil` fails loudly instead of pretending to skip it.  A caller of
`rattoon:start` or `vt:choose-cards` can exclude a GPU by path or PCI address, with
symlink aliases and virtual-card fallback handled; `/dev/dri/by-path` links and
PCI-address matching are unit-tested without opening a card.  The configuration
surface still has no DRM exclusion setter until startup order allows it.

**Evidence.**  `wayland.test.xwayland` adds
`xwayland-settings-name-only-satellite-capabilities` (accepted true/true/NIL values,
returned plist and slots, empty primary output, refusals naming native-resolution,
xsettings, primary-output and unknown keys, and unchanged state after a refusal).
`wayland.test.config` adds
`set-session-and-xwayland-capabilities-validate-and-reset` (apply, reload reset,
validation and refusal names).  `wayland.test.drm` adds
`sysfs-pci-address-comes-from-the-uevent` (PCI_SLOT_NAME line, missing card, virtual
card).  `wayland.test.rattoon` adds
`card-choice-honours-excluded-devices-and-pci-addresses` (path exclusion, by-path
symlink alias, PCI-address exclusion, combined exclusions, all-excluded NIL fallback,
`choose-card` passthrough).  Targeted `xwayland drm config rattoon`: **7 suites, 810
tests, 0 failed, 0 skipped — PASSED**.  Full suite: **62 suites, 1977 tests, 0 failed,
0 skipped — PASSED**.  `./scripts/check-loads.sh`: all six systems loaded and
`purity: no libwayland or libwlroots in the image`; `./scripts/purity-check.sh`:
`purity: ok`; `--check-config` on the shipped `rattoon/config/init.lisp`, the user
`~/.config/rattoon/init.lisp` and a file exercising both new setters: `loaded`;
`git diff --check`: clean.  No hardware, VT, GPU or real-client gate was run.
