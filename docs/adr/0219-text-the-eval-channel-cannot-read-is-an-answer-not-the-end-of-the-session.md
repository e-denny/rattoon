# D219 — Text the eval channel cannot read is an answer, not the end of the session

**What was wrong.**  The control surface (D200, D201) reported a condition from a form as
a value: `;;; error: ...`, one line, the session untouched.  That held for a form that
*evaluated* badly and for one that ran past its deadline.  It did not hold for a form that
could not be *read*: `(list no-such-package:thing)` -- what a typo in a bar's script looks
like -- closed the compositor instead of answering.

`EXTRACT-FORMS` answers the leftover text with `NIL` when the reader refuses what arrived
(it drops the rest of the buffer, because half a sentence is not worth reading).
`DRAIN-FORMS` copied that leftover back into the connection's buffer with
`(loop for character across leftover ...)`, and `ACROSS` on NIL is a type error -- "The
value NIL is not of type VECTOR when binding #:V0" -- signalled *before* the `(when
condition ...)` that would have written the reader's complaint.  The error then left the
drain, the posted command, and the reactor cycle, and reached the top of the session.

Found while probing a rendering question through a session's eval socket: three forms that
named `cf.scene:node-size` -- a symbol that package does not have -- killed three throwaway
sessions with the message above, and the backtrace of the third named `DRAIN-FORMS` as the
frame that signalled.

**The fix.**  `EXTRACT-FORMS` now answers the empty string instead of `NIL` when the
reader refuses, so its three answers have one type each: a list of forms, a string of
leftover text, and a condition or NIL.  `DRAIN-FORMS` guards the copy as well, because a
caller that hands it nothing must not take the session with it.  The reader's condition is
now written to the client as an answer, which is what the code below it always said it did.

**Evidence.**  `text-that-cannot-be-read-does-not-close-the-session` in
`wayland.test.eval-channel`: `(list no-such-package:thing)` answers with `;;; error:
Package NO-SUCH-PACKAGE does not exist.` and `(+ 40 2)` after it answers 42.  Without the
fix the same test raises out of the drain, which is the crash.  Suite: 43 suites / 1364
tests green.

**Not in this slice.**  Nothing else about the channel changed: the read-only guard, the
deadline, the 0600 socket and the peer check are the ones D201 shipped.  The lesson worth
keeping: **a guarded path is only guarded where the guard starts** -- the error handling in
`drain-forms` began after the line that could not fail safely.
