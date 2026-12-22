# D173 — A session lock is a client's claim, and the compositor's frame

**The protocol slice lands, the flow does not.**  `ext-session-lock` v1 is the last
protocol in the order the user chose, and its state machine is small: a manager that
makes a lock, a lock that is answered with `locked` or `finished`, and a lock surface
per output with a configure/ack handshake.  What the *session* does about being locked
-- an idle timer that asks for one, blanking after a delay, logind's sleep and lid,
who holds the keyboard after unlocking -- is a consumer with state of its own, and it
needs its own approval the way every state-changing policy has.  So this slice
implements what the protocol says and leaves a hook where the flow will attach.

**The locked event's precondition is the hook's job, not a timer's.**  The XML is
explicit: `locked` must not be sent until a frame that leaves none of the unlocked
session visible has been presented on every output.  That makes the compositor's
decision and the frame it draws one act, so `session-lock-requested (compositor lock)`
returns true only after it has drawn and presented that frame; the server sends
`locked` the moment it does.  A compositor that cannot make that promise answers NIL
and the server sends `finished`, which is the protocol's own refusal.  The default
method refuses, because a transport with no outputs cannot promise a locked screen;
the framework accepts, hides every surface that is not a lock surface, clears the
output to opaque black, and presents one frame inside the call.

**One lock at a time, and a dead lock client does not unlock.**  The display remembers
the lock in force, so a second client's `lock` request is answered `finished`; the
protocol allows the refusal and it keeps two clients from each believing they own the
screen.  The harder rule is the one about death: the protocol says a client that dies
while its lock is in force must not unlock the session, and that a permanent lock is
acceptable.  `destroy-session-lock` therefore keeps the display's lock slot when the
lock was locked, even though its resource is gone, and every later request is refused.
A compositor that wants a recovery path -- restarting a lock client, a magic key --
adds it deliberately; this one does not get one by accident.

**The lock surface's size is exact, and so is the buffer.**  Unlike xdg-shell and the
layer shell there is no "0 means you choose": a lock surface covers an output, so
`session-lock-surface-size` answers the output's layout rectangle and the configure
names it.  That makes the protocol's three commit errors checkable rather than
advisory: a commit before the first ack has no size to be measured against
(`commit_before_first_ack`), a null buffer is refused at any time (`null_buffer`), and
the buffer that becomes current must be the acked size through the surface's buffer
scale (`dimensions_mismatch`).  The ack itself is the layer shell's rule -- consume
the serial and every older one -- so a client cannot pretend to have answered the
newest configure by acking the oldest.

**Placement is above everything and outside the window stack.**  The framework draws
a lock surface through a node in the scene's overlay, at the output's origin, which is
the one place that is above every window without being part of the stack: a lock
surface is not focusable by Alt+Tab and not arranged by the layer shell.  What is
hidden is hidden by visibility, not by removal, so the window stack keeps its order
and unlocking is a restoration rather than a reconstruction; a window that maps while
locked is given a node and immediately made invisible, and the frame paints the locked
background wherever nothing visible covers it.  The keyboard is cleared when the lock
is accepted and given to the lock surface when it maps, through the same
`shell-takes-keyboard-focus` question every other role answers; no window and no layer
surface takes it while the session is locked.

**Unlocking restores the session and nothing more.**  `unlock_and_destroy` asks the
framework to show the windows again and take the lock surfaces' pictures out of the
scene, and it clears the keyboard rather than choosing a new owner: restoring the
window that had it before the lock is a flow decision, and getting it wrong silently
is worse than leaving the keyboard unowned for one policy step.

**A display can reach its compositor.**  Every protocol hook before this one had a
surface or an output to dispatch on; a lock has neither, so `display-compositor` is
the compositor's own slot on the display, filled in by `make-headless-compositor`.
That is the class-based policy seam the rest of the framework uses -- no hook table --
with one link so a request that names no object can still find its policy.

**Landed.**  `cl-wayland-protocols` generates `ext-session-lock-v1`.  The server's
`session-lock.lisp` holds the manager, the lock, the lock surface and the five hooks
(`session-lock-requested`, `session-lock-surface-size`, `-committed`, `-closed`,
`-unlocked`); `objects.lisp` holds the classes, the display's lock slot and its
compositor link; `events.lisp` sends `locked`, `finished` and `configure`.
`cl-compositor-framework/src/session-lock.lisp` is the policy: hide and restore,
overlay placement, the keyboard rule, and the size answer; the headless compositor
advertises the global.  `cl-wayland-client/src/session-lock.lisp` has the request
methods.  Twenty-two tests cover the advertisement, an accepted and a refused lock, a
second client refused, the configure's exact size, all four protocol errors, the ack
rules, a destroyed lock surface, the framework's hiding, drawing, focus and
restoration, and a lock client that dies while the session is locked.  The full suite
is 33 suites and 1048 tests, all passing.

**What this slice does not claim.**  There is no idle-triggered lock, no blanking
delay, no logind integration and no unlock restore; the framework's locked background
is opaque black and the cursor still draws, and a real lock client (swaylock,
gtklock) was not driven live -- the evidence is the framework tests through real
connections and the raw-wire tests, not a third-party client.  One output is rendered,
so one lock surface covers it.
