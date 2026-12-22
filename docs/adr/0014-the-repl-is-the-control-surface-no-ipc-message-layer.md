# D14 — The REPL is the control surface; no IPC message layer

**Status:** accepted (user requirement)

**Context.** Compositors grow message layers (`swaymsg`, `riverctl`, Umbriel's JSON socket)
because a C or Rust process's state is not addressable from outside. The layer then
accumulates: a command registry, a wire format, request/reply framing, an event stream,
subscriptions, schema versioning, a client library, and conformance tests for all of it. In
Common Lisp the running image is addressable, and a form is the message.

**Decision.** No command registry and no IPC protocol.

- The control surface is package `rattoon`: exported command and query **functions** with
  lambda lists and docstrings (`focus`, `workspaces`, `dispatch`, `reload-config`, …).
- Humans attach SLY/SLIME and evaluate anything, between dispatches (D9).
- Non-image processes (scripts, bars, test harnesses) use a local **eval channel**: a 0600
  Unix socket that reads s-expressions and returns printed values, executes at safe points
  under a deadline, and never enters the debugger.
- Events are closures: `(rattoon:subscribe (lambda (event) …))` in the image; a client that
  wants a stream sends that one form with its own stream captured. No event bus, no schema.
- Panels, notifiers and lockers stay separate Wayland clients using protocols
  (`wlr-layer-shell`, `wlr-foreign-toplevel`, `ext-session-lock`), not IPC.

**Prior art.** StumpWM has shipped this shape for X11 since 2003: the WM is a Lisp image,
`C-t :` evaluates a typed form in it on the spot, its rc file is Lisp loaded at startup, and
`defcommand` gives named commands typed interactive prompts for the keybindings, the command
prompt and completion (`docs/prior-art.md`). Its cost shows up the same way: a live REPL there
means a Swank server started from the rc and a client connected to it, which is exactly the
port-plus-client this decision removes. What it also shows is that the debugger being one
keystroke away is a *feature* in a window manager and a hazard in a compositor — a stuck
StumpWM costs a keypress, a stuck compositor costs every client's next frame (D9).

**Consequences.** A subsystem disappears from v1 — estimated 2-3 focused weeks of build plus
permanent schema maintenance, a client library and a conformance suite. The control surface
is tested by ordinary function tests. Stability is promised by a package and docstrings,
which is a weaker promise than a versioned protocol and much cheaper to keep. Scripts need
no client library: `socat` plus a form. Costs: evaluating a form is shell-equivalent power,
so the channel is opt-in, `0600`, peer-credential checked, deadline-bounded and logged; a
third-party tool that insists on a specific protocol (`waybar`'s sway mode, say) gets a small
out-of-tree adapter if and when someone needs it, not a protocol in the core.
