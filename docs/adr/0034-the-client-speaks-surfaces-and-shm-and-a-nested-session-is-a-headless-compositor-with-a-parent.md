# D34 — The client speaks surfaces and shm, and a nested session is a headless compositor with a parent

**Status:** accepted

**Context.** Phase 3's last pieces needed two things the tree did not have: a client library that
can create and draw a surface (it could connect, bind, roundtrip and receive events, and nothing
else), and a backend that presents our output inside another compositor. Both were listed in
`docs/roadmap.md` under `cf.backend.nested`; neither needs libwayland, a display or hardware. The
live-session demo of a nested window needs its own authorization and was not part of this slice.

**Decision.**

1. **The client library implements the requests a compositor needs, one method per request, and
   nothing more**: surfaces and regions, shm pools and buffers, seat devices, and the xdg-shell
   toplevel handshake. Each method is a `check-live`, an id allocation where the XML has a
   `new_id`, and one `send-request`. A child speaks its parent's version, clamped to what the
   interface knows (`allocate-child`).
2. **A bound global gets the class its interface registered**, not a bare `proxy`: a class table
   keyed by wire interface name, filled at load time. Both directions use it — `bind` and a
   server-chosen id in an event. Without it `wl_seat.get_pointer` would return something with no
   methods, and the failure would appear one call later.
3. **`object-id-of` is a generic function, not an `etypecase`.** A `client-buffer` is not a proxy
   but attaches as one, so `ATTACH` takes the struct and the encoder asks it for its `wl_buffer`
   id. An `etypecase` in `proxy.lisp` cannot know about a class defined later in `shm.lisp`.
4. **The client owns a memfd and a read-write mapping; the compositor gets the descriptor once.**
   `wl_shm.create_pool` carries it as ancillary data and spends no octets on it (D23). The client
   keeps its own descriptor only because its mapping was made from it, and keeps the mapping for
   as long as its buffers live. Geometry is checked client-side before the wire: a buffer larger
   than its pool is a client bug, and the compositor's answer would arrive as a protocol error
   after the pixels were written.
5. **A nested session is a `headless-compositor` with two function slots**, `frame-preparer` and
   `frame-presenter`. Nothing in `cf.backend.headless` knows what a parent is: the preparer returns
   the target to draw into and the presenter is called after the scene is rendered and before the
   nested clients' frame callbacks fire. This is the backend seam `docs/framework.md` §2 asked
   for, at the size the second backend justified.
6. **The nested output is drawn straight into the parent's buffer.** The target is a pixman image
   over the `wl_shm` mapping (`make-target-over-pointer`), not a Lisp vector mirrored into one:
   there is no copy per frame, and `target-octets-copy` exists only for screenshots. Two buffers
   are used; a frame that finds both owned by the parent is **deferred**, not queued — the dirty
   flag stays set and the parent's `wl_buffer.release` re-arms the frame. The parent's
   `wl_surface.frame` callback is the frame clock: at most one frame is in flight.
7. **The parent sees an ordinary toplevel when it offers `xdg_wm_base`**: a title, an app id, an
   initial commit with no buffer to ask for a configure, `ack_configure` for every configure, and
   a `pong` for every `ping` (the pong lives in the client library: a client that ignores a ping is
   a client the parent may kill). A parent without xdg-shell gets a roleless surface, which our own
   headless compositor maps at the client's attach offset.
8. **The nested output's size is fixed at start.** A configure offering another size is
   acknowledged and its size ignored. A client may choose its own size, so this is legal, and
   resizing the inner output (scene dimensions, target, scene nodes) is a separate change; the
   nested window not following a parent-driven resize is a documented v0 limit. **Amended by
   D37 item 2**: the size now follows the parent, because a tiling parent's configure is how a
   nested session learns how much space it was given.
9. **Input crosses as reports, not as shared state**: a parent motion becomes
   `cf:inject-pointer-motion`, a button becomes `cf:inject-pointer-button`, a key becomes
   `cf:inject-key` after its evdev code is translated through our key table. Modifier masks are
   recomputed from *our* keymap by the one key path every backend uses, because the parent's masks
   belong to the parent's keymap and our clients are sent ours (D28). A key our table has no name
   for is dropped rather than guessed. The parent's keymap descriptor is read and closed — a
   client that never closes a received descriptor leaks one per keyboard.
10. **Two reactors, polled.** The parent connection and the nested compositor have separate epoll
    instances and `nested-dispatch` advances both; a merged wait is phase-4 work, and a nested
    session is a test and debugging backend. `start-nested` takes an optional `:pump` so that the
    in-process gate can run the parent's reactor while the nested backend waits, without the
    backend knowing the parent is in the same image.

**Evidence.** Gate clause 15 (`scripts/nested-gate.sh`): one image, two sockets, a real
`weston-eventdemo` inside the nested session. The parent maps our window with the title and app id
we sent and configures it activated; the parent's frame equals the nested compositor's own target at
five sample points and has content of its own; a pointer motion and a Shift+q injected into the
*parent* are printed by the client inside the *nested* session at the same coordinates with
unicode 81 and mask 0x1; the parent's keymap descriptor crossed (6978 octets); teardown removes the
parent's toplevel, empties its client list and leaks no descriptors. Eight new client tests pin the
wire: the request opcodes and argument order for surfaces, regions, seats and xdg-shell, that a
pool's descriptor really is attached and names the same file as our mapping, that pixel helpers
check bounds, and that a `ping` produces a `pong`.

**Consequences.** Nesting into a *foreign* compositor on the live session is possible now but is
not demonstrated here: it needs a window on the user's session and its own authorization. Client
cursor surfaces, buffer scale and transform, damage-driven partial updates, popups, and a merged
reactor wait are the next slices; none of them changes the seam this decision introduces. A trap
worth recording: `wl_keyboard.release` and `wl_touch.release` are opcode 0 (the interfaces have no
other request), not opcode 1 like `wl_pointer.release`.
