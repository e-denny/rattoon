# D263 — Accept a roleless bufferless commit before `xdg_wm_base.get_xdg_surface`

**Context.**  With D262 landed, `xwayland-satellite` 0.8.3 starts on demand and `xprop`
reads root properties, but the first real X11 window failed.  The satellite proxies
Xwayland's Wayland connection and translates an X11 window into an `xdg_toplevel`; after
the surface is created it forwards Xwayland's `wl_surface.attach(nil, 0, 0)` and
`wl_surface.commit`, and only then calls `xdg_wm_base.get_xdg_surface` on that surface.
The server's role guard rejected any `get_xdg_surface` on a surface whose
`surface-committed-p` was set (from the older reading of the xdg_surface text), so it
answered `wl_display.error` with `xdg_wm_base.error.role`.  The satellite died with exit
101, the supervisor restarted it, and xterm's X connection closed with "fatal IO error 11
(Resource temporarily unavailable)" on display `:1`.

**Decision.**  `xdg_wm_base.get_xdg_surface` refuses a surface that already carries a role
(the existing `already_constructed` branch) or already has a buffer, current or pending;
a roleless commit with no buffer is accepted.  The bufferless null attach and commit that
`xwayland-satellite` forwards do not map or construct anything, and rejecting them makes
the satellite model X11 window creation unusably strict.  Once the `xdg_surface` exists,
the next commit still sends the initial configure through the normal handshake.

**Consequences.**  `xwayland-satellite` can map X11 windows: under a headless rattoon
session xterm's surface maps (`toplevel 32 mapped (title "sh")`), takes keyboard focus and
exits 0.  A surface with a real buffer attached or committed before `get_xdg_surface`
still gets `xdg_wm_base.error.role`.  No protocol objects or versions change, and the
other role holders (`layer-shell`, `session-lock`) keep their own constructed checks.

**Evidence.**  `wayland.test.server` adds two tests: a roleless bufferless commit followed
by `get_xdg_surface`/`get_toplevel` is accepted and the next commit produces the 0x0
configure, while the same sequence with a buffer attached is refused with
`xdg_wm_base.error.role`.  `WAYLAND_DEBUG=1` recorded xwayland-satellite 0.8.3 sending
`wl_surface.attach(<nil>)`, `wl_surface.commit`, then `xdg_wm_base.get_xdg_surface`, and
the probe against a headless rattoon session now starts xterm and maps its toplevel.
The full suite reports 47 suites, 1426 tests, 0 failed, 0 skipped, and
`scripts/xwayland-gate.sh` reports `xwayland-gate: 16 checks, 0 failed`.
