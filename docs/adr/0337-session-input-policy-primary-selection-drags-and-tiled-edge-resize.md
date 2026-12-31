# D337 — Session input policy: primary selection, drags and tiled edge resizing

**Date:** 2026-12-29
**Status:** accepted; unit and headless checks only, no live desktop session.
**Slice:** Phase 5.5 of the Umbriel configuration plan
(`cl-wayland-server/src/objects.lisp`,
`cl-wayland-server/src/primary-selection.lisp`,
`cl-wayland-server/src/package.lisp`,
`cl-compositor-framework/src/compositor.lisp`,
`cl-compositor-framework/src/package.lisp`,
`rattoon/src/compositor.lisp`, `rattoon/src/input.lisp`,
`rattoon/src/drag.lisp`, `rattoon/src/focus.lisp`,
`rattoon/src/pointer.lisp`, `rattoon/src/config.lisp`,
`rattoon/src/package.lisp`, `rattoon/rattoon.asd`,
`rattoon/config/init.lisp`, `tests/unit/config.lisp`,
`tests/unit/rattoon.lisp`, `docs/`)

**Context.** Umbriel's top-level `[input]` table holds seven mouse and clipboard
behaviours that are not device settings: middle-click paste, whether an application
may ask to move its own window, what the other button retargets during a move drag,
a Mod+right double-click action, modifier-free tiled edge resizing, edge scrolling
while dragging, and X11 desktop input permission.  Rattoon had none of these as
configuration; its pointer button policy was a single `on-pointer-button` method in
`drag.lisp`, its primary-selection global was unconditional, and it had no EIS/X11
desktop input path to gate.

**Decision.**

