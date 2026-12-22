# D166 — Layer surfaces are panels, not windows

**Date:** 2026-12-05
**Status:** implemented (phase 6).
**Slice:** `wlr-layer-shell`, version 4

The protocol order after decorations put `wlr-layer-shell` next.  It is what a desktop's own
chrome speaks: a bar, a wallpaper, a notification, a lock screen.  None of them is a window --
none has a title, an application id or a place in the focus stack -- so the slice needed a
second kind of role beside xdg-shell, not another xdg-shell role.

**The protocol is a role, and its state is double-buffered.**  `get_layer_surface` links a
`zwlr_layer_surface_v1` from the wl_surface's shell slot, and the same three commit hooks
xdg-shell uses call its methods.  Everything the client sets -- layer, size, anchor, exclusive
zone, the four margins, keyboard interactivity -- is pending until the next `wl_surface.commit`,
which is the protocol's own difference from xdg-shell's immediate `set_title`.  The handshake
is xdg-surface's: a bufferless first commit, a configure carrying a size, an ack, then a buffer,
and a buffer before the ack is `invalid_surface_state`.  A zero dimension is legal only with
both opposite anchors on that axis, because zero asks the compositor to assign the span; without
them it is `invalid_size`.  Version 4 is advertised: set_layer, the manager's destructor and
on_demand interactivity are in, and version 5's `set_exclusive_edge` is not needed while a
corner-anchored zone is treated as zero.

**Placement is the compositor's one unanswered question.**  The state machine cannot answer a
zero size or an exclusive zone: both need the output and the other surfaces.  The server
therefore calls `layer-surface-committed` with the surface and the role, and the framework
answers by calling back `configure-layer-surface` with the size it decided.  The default method
echoes the client's request, zero included, which is all a transport-only server can honestly
say.  A configure is sent only when the decided size changed, so a buffer commit that arranged
every layer surface costs no protocol traffic.

**The basic policy.**  `cf.backend.headless`'s `src/layer-shell.lisp` arranges every layer
surface after any of them commits, which is what makes a bar's exclusive zone move a
notification that was not committed.  A positive zone reserves its distance plus the margin on
an edge; a zone on a corner, two parallel edges, all four edges or no edge reserves nothing, as
the protocol says.  A zero zone places the surface inside the usable area; -1 places it against
the output's edges.  A zero dimension spans between its opposite anchors, margins and usable
area included.  The four layers stack around ordinary windows -- background, bottom, windows,
top, overlay -- by inserting a node at its layer's boundary rather than raising it over
everything.  Keyboard interactivity decides focus: `exclusive` on the top or overlay layer
holds the keyboard, `on-demand` is focusable by click, and `none` is never focused; a window
cannot take the keyboard while an exclusive surface exists.  That last rule is the lock-screen
and password-prompt case stated once, in the focus policy both the map and click paths ask.

**Popups from a layer surface are supported.**  `get_popup` adopts an xdg_popup created with a
null xdg_surface parent, and `popup-parent-surface` gives placement the layer surface's
wl_surface, so a panel's menu is configured relative to the panel.  It is not added to a
toplevel's popup list, because it has no toplevel: raising a layer surface does not yet raise
its menus with it, and the "only the topmost popup may be destroyed" rule is not enforced for
them.

**Not in this slice.**  Layer rules -- a namespace choosing a layer or a named bar's place --
are the roadmap's separate item and need a configuration consumer.  Multi-output placement is
not modelled: the framework has one output, so an exclusive zone is the whole output's.  The
`set_exclusive_edge` disambiguation and wlr's older data-control variant are not implemented.

**Landed.**  `cl-wayland-protocols` generates `wlr-layer-shell-unstable-v1` from the vendored
XML.  `cl-wayland-server/src/layer-shell.lisp` is the state machine: the state struct, the
committed accessors, the manager and every request, the configure/ack bookkeeping,
`close-layer-surface`, and the two compositor hooks `layer-surface-committed` and
`layer-surface-closed`; `objects.lisp` holds the two classes and the layer-popup parent link.
`cf.backend.headless` advertises the global at version 4 and `src/layer-shell.lisp` is the
policy: the usable area, one surface's rectangle, layer stacking, arrangement, keyboard
interactivity and the exclusive-focus rule.  Twenty-two tests cover the wire (configure, ack,
buffer-before-ack, zero size, every request applied at commit, the four error codes, destroy,
close, and a layer surface as a popup parent), the arithmetic (a full-width bar, a zero-zone
notification, margins, centring, a corner zone reserving nothing, layer order) and a real
client against the headless compositor, whose pixels reach the screen.  Live, a real
GTK4 client (`gtk4-layer-demo`, namespace `demo`) created a layer surface, was configured
200x200, acked, mapped and was configured again; waybar and swaybg were refused because they
bind `wl_compositor` version 4 and this compositor advertises 3, which is now a roadmap item.
