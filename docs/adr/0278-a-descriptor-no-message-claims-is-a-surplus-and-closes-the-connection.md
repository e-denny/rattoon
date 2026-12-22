# D278 — A descriptor no message claims is a surplus and closes the connection

**Context.**  Phase 0's robustness checklist had `MSG_CTRUNC` and missing-fd
tested, but surplus-fd handling stayed open because the transport does not know
how many descriptors a schema message declares.  `wayland.io:pump` handed the
whole queued descriptor list to each message reader and kept whatever the
handler did not consume; a descriptor that arrived on a message with no fd
argument therefore leaked onto the next message, or stayed queued until
teardown.  The server and client both check leftover bytes after decoding, but
neither checked leftover descriptors.

**Decision.**  `wayland.io:pump` checks the descriptor queue after dispatching
every complete message.  If complete messages consumed their descriptors and no
partial message remains in the input buffer, any descriptor still queued belongs
to no argument: `reset-input-buffer` closes it, and the pump signals a new
`wayland.io:surplus-descriptors` condition carrying the count.  The check runs
after `drain-input`, so one write carrying several messages still works when a
descriptor consumed by a later message arrives with the first bytes.  A partial
message with descriptors waits: once that message completes, the same check
decides whether its descriptors were claimed.  The server maps the condition to
`wl_display.error` (`invalid_method`) and disconnects (and no longer counts it
as an internal error); the client maps it to `PROTOCOL-ERROR`.

**Consequences.**  A peer that attaches a descriptor to a request or event that
declares none is disconnected after its descriptors are closed, and no
unclaimed descriptor can be mistaken for the next message's argument.  The
fuzzer's transport case now treats the condition as a rejection and counts the
descriptors the pump closed.  There is still no numeric expectation of how many
descriptors a message should carry from its signature ahead of time: a message
that claims more descriptors than arrived is already refused by `read-fd`, and
a message that claims fewer leaves the remainder surplus only at the end of the
stream.

**Evidence.**  `wayland.test.io` gains
`surplus-descriptors-are-refused-and-closed` and
`a-descriptor-for-the-next-message-is-not-surplus`; `wayland.test.server` gains
`a-surplus-descriptor-is-refused`; `wayland.test.client` gains
`a-surplus-descriptor-is-a-protocol-error`.  `scripts/fuzz.sh 10000` reports
`10000 cases ... 3300 surplus descriptors closed` and `PASSED`;
`scripts/fuzz-client.sh 10000` reports `PASSED`.  The full suite reports 55
suites, 1,593 tests, 0 failed, 0 skipped; `./scripts/purity-check.sh` reports
`purity: ok`.