1. **`SET-INPUT` owns the session's pointer behaviours.**  One setter mirrors
   Umbriel's `[input]` section and owns all its keys as a section (omitted keys reset
   to defaults; `BEGIN-CONFIGURATION` resets the whole policy before a reload):
   `:middle-click-paste` (default T here, unlike Umbriel's false),
   `:client-window-drag` (default T), `:window-drag-toggle` (`:none`, `:floating` or
   `:pinned`), `:mod-right-double-click` (`:none` or `:maximize`), `:tiled-edge-resize`
   (default NIL), `:drag-edge-scroll` (boolean or a plist with `:enabled`,
   `:trigger-zone` 1..1000, `:delay-ms` 0..10000 and `:max-speed` 1.0..100000.0;
   default disabled) and `:x11-input-allow`.  `:x11-input-allow t` is refused by name
   with an explicit message because rattoon has no EIS/X11 desktop input backend;
   `nil` is accepted as the default.  Unknown keys and invalid values are refused.
2. **Primary-selection paste is live-toggleable at both the display and the seat.**
   The framework keeps the primary-selection global's handle; `cf:set-primary-selection-enabled`
   removes the global and clears the seat's selection when turned off, and advertises
   the manager again when turned back on.  The server seat gains
   `seat-primary-selection-enabled-p`: while false, `set-seat-primary-selection`
   cancels a proposed source and sends no offers, and existing devices receive a null
   selection, so a client that bound the manager before the policy change cannot paste
   either.  Clients that only bind globals at startup may need a restart after it is
   turned back on, as in Umbriel.
3. **Client window drag is policy on the move request.**  `:client-window-drag nil`
   refuses an application's `xdg_toplevel.move` request before the framework starts a
   move grab; a tiled window is still refused as the arrangement owner regardless, and
   a floating window's move drag remains the default.
4. **The other main button retargets a move drag on drop.**  During a move drag
   (compositor floating drag or an application-requested move grab), a right press is
   consumed and changes the pending drop target according to `:window-drag-toggle`:
   `:floating` toggles tiled/floating, `:pinned` toggles pinned/unpinned, `:none`
   consumes the button without changing the target.  The target applies when the
   initiating button releases; tiling a floating drop removes the frame and adds the
   window to the arrangement, pinning a fullscreen window is skipped, and the press and
   its release are swallowed.  Rattoon has no tiled move drag yet, so a
   `:floating` toggle can only tile a floating window; it does not create a floating
   window from a tiled drag.
5. **Mod+right resizing and double-click maximize.**  With the drag modifier held, a
   right press on a window starts a resize: a floating window picks its nearest edge or
   corner and uses the floating grab; a tiled window picks the nearest layout or region
   boundary and uses the boundary grab.  With `:mod-right-double-click :maximize`, the
   first press records the click and starts a pending grab that only begins resizing
   after the pointer moves more than eight pixels; a second press on the same window
   within 300 ms and eight pixels toggles maximize instead, swallowing both button
   events.  `:none` starts the resize immediately.
6. **`tiled-edge-resize` turns tiled bounds into modifier-free drags.**  A left press
   on a tiled boundary (border, gap or outermost few pixels that coincide with a
   layout/region boundary) starts the same boundary grab the drag modifier uses, with
   the resize arrow shown on hover; the tiled edge is not used over a floating window,
   an exclusive-keyboard layer or a grab.  A second press on the same edge within
   300 ms and eight pixels equalises the two sides: a frame split, master ratio or
   region split becomes `1/2`, and a scrolling strip's column width becomes half the
   region width.  Edges the layout has no boundary for (a dwindle edge at the screen,
   a single-tile outer edge) remain unresponsive, and Umbriel's scrolling
   stretch-to-full-edge maximized special case is not implemented.
7. **Drag edge scrolling pans a scrolling strip while a drag is held.**  With the
   feature enabled, a grab or data drag moving within `:trigger-zone` of either end of
   the pointer's scrolling region computes a signed linear speed toward that edge
   (zero at the zone's inner edge, `:max-speed` at the screen edge).  The delay is
   armed once when entering a zone/direction; a reactor tick then advances the group's
   `:scroll-offset` clamped to the strip and lays it out with animation off, and a data
   drag retargets the surface now under the stationary pointer.  Leaving the zone,
   ending the drag, disabling the option or a locked session stops the timer
   immediately.  Overview card edge scrolling, wheel pause and quadratic overview
   speed-up are not implemented.

**Consequences.**  A file can disable primary-selection paste and stop applications
from moving themselves, configure a two-button move drag toggle, give Mod+right a
resize and optional maximize gesture, resize tiled edges without a modifier, and scroll
a scrolling strip during a drag.  The defaults preserve rattoon's previous behaviour
(primary selection offered, client moves allowed, no toggle, resize-only Mod+right, no
tiled edge drag, no edge scroll).  Primary selection is gated in the seat as well as by
removing the global, so a client that cached the protocol still receives null
selections while off.  The X11 input permission key remains a documented feature gap
without an EIS backend.  Edge scrolling was tested with a synthetic timer step and a
drag in a headless session, not on a real mouse or touchpad.

**Evidence.**  `wayland.test.config` adds `set-input-validates-applies-and-resets`.
`wayland.test.rattoon` adds `set-input-configures-client-drag-and-toggle`,
`mod-right-double-click-maximizes-and-drag-resizes`,
`tiled-edge-resize-drags-and-double-click-equalises` and
`drag-edge-scroll-pans-a-scrolling-strip-and-stops-on-release`.  The `config rattoon`
suites pass (522 tests, 0 failed).  The full suite reports 59 suites, 1866 tests, 0
failed, 0 skipped.  `./scripts/check-loads.sh` loads all six systems with `purity: no
libwayland or libwlroots in the image`; `./scripts/purity-check.sh` reports `purity:
ok`; `./scripts/rattoon.sh --check-config` reports `loaded` for both
`rattoon/config/init.lisp` and the user's `~/.config/rattoon/init.lisp`; `git diff
--check` is clean.  No live desktop session, real X11 client or EIS backend was
exercised.

**Amended by D342.** Modifier-free tiled-edge resize still equalises frame, master and column boundaries; the region-split boundary was removed with the region tree.
