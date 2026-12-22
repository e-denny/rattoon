# D174 — An idle timer asks for a lock, and the flow owns what the protocol left open

**The flow lands, logind does not.**  D173 landed `ext-session-lock` and left four
questions to a policy: what asks for a lock, what a blank is, who has the keyboard
after unlocking, and what happens to input while locked.  This slice answers all four
for the compositor's own session, and starts the program that holds the lock.  It does
not talk to logind: suspend and lid handling need a D-Bus connection the tree does not
have, and adding one is a slice of its own (see the roadmap).

**The clock is a function, the timer is only its caller.**  The idle state is two
absolute delays measured from the last input -- `:TIMEOUT` asks for a lock, `:BLANK`
turns the screen black -- plus the timestamp of that input, and `idle-tick` advances
the state from a given monotonic time.  A test therefore advances minutes of idleness
by calling it with a timestamp instead of sleeping, and the reactor timer is a
one-second repeat whose only job is to call it with the clock.  Both delays are
absolute, so `:BLANK` smaller than `:TIMEOUT` means "black first, lock later", which
is the usual arrangement; a policy with neither delay never starts the timer.

**An inhibitor is a client saying "not yet".**  `idle-inhibited-p` (D167) is asked on
every tick, and a mapped surface holding an inhibitor both keeps the session awake and
wakes a blanked screen: the clock restarts from the moment the last inhibitor went
away, rather than from whenever somebody last touched the mouse.  A locked session is
not idle either -- the lock client owns the screen and its own idea of when to dim --
so the clock is recorded but nothing transitions until the unlock, which restarts the
period.  That is deliberate: a lock that lasts an hour must not blank, or ask for a
second lock, the moment it ends.

**A blank is a frame with no items in it, not a removed scene.**  The screen is
painted the blank's own opaque colour (black by default) and the pointer is hidden;
every surface keeps its node, its buffer and its place.  The frame's item list is
empty, so the damage diff removes everything once and paints the blank over it, and a
frame that follows while still blank draws nothing but still walks the items -- a
client's buffer comes back and its callback fires, so nothing stalls because the
screen is off.  Waking is one full frame and no re-layout.  Turning the output off at
the DPMS level and back on is the backend's business and no backend offers it yet, so
a "blank" here means black pixels, not a dark monitor.

**The timeout asks a hook; the compositor names the program.**  A lock under
ext-session-lock is a client's, so the framework cannot hold the session itself: the
timeout calls `request-session-lock`, whose default says in the log that no lock client
is configured.  rattoon's `(idle :lock-command (...))` is that program; the flow starts
it through `/usr/bin/env` with this session's `WAYLAND_DISPLAY` and `XDG_RUNTIME_DIR`
and the rest of the environment untouched, because a lock client started with the
parent's socket would lock another compositor or none.  One attempt is made per idle
period (a manual `(lock)` binding is the same attempt), so a client that is slow to
connect is not started twice, and input forgets the attempt so a later period may try
again.  A client that exits while the session is locked leaves it locked -- D173's
rule -- and is logged at error level; one that exits after unlocking is logged as
having done its job; one that never locked is a warning.

**Unlocking gives the keyboard back to the window that had it.**  D173 left the
question open on purpose.  The answer here is the window that held the keyboard when
the lock was accepted, if it is still mapped and may take focus; a window that closed
while locked leaves the keyboard unowned, which is what a closed window gets at any
other time.  The lock surface's pointer ownership ends with the unlock and
`update-pointer` re-points the seat at whatever is under the cursor.

**While the session is locked, input is the lock client's and nobody else's.**  The
compositor's key path short-circuits before the switcher, a grab and the keybinding
table: an Alt+Escape that quit the compositor behind a lock would be an unlocked
session.  A pointer press is delivered to the lock surface -- which is what
`update-pointer` focuses while locked, because a hit test would otherwise name a window
the lock is hiding -- and the compositor's own press policy is not consulted.  The
pointer is hidden for the lock's duration, using a reason list so that a blank and a
lock can overlap and the pointer comes back only when the last reason ends.  A drag in
flight is cancelled when the lock is accepted.

**Where it attaches.**  `cl-compositor-framework/src/idle.lisp` is the clock, the
blank and the request hook; `session-lock.lisp` gains the focus save and restore, the
cursor hiding and the input-ready pointer focus; `render-frame` and
`scene-render-items` learn what a blank frame is; the key, button and motion injection
paths record activity and route a locked session.  rattoon's `src/lock.lisp` is the
launcher and supervision, `(idle ...)` is a configuration section, `(lock)` is a
command a key may be bound to, and `scripts/lock-demo.sh` is the consumer that drives
the flow end to end -- a demonstration client that authenticates nobody and unlocks on
a key or a timer, not a product lock screen.

**Landed.**  Twelve new framework tests -- eight for the clock and the blank (the
timeout, one attempt per period, input restarting the clock, no delays, an inhibitor, a
locked session, waking, and a blank frame's pixels and buffer release) and four for what
the flow adds to the lock (the pointer hidden, keys and clicks belonging to the lock
client, a window that closed while locked, and the keyboard going back) -- plus five
configuration tests and six rattoon tests.  The full suite is 34 suites and 1072 tests,
all passing.
