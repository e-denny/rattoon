# D28 — Keymaps are generated as text, and parsed by the peer

**Status:** accepted (phase 4 revisits the generator, not the contract)

**Context.** A `wl_keyboard.keymap` event carries an XKB keymap the *client* compiles with its
own libxkbcommon. Something has to produce one, and phase 3 has no input devices.

**Decision.** `cf.input` generates a self-contained XKB keymap from a table of keys: the evdev
code (what `wl_keyboard.key` carries), the XKB keycode (computed as evdev + 8, never stored, so
the classic off-by-eight bug cannot be typed in), two keysyms, the modifier the key sets, and
the keysym name. No `include` of rules or data files, so a client needs nothing from
`/usr/share/X11/xkb`. The compositor's modifier state comes from the same table, so what the
client computes and what `wl_keyboard.modifiers` says agree by construction.

**Evidence.** `tests/c-client/xkb-keymap-probe.c` compiles the keymap we actually sent (dumped
by the gate from the seat) with `XKB_CONTEXT_NO_DEFAULT_INCLUDES`, checks keycode 1 is Escape,
16 is q/Q, 42 is Shift_L, and runs a state test — Shift held, q pressed, keysym `Q` — which is
the part a keymap that merely parses can still get wrong. The gate also requires the real
client to print `key key: 16, unicode: 81, ... modifiers: 0x1`.

**Consequences.** libxkbcommon stays out of the shipped image until phase 4, where real layouts
and device keymaps from libinput need it. Everything else already speaks keycodes and masks, so
that change stays inside `cf.input`.
