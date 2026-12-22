# D6 — Protocol definitions come from XML at build time, via an ASDF component

**Status:** accepted

**Context.** wayflan's best idea: `:wayflan-client-impl` teaches ASDF to compile a
protocol XML file into Lisp forms, so adding a protocol needs no build-system surgery.
Hand-written protocol bindings rot; generated ones track `wayland-protocols` releases.

**Decision.** Vendor `wayland.xml`, `wayland-protocols/*`, `wlr-protocols/*` and our own
`rattoon-*.xml` under `protocols/`. Provide an ASDF component type that turns any of them
into interface classes, enum keywords, opcode constants, dispatch tables and
documentation strings. Generated code is *metadata-driven with static fast paths*: a
runtime generic marshaller exists for protocols loaded after boot, but hot paths
(pointer, keyboard, frame callbacks, commits) compile to direct setters/readers.

**Consequences.** Regenerating on a protocol bump is a recompile. Load-time cost is
bounded by only generating protocols a system declares it implements.
