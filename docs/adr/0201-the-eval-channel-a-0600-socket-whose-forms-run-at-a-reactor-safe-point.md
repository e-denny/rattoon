# D201 — The eval channel: a 0600 socket whose forms run at a reactor safe point

**What a person asked for.**  The phase-6 control channel: an opt-in SLYNK server, a 0600
eval socket with a peer check, safe-point execution under a deadline, errors as values
rather than a debugger, a read-only flag, and peer/form logging.  It is the item gate
clause 8 waits on -- "forms over the eval channel agree with what is on screen".

**The socket.**  `rattoon --eval-socket [PATH]` opens it; with no path it is
`$RATTOON_SOCKET` or `rattoon-eval.sock` beside the Wayland socket, because that is the
per-user runtime directory with the same lifetime and permissions.  The file is created with
mode 0600, and each accepted peer's uid is read with `SO_PEERCRED` and compared with this
process's: a peer of another uid is logged and closed before it becomes a connection object.
A stale socket left by a session that crashed is replaced -- connecting is the test, so a
path nobody listens on answers `ECONNREFUSED` and is removed -- while one somebody is
listening on is refused rather than silently taken over.

**Why the read handler does not evaluate.**  The reactor already had the queue the design
needed (`POST`, run at the top of a cycle).  So a connection's readable callback only reads
and queues; each form is evaluated from a posted command, where no protocol handler is on
the stack (D9).  That is the whole safe-point story, and it is why a client that writes six
forms in one read cannot interleave them with a frame.  Reads are non-blocking, and output is
buffered with the connection's epoll interest moving between `:READ` and `:READ-WRITE`, so a
client that stops reading cannot make the compositor grow a buffer without bound.

**Wire and answers.**  Forms in; every value `PRIN1`ed on one line, several forms answered in
order; a condition printed as `;;; error: <condition>` so a shell script sees one without a
parser.  The reader delimits, so multi-line forms work and a form split across two reads
waits for the rest: the connection keeps an octet buffer and a text buffer, and an unfinished
UTF-8 sequence at the end of a read is kept rather than guessed at.

**A bug this slice found.**  The first version cleared the text buffer after `(coerce buffer
'string)` -- and SBCL's `COERCE` answers the argument itself when it is already a character
vector, so the fill pointer that was cleared was the text's own and every form read as empty.
The code now copies into a fresh string and says why.  It is exactly the kind of thing a
smoke test with a real socket catches and a function-level test does not.

**The deadline.**  `--eval-deadline` (default 5 s) wraps the evaluation in `SB-EXT:WITH-TIMEOUT`.
Interrupting Lisp is blunt: the form is aborted at the next interruption point and whatever it
had already changed stands.  The docs say so; the test runs `(loop)`, sees the error line, and
then asks for `(+ 2 2)`.

**The read-only flag.**  `--eval-read-only` refuses a form whose head names a registered
command or is a definition/assignment head (`setf`, `defun`, `load`, ...).  It is a guard
against a script that meant to query -- the docs already promised no sandbox -- and the test
checks both halves: `(rattoon:close-window)` is refused, `(length (rattoon:workspaces))` is
answered.

**SLYNK.**  `rattoon --slynk [PORT]` loads `slynk` on demand and starts it on 127.0.0.1
(4005 by default).  It is not a dependency: a session that does not ask never pays for it, and
one that asks on a machine without the system logs what to install and keeps running.  The
two contracts stay distinct -- a person's REPL has the debugger; the eval channel never does.

**The docs.**  §2.2 named `(rattoon:focus :direction :down)`, `(rattoon:dispatch :spawn
"kitty")` and an `enqueue` function that never existed, promised a token file that was never
built, and described a `(control :eval-socket t)` section and a watchdog that do not exist.
It now shows the real names and the real flags, states the auth and the read-only caveat as
implemented, and §2.1's SLYNK example uses the real query names.

**Evidence.**  Nine tests in a new suite (`tests/unit/eval-channel.lisp`): a form and its
value, the socket's mode, several forms in one write, a form split across writes, an error as
a value with the channel still up, the deadline and the session surviving it, the read-only
refusal beside an answered query, no channel without the flag and no socket left behind, a
live socket refused and a stale one replaced.  Suite: 43 suites / 1334 tests green; loads and
purity green.

**Not in this slice.**  A token file for a shared runtime directory (the docs no longer
promise one), rate limiting or a peer connection cap, and a line-oriented protocol for
non-Lisp clients -- each has to be asked for.
