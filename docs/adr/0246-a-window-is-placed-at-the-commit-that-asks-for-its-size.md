# D246 — A window is placed at the commit that asks for its size

**What was wrong.** Opening a terminal showed a small rectangle -- the terminal at its own
default size -- for a moment, and then the terminal filled the frame. On the reported
session it reads as "a very quick flash, probably a single refresh". Measured on a headless
rattoon session with a real `kitty` as the client, it was worse than one refresh:

```
t=0.252  toplevel mapped, node 1011x663        <- kitty's own default buffer
         the compositor asks for 2560x1440 in the same cycle
t=0.322  node 2560x1440                        <- kitty's resized buffer, ~70 ms later
```

Four refreshes at 60 Hz, and the cause is the order of the xdg-shell handshake rather than
anything in the draw. A client's first commit carries no buffer: it is the client saying
"tell me my size". That commit was answered with the initial configure's `0x0` -- the
protocol's "you choose" -- so kitty picked 1011x663 and committed it, and only when the
*window mapped* did rattoon know its slot and ask for the real size. A buffer node's size is
its buffer (`node-width` on a `buffer-node`), so for those 70 ms the small buffer was drawn
at its own size inside a full-size frame. The frame's chrome was already there, so what a
person saw was the wrong terminal, not an empty slot.

**The decision.** The compositor is asked for the size *before* the initial configure is
written, and it answers by placing the window then and there:
`srv:initial-toplevel-size` (a generic in `cl-wayland-server`, default `0x0`, so a demo
server and every test are unchanged) is answered by the framework through
`cf:initial-window-size`, a compositor's policy. Rattoon's answer is not a prediction: its
`on-new-toplevel` has already run, the window is in its frame, the layout has asked the
client for the slot's content size, and `toplevel-wanted-size` is that number. So the
client's first buffer is already the size its slot will be, and nothing needs resizing.

Three things follow from placing a window before it draws, and each is a deliberate
consequence:

1. **A placed window is not a window that has gone.** The client is in its group for one
   round trip with no pixels. `prune-workspaces` and the framework's `prune-surfaces` both
   used to read "not mapped" as "gone"; they now keep a surface that has never mapped, which
   is why `cf-surface` records `surface-ever-mapped-p`. A client that destroys its toplevel
   without drawing is still cleaned up by the destroyed-surface test, and one that maps and
   unmaps is still removed from its group.
2. **Chrome waits for the pixels it frames.** A frame whose shown client has no buffer is
   not drawn, whatever the caller says (`sync-frame-decoration`). The bar, the border and
   the background appear with the client's first buffer instead of a box around nothing.
   This is why there is no empty-slot flash either; the first frame after placement is the
   bare output.
3. **The first *mapped* commit, not the first node, is where a window takes the keyboard.**
   `first-map` was "the surface has no scene node"; with the node created at the previous
   commit that question answers NIL forever, so it is `surface-ever-mapped-p` now. The
   focus, the activation configure and `shell-takes-keyboard-focus` are unchanged otherwise.

**Why the initial configure rather than a held-back window.** The alternative -- keep the
window invisible until the client commits a buffer of the size it was asked for -- removes
the small rectangle but leaves the frame's chrome to appear and wait, and needs a give-up
rule for a client that refuses or never redraws. Answering the size removes the round trip
itself: there is nothing to wait for, and no rule to get wrong.

**What this does not change.** A configure is still a request: a client that ignores the
size it is given is resized after it maps, exactly as before (D241's retry is what bounds
that argument). The initial configure is still a configure -- it carries no states and the
`ack_configure` we record is still the serial of the event we sent -- so a client that acks
and draws is doing what it always did, at a size it was told rather than one it invented.
Window rules are matched one commit earlier, which for every toolkit measured here is the
same batch of requests (an app-id or a title sent before the commit); a client that sets its
app-id *after* its first commit would have been matched at map before and is not now, which
is the one ordering this trades away.

**Consequences.** A terminal, a browser or an editor appears once, at its slot: the first
buffer a client commits is the size the compositor asked for, so the first frame it is in is
the frame it stays in. A window that never draws holds an empty slot in its group instead of
populating one -- the honest cost of configuring it correctly, and a client that exits
instead of drawing is cleaned up as before. On a layout change the *existing* windows still
resize a round trip late; that is a resize of a window already on screen and not this
decision's subject.

**Evidence.** `wayland.test.rattoon` gains `a-window-is-given-its-slot-before-it-draws` (a
toplevel with no buffer is answered its slot, is in its group, survives a prune, and has
never mapped) and `a-frame-is-not-drawn-before-its-window-draws` (no chrome and no title,
then the first buffer brings the frame and the keyboard with it); the framework's own
fixtures now say a mapped window has been on the screen, which is the fact the prunes read.
The real-client evidence is a new gate, `scripts/first-frame-gate.sh` (`make first-frame`):
a `kitty` against a headless rattoon session is seen at its buffer-less commit with the
initial configure already carrying `1280x800`, in a frame with a scene node, with the
frame's chrome hidden; the only size it is ever drawn at is `1280x800`; and after it maps it
holds the keyboard and its pixels are in the frame -- 10 checks. A one-off readback of the
frame at the placed-but-undrawn moment was bare background (8,294,215 of 8,294,400 pixels
`#000000`, the rest the cursor). Measured with `kitty 0.51.1` on 2026-12-13: before, one
frame at `1011x663`; after, `2560x1440` from the first buffer. What is still owed is the
walk that started it: open a terminal in the user's session and see whether the flash is
gone.
