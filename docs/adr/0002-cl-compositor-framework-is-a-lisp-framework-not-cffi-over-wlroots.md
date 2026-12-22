# D2 — `cl-compositor-framework` is a Lisp framework, not CFFI over wlroots

**Status:** accepted (user requirement)

**Context.** The convenience wlroots provides — backends, output lifecycle, renderer,
scene graph, seat/focus, shell protocol implementations — is exactly what a compositor
author needs. But binding to wlroots would import wlroots' C object model, its opaque
structs, `wl_list`, and its signal/listener boilerplate into Lisp, and would make the
"from scratch" work in D1 pointless.

**Decision.** Reimplement that layer in Lisp. Borrow wlroots' *decomposition* (the
module boundaries that are known to work), not its code or ABI. Naming: `cl-compositor-framework`.

**Consequences.** This is the largest single piece of work in the project (est. 20-35k
lines). It is also where Lisp pays off most: generic functions replace signal/listener
plumbing, CLOS subclassing replaces vtables, `:before`/`:after` methods replace
`wl_listener` stacks, and the whole layer is hot-reloadable.
