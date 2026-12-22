# D176 — A sleep waits for the locked frame, and the hold is a descriptor

**The gap D175 named, closed with the mechanism logind provides.**  D175 said plainly that
there was no delay inhibitor: the lock request was made before the machine went down and the
resume repainted, so the session was locked on the way back, but a fast suspend could reach
the kernel first.  logind's answer is the *delay inhibitor*: a client calls
`Inhibit("sleep", who, why, "delay")` and logind replies with a Unix descriptor.  While that
descriptor is open logind considers the sleep delayed; closing it is what lets the machine
go.  That is exactly the shape this compositor needs -- the hold has to exist before the
sleep signal arrives, and the release belongs to the moment the locked frame is on screen.

**Descriptor passing is the new wire work, and it is a handshake step.**  A D-Bus call can
carry a descriptor only if the connection negotiated it *before* `BEGIN`, so
`authenticate` gained `:UNIX-FD`: after `OK` it sends `NEGOTIATE_UNIX_FD` and records whether
the answer was `AGREE_UNIX_FD`.  A connection that did not negotiate refuses to send a
descriptor and refuses to receive one; the argument type is `"h"`, whose body value is an
index into the descriptors that travel as `SCM_RIGHTS` ancillary data.  Sending means the
descriptors ride the *first* write of the message's octets, so a short write stays correct;
receiving means every read is a `recvmsg` and the descriptors are collected, then attached
to the message whose signature names them when it is framed.  Attaching at framing time,
rather than at read time, is not an optimisation: one read can carry the octets of several
messages, and during the handshake the negotiation's own answer is read through the same
path.  Received descriptors are `MSG_CMSG_CLOEXEC`, a message that names more descriptors
than arrived kills the connection rather than guessing, and closing a connection closes
descriptors it has not handed to a caller.

**The hold belongs to the monitor, and the compositor decides when it may go.**  The
descriptor is taken when the monitor opens, because a delay inhibitor has to exist before the
sleep starts -- arranging one on the signal is too late.  It is held for the whole of a quiet
session, which is what `systemd-inhibit --list` shows, and it is *not* closed by a lock taken
for its own sake: only a sleep that is waiting is released.  `prepare-for-sleep` therefore
gained a return contract: true means the compositor is arranging a lock and will call
`release-sleep-inhibitor` when the locked frame is presented, and NIL means nothing more is
coming -- the session is already locked, or there is no lock program, or it would not start --
so the sleep must not wait.  rattoon's method starts the client through `lock-now` (the idle
timeout's own path), answers true when it started or when a client is already starting, and
NIL when the session is already locked or cannot lock.  The release is the lock protocol's
own moment: rattoon's `session-lock-requested` after-method closes the descriptor, because
that is the one hook that knows the locked frame is on screen.  Waking takes a new descriptor
for the next sleep.

**The hold is bounded, because an unbounded one is worse than the race it fixes.**  A lock
client that hangs, or a compositor whose policy claimed a frame that never comes, would
otherwise keep the machine awake.  `poll-logind-monitor` releases a sleep that has waited
longer than `*sleep-inhibitor-grace-seconds*` -- four seconds, deliberately below logind's
default `InhibitDelayMaxSec` of five -- and says so as a warning.  A compositor that has not
painted by then has a lock client that is not going to, and a machine that sleeps unlocked is
the state D175 already accepted; a machine that will not sleep at all is new and worse.
Closing the monitor closes whatever hold it has, so a compositor that stops does not keep the
machine awake.  A bus that refuses descriptor passing leaves the monitor with no hold: the
sleep then behaves exactly as it did before this decision, and nothing else changes.

**Landed.**  `cf.dbus` has `connection-unix-fd-p`, `reader-fd`, `message-fds`, descriptor
sending and receiving, and the negotiation; `cf.backend.headless`'s `logind.lisp` has
`take-sleep-inhibitor`, `close-sleep-inhibitor`, `release-sleep-inhibitor`, the two monitor
slots and the grace parameter; rattoon has the return contract and `release-sleep-hold`, and
`session-lock-requested` releases through it.  Seventeen tests are new: seven for the wire (a
descriptor round-tripping through an encoded message, an index with no descriptors, an
agreed negotiation, a refused one, sending without negotiation, a real descriptor arriving
with its reply across a socket pair, and a message naming more descriptors than arrived),
seven for the monitor (the hold at open, a sleep with a frame coming, the locked frame
releasing it, a sleep with nothing coming, the grace expiring, waking taking a new one, and
closing letting go), and three for rattoon (a sleep is held only when a lock is coming, a
locked frame releases a waiting sleep, and a lock taken for its own sake leaves the hold
alone).  The full suite is **36 suites and 1116 tests**, all passing; `check-loads.sh` and
`purity-check.sh` stay green.

**Evidence, live against the real bus.**  A headless rattoon with the demo lock client logged
`logind: a sleep will wait for the session to be locked`, and `busctl`'s `ListInhibitors`
showed the row `"sleep" "rattoon" "the session is locked before the machine sleeps" "delay"
1000 …` beside NetworkManager's and UPower's.  `loginctl lock-session 3` locked the session
(`session locked by client 1`, pixel `srgba(32,48,64,1)` at (20,20)) and the inhibitor was
still listed while locked, with no `the sleep is no longer held` line: a lock taken for its
own sake does not disarm the hold.  After the client unlocked, SIGTERM exited 0 and
`ListInhibitors` no longer contained `rattoon`, so the descriptor went with the monitor.

**What is still not proven.**  A real suspend was not performed -- that would suspend the
machine running the test -- so the `PrepareForSleep` half of the path is covered by the
scripted bus and by the live `Inhibit` call, not by a real sleep.  The grace is four seconds
because logind's default delay is five; a system with a different `InhibitDelayMaxSec` would
want the parameter changed.  The lid is still not read directly, and the demo lock client
still authenticates nobody.
