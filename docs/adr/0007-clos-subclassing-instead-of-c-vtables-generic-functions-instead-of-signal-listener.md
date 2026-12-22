# D7 — CLOS subclassing instead of C vtables; generic functions instead of signal/listener

**Status:** accepted

**Context.** libwayland server objects carry an implementation vtable of function
pointers; wlroots adds `wl_listener` structs wired to `wl_signal`. Both are C's answer to
"let the user override behaviour". CLOS does this natively.

**Decision.** The generated `wl-surface`, `wl-output`, `wl-seat` classes are *subclassed*
by the framework (`cf-surface`, `cf-output`, `cf-seat`), whose slots hold compositor
state and whose `handle-request`/event methods hold behaviour. Framework events are
generic functions with `:before`/`:after`/`:around` methods.

**Consequences.** Per-object overriding, per-role mixins, and live method redefinition
come free; the usual "listener bookkeeping" and "did I remove the listener" class of bugs
disappears. Dispatch through generic functions must stay off the per-event hot path —
see `docs/protocol-layer.md` §6 for the opcode-table design.
