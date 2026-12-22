# D27 — One seat per compositor, explicit focus, and synthetic input as the backend seam

**Status:** accepted

**Context.** Phase 3b has to deliver `wl_seat`, `wl_pointer` and `wl_keyboard` with no input
device, no libinput and no cursor — and prove it with a real client.

**Decision.**

1. **The seat is not a resource.** `seat` is a per-compositor object holding capabilities, one
   keymap, the keyboard and pointer focus, the pointer position, the logically-down keys and
   the modifier state. Each client that binds the global gets a `seat-resource` beneath it,
   which is only a factory for that client's `pointer`/`keyboard`/`touch` objects. Focus and
   modifier state outlive any client, so they cannot live on one.
2. **Version 4.** v5 adds `wl_pointer.frame` and `wl_seat.release`, v6 `axis_source` and
   wheel tilt, v7+ high-resolution scroll, v10 the `repeated` key state. v4 is the newest
   version whose every request and event this slice implements, so `wl_seat.release` is
   correctly answered `invalid_method` rather than silently accepted.
3. **Focus is one call.** `set-keyboard-focus` sends `leave` to the keyboards that had focus,
   `enter` + `modifiers` (and the array of held keys) to the client that gained it, and calls
   the `seat-focus-changed` hook that a compositor uses to send `xdg_toplevel.configure` with
   `activated`. Enter/leave and activation cannot drift apart, because they hang off the same
   call.
4. **Synthetic input is the seam a backend uses**: `send-key-event`, `send-pointer-motion`,
   `-button`, `-axis`. The headless backend exposes `inject-*` wrappers that look up the key in
   the table and update the modifier mask, so what a test injects is exactly what a device
   would have reported. A real backend replaces the caller, not the seat.
5. **The compositor flushes every cycle.** `run-once` ends with `flush-all`, as
   libwayland-server's loop does. Without it, events produced outside a client's readable
   event — input injection, timers, idles — sat in the buffer until something unrelated
   flushed; `weston-eventdemo` sat idle and never saw the motion events at all.
6. **Focus follows the map, once.** The headless compositor focuses a toplevel when it maps
   (tinywl's policy) and not on every commit: `focus-surface` re-places the pointer, so calling
   it per commit teleported the cursor back to (0,0) and sprayed enter/leave at the client.

**Consequences.**

- The seat gate proves the chain with a real client: `weston-eventdemo` prints the coordinates,
  button codes and *unicode code points* it received, and a libxkbcommon probe parses the
  keymap we sent.
- Grabs, cursor rendering, touch, and a real keymap from libxkbcommon stay open; the seat's
  shape does not change when they arrive.
