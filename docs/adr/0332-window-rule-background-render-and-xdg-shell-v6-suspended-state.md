# D332 — Window-rule `:background-render` keeps hidden windows running via the suspended state

**Date:** 2026-12-29
**Status:** accepted; headless and unit checks only, no hardware or VT gate.
**Slice:** Phase 4.4 of the Umbriel configuration plan
(`cl-wayland-server/src/objects.lisp`, `cl-wayland-server/src/xdg-shell.lisp`,
`cl-wayland-server/src/events.lisp`, `cl-wayland-server/src/package.lisp`,
`cl-compositor-framework/src/scene.lisp`,
`cl-compositor-framework/src/compositor.lisp`,
`cl-compositor-framework/src/package.lisp`, `rattoon/src/config-support.lisp`,
`rattoon/src/compositor.lisp`, `rattoon/src/init.lisp`,
`rattoon/config/init.lisp`, `tests/unit/config.lisp`,
`tests/unit/rattoon.lisp`, `tests/unit/xwayland.lisp`, `docs/`)

**Context.**  Umbriel's last small Phase 4.4 behaviour key, `background_render`,
keeps a hidden window drawing: a window on another workspace, behind a hidden tab,
in a hidden scratchpad, scrolled out of view or completely covered is normally
told its repaint is suspended and may stop drawing; `background_render = true`
keeps it running as if shown at the cost of the CPU/GPU time it spends.  Rattoon
already expresses visibility by scene-node visibility and never told a client its
repaint was suspended, so the baseline behavior was only implicit and hidden
windows simply stopped receiving frame callbacks.  The protocol carries the state
in xdg-shell v6 (`xdg_toplevel.state.suspended`), while rattoon's global was still
version 2.

**Decision.**

1. **The xdg-shell global moves to version 6 and the server honours the added
   versions.**  The framework advertises `xdg_wm_base` at version 6.  The server
   implements the version-3 positioner requests (`set_reactive`, `set_parent_size`,
   `set_parent_configure`), `xdg_popup.reposition` with `repositioned`, the
   version-5 `wm_capabilities` event sent once before a toplevel's first configure
   (`window_menu`, `maximize`, `fullscreen`, `minimize`) and the version-6
   `suspended` state value.  `configure_bounds` is optional and still not sent;
   the version-7 constrained state values are not advertised because the global
   stops at 6.  `toplevel-state-array` includes `suspended` only when the
   toplevel's xdg_surface was created at version 6 or newer, so older clients see
   their previous state arrays unchanged (D262, D332).
2. **The server records and sends suspension per toplevel.**
   `xdg-toplevel-suspended-p` stores the state.  `srv:set-toplevel-suspended`
   sets it and, for a mapped version-6 shell, sends a configure at
   `SRV:TOPLEVEL-WANTED-SIZE` with the complete state array; a client below
   version 6 records the bit without being configured.  A change before mapping
   is carried by the next configure.
3. **The framework computes visibility from the scene's clips.**
   `cf.scene:scene-visible-surfaces` returns the surfaces with at least one buffer
   draw item whose full-output clip is not `:empty`, so a hidden node, an
   off-screen node (scrolled out of view) and a fully covered item are absent while
   a partially visible window is present.  `render-output-frame` returns this list
   as a fifth value and `render-frame` aggregates it across the outputs that
   painted.  `sync-window-suspensions` updates every mapped toplevel: visible
   windows are not suspended; hidden or covered windows are suspended unless the
   compositor's `cf:window-surface-background-render-p` policy says to keep them
   running.  A locked or blanked session and a powered-off (disabled) output leave
   windows unsuspended, and an enabled output that did not paint this frame leaves
   its windows' state unchanged (D332).
4. **Background windows keep their callbacks and buffers flowing.**
   `sync-window-suspensions` returns the hidden windows whose policy keeps them
   running; `render-frame` adds them to the frame's surface list so their current
   buffers are released and `srv:surface-presented` fires their frame callbacks
   even though no item was drawn for them.  Without the policy the hidden window
   receives the suspended configure and its callbacks wait.
5. **Rattoon exposes `:background-render` as a live window-rule boolean.**
   `ADD-WINDOW-RULE` accepts the boolean in `+window-rule-placement-keys+` and its
   boolean vocabulary; `cf:window-surface-background-render-p` resolves the first
   matching rule for the toplevel.  Adding a rule and finishing a configuration
   load request a frame so the state is reconciled; visibility changes already
   mark frames dirty.
6. **`:hdr` stays refused by name.**  Rattoon has no output HDR policy or
   DRM/colour HDR pipeline yet, and the plan defers HDR/colour management to
   Phase 9; `ADD-WINDOW-RULE` refuses `:hdr` with a message naming it instead of
   pretending to configure a subsystem that does not exist.

**Consequences.**  A hidden, off-screen or fully covered window now receives the
xdg-shell v6 `suspended` state by default, and a well-behaved client can stop
drawing; `:background-render t` suppresses that state and keeps the window's frame
callbacks and buffer releases running, so clients that tie work to drawing keep
progressing while hidden.  The reload that adds or drops the rule updates the
hidden window on the next frame, and showing the window again clears the state.
The protocol bump also makes version-3 popup repositioning and version-5
capabilities available to clients; older clients keep their previous state arrays.
`:hdr`, the shader-effect keys and layer-rule `:corner-radius` remain feature gaps
waiting on their subsystems.

**Evidence.**  `wayland.test.config` adds
`window-rule-background-render-validates` (boolean stored, explicit nil kept) and
`window-rule-hdr-is-refused-by-name`.  `wayland.test.rattoon` adds
`window-rule-background-render-keeps-hidden-windows-drawing` (a visible window is
not suspended; after switching workspace it is suspended with the suspended state
in its configure and its frame callback waiting; `:background-render t` clears the
suspended state and fires the callback; a reload without the rule suspends it
again; switching back clears suspension) and
`a-covered-window-is-suspended-until-background-render-asks-otherwise` (a window
completely covered by another opaque window is suspended, and `:background-render t`
keeps it running).  `wayland.test.xwayland` updates the advertised global version
to 6.  Targeted suites `config rattoon` report 2 suites, 497 tests, 0 failed, 0
skipped; targeted server-side suites `server client tinywl xwayland layer-shell
activation-toplevels` report 6 suites, 207 tests, 0 failed, 0 skipped; the full suite
reports 59 suites, 1833 tests, 0 failed, 0 skipped.
`./scripts/check-loads.sh` loads all six systems and reports `purity: no
libwayland or libwlroots in the image`; `./scripts/purity-check.sh` reports
`purity: ok`; `./scripts/rattoon.sh --check-config` reports `loaded` for both
`rattoon/config/init.lisp` and the user's `~/.config/rattoon/init.lisp`;
`git diff --check` is clean.  No live VT/DRM/nested/hardware session was run.
