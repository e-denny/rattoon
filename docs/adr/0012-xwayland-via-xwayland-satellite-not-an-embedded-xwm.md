# D12 — Xwayland via `xwayland-satellite`, not an embedded XWM

**Status:** accepted (user requirement)

**Context.** wlroots' `xwayland` module (XWM, selection bridge, window→surface mapping) is
thousands of lines and the least pleasant code in the tree. `xwayland-satellite` is a
separate rootless Xwayland integration that acts as both a Wayland client and an X server
for the compositor.

Its actual requirements were checked against the project's README, not assumed:

- **Must have:** core interfaces (`wl_compositor`, `wl_surface`, `wl_output`), `xdg-shell`,
  and `wp_viewporter` (used for scaling).
- **Optional, improved with:** `linux-dmabuf`, `xdg-activation`, `xdg-decoration`,
  `xdg-foreign`, `pointer-constraints`, `primary-selection`, `tablet`, fractional scale.
- **Not required:** `wlr-layer-shell`, `wlr-foreign-toplevel`, `xwayland-shell`, or any
  compositor-internal XWM.

**Decision.** Defer X to phase 6/7 and support `xwayland-satellite` as a supervised child
process. On-demand activation uses its `-listenfd` mode (spawn with a display number and a
listening fd, as niri does); otherwise it starts after compositor init and X clients get
`DISPLAY` pointing at it. No X protocol code, no XWM, no X selection bridge in `cl-rattoon`.

**Consequences.** The Xwayland cost collapses from "thousands of lines" to "spawn and
supervise a process", because we implement `xdg-shell` and `viewporter` anyway. X clipboard
and X window management are satellite's problem. The `xwayland-shell` protocol is not
needed. Risk moves to process supervision and to satellite's optional-protocol wishes,
which are phase 6-7 items regardless. Cost of reversal: low — replacing a child process
with an in-process XWM later would not change the rest of the compositor.
