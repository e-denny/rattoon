# D19 — One object table and one socket-name rule, in the core

**Status:** accepted

**Context.** Phase 1 needs what phase 0's client already had: an object table per connection
and the two id namespaces (`2 .. 0xFEFFFFFF` for the client, `0xFF000000 ..` for the server),
with lowest-free-id allocation. It also needs the socket-name rule
(`$WAYLAND_DISPLAY` under `$XDG_RUNTIME_DIR`, absolute names used as-is) that the client
already implemented. Two copies of either would drift, and the second copy would be the one
nobody tested.

**Decision.** `cl-wayland-core/src/object.lisp` (package `wayland.object`) owns the id ranges,
`object-table`, allocation and release; `wayland.client` and `wayland.server` both use it.
`wayland.io:socket-path` owns the socket-name rule, and `wayland.client:socket-path` is now a
thin wrapper that re-signals the failure as its own `client-error`.

**Consequences.**

- The client's `display-next-id` and `display-free-ids` slots are gone (replaced by the
  table); the suite stayed green, which is the check that nothing depended on them.
- Client and server id reuse is *lowest free id*, on purpose. This is not what libwayland
  does — its client reuses the most recently freed id first, which the C probe showed
  directly — and the docs were corrected rather than the code: which free id a client picks
  is invisible to the peer, ascending ids are easier to read in a trace, and the property
  that matters (the id comes back at all, because `wl_display.delete_id` arrived) is
  unchanged and now tested from outside by `tests/c-client`.
- A bad socket name is reported as `wayland.io:socket-path-error`; each end wraps it in the
  condition its callers already catch. One message, two vocabularies, no duplicated rule.
- `wayland.object` deliberately knows nothing about destruction or `delete_id`: who may
  recycle an id, and when, differs between the two ends and stays in their dispatch layers.
