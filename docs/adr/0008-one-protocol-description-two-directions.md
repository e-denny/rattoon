# D8 — One protocol description, two directions

**Status:** accepted

**Context.** A compositor needs both ends: the server end, and a client end for the
nested backend, for tests, and for tooling (control-channel scripts, a session locker).

**Decision.** `cl-wayland-core` generates metadata once; `cl-wayland-client` and
`cl-wayland-server` consume it. `cl-wayland-client` is API-compatible in spirit with
wayflan (so wayflan examples port easily) but shares our objects, reactor and schema.

**Consequences.** Bugs found in one direction inform the other; the nested backend is
also a permanent conformance test for the server.
