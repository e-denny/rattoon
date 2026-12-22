# D29 — `wl_region` is a rectangle set, and `wl_compositor` is offered at version 3

**Status:** accepted

**Context.** Every `window.c`-based client in weston's demo set binds `wl_compositor` at
version 3 unconditionally and calls `create_region` before it maps a window. Advertising v1
(the honest minimum) kept every pointer-using client off the compositor entirely.

**Decision.**

1. **`wl_region` is a real object**: a list of `(x y width height)`, `add` is union,
   `subtract` is difference and produces up to four pieces per existing rectangle. It is not
   canonicalised — the protocol defines the *area*, and a minimal decomposition is not needed
   to be correct.
2. **Regions are snapshotted when they are set.** `set_opaque_region`/`set_input_region` copy
   the rectangle list immediately; `commit` publishes the copy. A client may destroy the region
   object the moment it has set it, and the surface must keep the area. *(Corrected by D31.5:
   this decision as first written copied at commit, which read a destroyed region as empty.)*
3. **`wl_compositor` is offered at version 3.** v2 adds `set_buffer_transform`, v3 adds
   `set_buffer_scale` (and `damage_buffer` is v4, which we do not offer). Both requests are
   validated, stored and *not* applied: the headless output advertises transform 0 and scale 1,
   so a client that respects the output loses nothing, and the renderer's transform/scale work
   in 2b starts from state that already exists.
4. Regions are stored and not yet *acted on*: there is no hit-testing (no scene graph) and the
   renderer composites without an opaque optimisation. That is 2b, and the set arithmetic is
   tested now so that 2b has something correct to consume.

**Consequences.** The version is a promise, and the promise is "we accept and remember". A
client that sets scale 2 gets a window drawn at half the size it asked for; that is written
down in `docs/framework.md` §5 and is the first thing 2b fixes.
