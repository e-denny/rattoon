# D10 — `cl-rattoon` targets daily-driver parity, not Umbriel's eye candy

**Status:** accepted (user requirement)

**Context.** Umbriel = wlroots + SceneFX fork: scrolling/dwindle/master/stacking layouts,
per-output workspaces, rules, blur, shadows, animations, HDR, VRR, explicit sync,
Xwayland, IPC, live-reloaded TOML.

**Decision.** v1 ("daily driver, no eye candy") = xdg-shell + layer-shell, master and
scrolling layouts, per-output workspaces, keybinds, config file, live control, screenshots, session
lock, clipboard/DnD, fractional-scale, cursor-shape, xdg-activation. Effects/HDR/VRR/
explicit sync/Xwayland are phase 7, not v1 gates.

**Consequences.** v1 is reachable. The scene graph and renderer are designed with effects
in mind (retained tree, damage, offscreen passes) so phase 7 does not require a rewrite.
