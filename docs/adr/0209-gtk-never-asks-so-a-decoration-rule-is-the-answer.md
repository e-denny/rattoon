# D209 — GTK never asks, so a decoration rule is the answer

**What was asked.**  A click on waybar opened pavucontrol, and the window wore two title
bars: the compositor's bar with "Volume Control" above GTK's own header bar, and dragging
by the client's own bar pulled the window out of the frame.  "Is client side decorations
on?  At the same time server side title bars?  If so there should be no CSD if titlebars
are enabled."

**What the protocol can and cannot do.**  It cannot make a toolkit drop its header bar.
`zxdg_toplevel_decoration_v1` is the *client* saying what it wants; the compositor can
answer something else, and a client that asked is required to draw what it was answered.
GTK3 3.24.52 in its client-side mode does not ask at all: it draws a header bar and never
binds the manager.  That is the whole finding, and it is one line of evidence:

```
# inside a headless rattoon with the user's configuration
interface: 'zxdg_decoration_manager_v1', version: 1, name: 6     # wayland-info

# WAYLAND_DEBUG=client pavucontrol -- every mention of decoration
{Default Queue} wl_registry#2.global(6, "zxdg_decoration_manager_v1", 1)
```

The global is announced, the client sees it, and there is no `get_toplevel_decoration`
and no `set_mode` after it.  So `:bar :auto` has nothing to consult -- `CLIENT-PREFERS-
CLIENT-SIDE-DECORATION-P` answers NIL -- and the compositor falls back to the protocol's
default, which is server-side: border and bar around a window that already draws a
header bar.  The double title bar is not two settings switched on at once; it is one
setting with no answer to agree with.

**The decision: a rule, not a new mode.**  A window's chrome is already per-window --
`DECORATION-FOR-WINDOW` merges a rule's decoration keys over the session's -- so the
answer costs a line and can be added as clients are met:

```lisp
(rule :app-id "pavucontrol" :float t :bar :never)
```

The user's file now carries it, with the reason in a comment.  `:bar :never` keeps the
frame's border and gives the client the whole content rectangle, so the window looks like
what the toolkit drew.  The alternatives were considered and not taken: `(decoration ...
:bar :never)` for the whole session loses the tab strip, which is where a stacked frame's
tabs are clicked; `(decoration ... :client-side t)` only changes the answer given to
clients that ask, so it does nothing for GTK and breaks the terminals that expect
server-side frames; and a fourth `:bar` mode -- "bar only when the frame is a tab stack"
-- is the generic version of this rule, but it invents policy the user did not ask for,
and it still cannot give a single kitty window a title bar.  A per-app rule is the
smallest thing that fixes the window in front of the person.

**Evidence.**  `--check-config` accepts `(rule :app-id "pavucontrol" :bar :never)` (the
spelling is the flattened decoration keys, not a `:decoration` plist).  Suite green.

**Not in this slice.**  A way to ask GTK to stop drawing its header bar -- there is
none in the protocol; a bar mode that depends on the frame's tab count; and a
toolkit-agnostic detection of "this client draws its own chrome but does not negotiate",
which would be a guess about pixels rather than a statement about policy.
