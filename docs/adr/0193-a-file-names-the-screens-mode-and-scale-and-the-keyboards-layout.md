# D193 — A file names the screen's mode and scale, and the keyboard's layout

**What a person asked for.**  Two session-wide facts a file could not say: which mode a
connector is programmed at and how many device pixels a layout coordinate is, and which
XKB layout, variant, model, options and repeat settings the keyboard has.

**The output.**  An `(output ...)` block may now carry `:mode` and `:scale` before its
tree: `(output "eDP-1" :mode "1920x1080" :scale 2 (region main ...))`.  `:mode` is the
output's size in **layout** coordinates and `:scale` how many device pixels each is, so
the card is asked for a mode of that size times the scale -- `1920x1080` at scale 2 is a
4K panel's own 3840x2160 mode laid out as 1920 by 1080.  A string `"WxH"` and a list
`(W H)` are both accepted.  A block with settings and no sections is allowed, so a file
can pin one panel's mode without describing a tree for it; the one-tree and per-output
rules still hold, and a settings-only block may sit beside a file's one tree.  Applying a
mode reprograms the connector through the VT backend (`set-vt-output-mode` matches a mode
by exact size, gives the screen back and programs it again, keeping the descriptor), then
resizes the framework output and the model; a headless or nested output is simply resized.
A mode the monitor does not offer is logged and the screen keeps what it had.  The scale
goes to `cf:set-output-scale`, which rebuilds a framework-owned target at the new device
size and leaves a backend-prepared one to the backend.

**The keyboard.**  A `(keyboard ...)` section names `:rules :model :layout :variant
:options` and the seat's `:repeat-rate`/`:repeat-delay`.  `:options` may be a string or a
list of strings, which is joined with commas.  The framework gained `install-keymap`: the
compositor now holds the keymap its seat and its input path share, so a key is named and a
client is handed the same map -- one setting instead of two that can disagree.  A key the
device reports is sent to clients with its evdev code (`handle-key` and `inject-key` take
`:code`), so a layout with a keysym on several keys still sends the key that was pressed;
an injected key without a code falls back to a name lookup in the session's keymap.  A
layout the library refuses is logged and leaves the working keymap installed.

**Not in this commit.**  Pointer acceleration, natural scrolling and follow-mouse focus;
gaps and client-side-decoration settings; the scrolling layout's extent presets; cursor
size and theme; and bindings on a scroll gesture.  Each is its own group in the plan.

**Evidence.**  Five new configuration tests (an output's mode and scale from a string and
a list, a settings-only block, refusals for a bad size, scale and unknown key; a keyboard
section kept and its options joined, refusals, and only one section) and four rattoon
tests (a mode resizes the screen and its regions, a scale doubles the target while the
layout size stays, a keyboard section installs the layout and the seat's text matches,
and a layout that does not compile leaves the working keymap).  Suite: 41 suites / 1265
tests green; loads and purity green.
