# D165 — Primary selection and data-control share the seat's selections

**Date:** 2026-12-05
**Status:** implemented (phase 6).
**Slice:** the two clipboard protocols beside `wl_data_device_manager`

Phase 6's protocol order put primary selection and data-control next.  They are one
slice because they are the same problem from two sides: the primary selection is X11's
middle-click clipboard, and data-control is a clipboard manager's view of both
selections.  Implementing either alone would have left the other's objects unable to
see the same data.

**Primary selection is focus-gated; the normal selection is not.**  The protocol says
only the client with the keyboard hears a non-null primary offer.  Each
`zwp_primary_selection_device_v1` therefore remembers the offer it was last shown, the
seat calls `PRIMARY-SELECTION-FOCUS-CHANGED` after the keyboard enter/leave events, and
a client that loses focus is sent `selection` with a null id only if it had something
to lose.  The client that owns the source is not offered its own selection, the same
rule `wl_data_device` follows, because GTK reads its own offer as "somebody else took
the clipboard".

**Data-control is the standard staging protocol, not wlr's.**  `ext_data_control_v1`
is the standardized successor to `wlr-data-control-unstable-v1`, it is what
wl-clipboard 2.3 negotiates, and it carries both selections in one device.  The server
advertises it to every client: this slice has no privilege separation, and a compositor
that adds one would gate the bind, not the protocol.

**A selection source is a shared idea, not one class.**  A seat's selection can be a
`wl_data_source`, a `zwp_primary_selection_source_v1` or an
`ext_data_control_source_v1`.  Four generics -- mime types, send, cancelled, target --
are all an offer needs, with methods on each source class, so an offer of any kind
forwards a receive to whatever source is behind it.  This is what makes a selection set
through data-control visible to a normal client, and a normal client's selection
visible to a clipboard manager, without either protocol naming the other.

**Mirroring is a seat hook.**  `SET-SEAT-SELECTION` and `SET-SEAT-PRIMARY-SELECTION`
call `NOTE-SELECTION-CHANGE`; data-control registers
`NOTIFY-DATA-CONTROL-SELECTION-CHANGE` once per seat when its first device is made.
The data device and the primary selection module never call data-control directly.

**What a replacement does.**  A selection set over an existing one now sends
`cancelled` to the old source before it stops being current; wl_data_source's own
documentation asks for that and the primary selection protocol says it explicitly.  The
new selection is installed first, so a client that reacts by destroying the old source
cannot clear the new one on the way out.

**Tested at the wire and with a real client.**  Six raw-wire tests cover focus gating,
the descriptor crossing to a primary source, both directions of data-control mirroring,
a data-control source becoming a normal selection, `used_source`, and `invalid_offer`.
Live against the headless compositor, wl-clipboard 2.3 copied and pasted both the
primary and the normal selection exactly once each; its primary path goes through
data-control, which is the path this decision is about.
