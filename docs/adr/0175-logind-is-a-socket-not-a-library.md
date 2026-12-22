# D175 — logind is a socket, not a library

**The other half of the session item, spoken rather than linked.**  D174 landed the
session lock flow and said plainly that logind was missing: a suspend and a session lock
request arrive as D-Bus signals, and the tree had no D-Bus client.  D63 had refused one
for the same reason it refused a udev one, and left the resume to a pair of clocks.  That
refusal was about scope, not about the protocol being unwise; this slice takes the
protocol on.  Point 6 of D63 -- "No D-Bus, no lid handling" -- is therefore superseded for
sleep and for a session lock request; the resume arithmetic D63 introduced stays, and is
still why a wake repaints.  The alternative dependencies were libdbus (not installed here), libsystemd's
sd-bus (present, and the interface logind is designed for), and a foreign library is the
wrong first answer for a stack whose whole claim is that it speaks its own wires.  So
`cl-compositor-framework/src/dbus.lisp` is a D-Bus client: authenticate on a Unix socket,
send a method call, read the reply, and listen for signals.

**The wire is small, and three rules are the whole difficulty.**  A message is a header
of (code, variant) fields, 8-byte padding, and a body.  First, every header field begins
on an 8-byte boundary *of the message*; a field aligned against its own little buffer
produces a header that looks right and is rejected.  Second, the declared body length is
the marshalled length with **no trailing padding**, so a message whose body ends off an
8-byte boundary is legal and ends there; `busctl`'s AddMatch for `PrepareForSleep` is 262
octets, not 264.  dbus-broker answers the padded form by closing the connection with
"invalid body", which is how the rule was found.  Third, replies are matched by serial:
the broker pushes `NameAcquired` as an ordinary signal as soon as `Hello` returns, so the
next message on the socket is not the reply.  The handshake is `EXTERNAL` with the peer's
uid hex-encoded twice (the hex of the decimal digits), and the bus checks it against the
socket's credentials rather than trusting it.

**Only the part a subscriber needs is implemented, and the rest is an error.**  The
client speaks little-endian, the four message types, and the argument types logind uses:
string, object path, signature, uint32 and boolean.  Everything else raises a condition
naming the type instead of guessing, because a silently wrong encoding is discovered at
the bus, as a disconnect, with no clue which field was wrong.  A failed write becomes a
connection error rather than an I/O detail: every caller's answer is the same, which is
that the connection is finished.

**The monitor is best-effort on purpose.**  A container has no system bus, a seatd
session has no logind session, and a headless test has neither.  `open-logind-monitor`
returns NIL after one info line in each of those cases, so a compositor with no sleep
signals is a compositor with less policy rather than one that cannot start.  The session
is identified by `XDG_SESSION_ID` first and `GetSessionByPID` second: logind puts the id
in the session environment, and the pid lookup only answers when the kernel's session
scope holds the process, which a compositor launched from a terminal scope is not.  That
order is not a preference; the pid lookup failed on this machine while the environment
named the session correctly.

**Each signal is a hook, and rattoon's policy is the same lock path as everything else.**
`PrepareForSleep(true)` asks to lock before the machine goes down, `Session.Lock` asks to
lock now, and `Session.Unlock` is noted and left to the lock client, because D173 makes
the lock a client's and killing the client to obey the signal would turn a session
manager's request into a way past the lock screen.  rattoon answers sleep and Lock with
`lock-now`, which is the idle timeout's and the `(lock)` binding's own path, so there is
one launcher and one supervision.  Waking logs whether the session came back locked and
starts nothing.  The monitor is opened by `main`, polled once per cycle in `advance`, and
closed by `stop`; `start` does not touch the bus, which is what keeps every unit test
hermetic.

**What is deliberately absent.**  There is no delay inhibitor, so the machine is not held
until the lock client has painted: the request is made before the sleep and the resume
repaints, which is why the session is locked when it comes back, but a very fast suspend
can reach the kernel first.  The lid is not read either; logind reports a lid-close policy
as a sleep or a session lock, and a compositor that invented its own lid handling would
disagree with the session manager.  A product lock client with PAM is still nobody's
decision here (D174's demo authenticates nothing).

**Landed.**  `cf.dbus` is the protocol and `cf.backend.headless`'s `logind.lisp` is the
subscription and the hooks; rattoon's `src/logind.lisp` is the policy, with
`start-logind-monitor`, `poll-logind-monitor` and `stop-logind-monitor`.  Twenty-seven tests
are new: thirteen for the wire and a connection scripted over a socket pair (the decoder
against messages captured from `busctl`, the encoder's framing and body length, serial
matching across an intervening signal, an error reply's name and text, a refused handshake,
a hung-up socket, and address parsing), ten for the monitor (the session from the
environment, the address the connector is asked for, an error reply from logind, an
unreachable bus, the three signals, an unrelated signal, a closed connection disabling the
monitor once, and an idempotent close), and four for rattoon's policy (sleep locks, waking
does not, a logind lock uses the idle path, an unlock signal leaves the client alone, and a
session with no monitor still runs).  The full suite is **36 suites and 1099 tests**, all
passing, and `check-loads.sh` and `purity-check.sh` stay green.  The connector seam exists
because the test suite did not catch the one bug this slice shipped and fixed within the
same session: the keyword default that names the system bus was dropped when the
`:CONNECTION` seam was added, so every unit test passed while a real run asked for address
NIL and disabled the monitor.  A live re-run at the commit found it.

**Evidence, live and end to end.**  A headless rattoon with
`(idle :timeout 600 :blank 900 :lock-command ("scripts/lock-demo.sh" "--unlock-after" "6"
"--colour" "203040"))` logged `logind: watching /org/freedesktop/login1/session/_33 for
sleep and lock signals`; `loginctl lock-session 3` produced `logind: the session has been
asked to lock`, `lock: started …`, and `session locked by client 1`; a screenshot taken
while locked read `srgba(32,48,64,1)` at (20,20), the demo's colour; the demo then
unlocked, the log read `session unlocked` and `lock: the lock client exited (0) after
unlocking`, and SIGTERM exited 0.  Before the tests were written, the same client
received a real `Session.Lock` signal from logind and answered a real `ListSessions` over
the system bus, so the wire was proven against the service, not only against a capture.
