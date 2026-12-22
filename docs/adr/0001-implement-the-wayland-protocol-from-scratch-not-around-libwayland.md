# D1 — Implement the Wayland protocol from scratch, not around libwayland

**Status:** accepted

**Context.** `wayflan` demonstrates that a from-scratch client is not only possible but
nicer to use from Lisp: no per-proxy manual allocation, no toplevel-only C callbacks,
enums as keywords, hot-redefinable behaviour. All of that applies double to a *server*,
where libwayland forces an opaque `wl_resource`/vtable model.

**Decision.** `cl-wayland-core`, `-server` and `-client` implement the wire format,
object model and event loop in Lisp. No linkage to `libwayland-*`.

**Consequences.** We own protocol conformance and all the edge cases libwayland papers
over. Mitigation: mirror libwayland's undocumented behaviour deliberately (see
`docs/protocol-layer.md` §9), and run an interop matrix against real clients from day one.
We gain: real objects (not proxies to C structs), subclassing instead of vtables,
condition-based errors, and live redefinition.
