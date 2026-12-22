# D276 — Sandboxed client sockets (`security-context-v1`) and attributed client logs

**Context.**  The Phase 7 roadmap item for sandboxed client sockets had the
`security-context-v1` XML vendored but not compiled, no protocol state machine,
and no way for a compositor to tell which connections came from inside a sandbox.
A sandbox engine needs to create a second listening socket and have the compositor
accept its clients there with the sandbox engine, application id and instance id
attached; the compositor in turn must forbid nested contexts and can restrict what
a sandboxed client sees.  Client log lines carried only the connection number and
peer pid, so a sandboxed client's log could not name its engine or application.

**Decision.**  Implement `security-context-v1` at version 1 across the server and
framework, and carry the context metadata into the existing per-client log.

1. **Validation and listener ownership in `cl-wayland-server/src/security-context.lisp`.**
   `wp_security_context_manager_v1.create_listener` validates that `listen_fd` is
   an open listening socket (`SO_ACCEPTCONN` via a new
   `wayland.ffi:listening-socket-p`), takes ownership of both received
   descriptors, and creates a `wp_security_context_v1` object whose record holds
   them.  The metadata setters refuse a second set with `already_set`; every
   request after `commit` (and a second `commit`) gets `already_used`; `commit`
   requires a non-empty sandbox engine and non-empty application/instance ids
   when present, otherwise `invalid_metadata`.  Errors close the received
   descriptors first so a refused listener cannot leak.
2. **A committed listener belongs to the display.**  On commit the record moves
   to the display and the reactor watches `listen_fd` (accept) and `close_fd`
   (hangup).  Accepted peers go through the same uid check as the compositor's
   own socket and are created with the context record on their `CLIENT`.
   Destroying the context resource or disconnecting the creating client after
   commit only unlinks the resource; the listener keeps accepting, as the
   protocol requires, until `close_fd` hangs up or the display closes.  A
   context destroyed before commit closes its descriptors and never listens.
3. **Nested contexts are refused and the manager global is hidden.**  `GLOBAL`
   gains a `visible-filter` function of `(GLOBAL CLIENT)`; `add-global`,
   `wl_display.get_registry` and `remove-global` consult
   `global-visible-to-client-p`, so a sandboxed client's registries never see
   `wp_security_context_manager_v1`.  Binding the numeric global name anyway
   allocates the manager resource and its bind function signals the protocol's
   `nested` error; `create_listener` also refuses a sandboxed client with
   `nested`.  `make-headless-compositor` advertises the manager global for every
   mode (headless, nested, VT/rattoon).
4. **Per-client log attribution.**  `client-log` is exported and, when the
   client has a security context, prefixes lines with `sandbox <engine>`,
   `app <id>` and `instance <id>` beside the connection number and pid.  The
   metadata stays on the immutable record, so connection and disconnection lines
   remain attributable after the creator is gone.  The server exposes
   `client-security-context`, `client-sandboxed-p`, `security-context-engine`,
   `security-context-app-id` and `security-context-instance-id` for policy and
   tests.

**Consequences.**  A sandbox engine can bind `wp_security_context_manager_v1`,
create a listener over its own socket, set metadata, commit, and see clients
accepted on that socket tagged with the context while its log lines carry the
engine and identifiers.  A sandboxed client cannot see or bind the manager
global, and the compositor can inspect the context on any accepted client.  The
server's `wl_registry` announcement path now filters per client through a
global's visible filter.

Known limits: metadata is only checked for presence and non-emptiness, with no
out-of-band engine validation; there is no per-sandbox restriction of other
globals or configuration setter for restrictions yet; a connection whose peer
uid differs from the compositor's effective uid is still refused, so a sandbox
running clients as another uid would not be accepted; and no real Flatpak or
other sandbox engine has been exercised against the listener.

**Evidence.**  `wayland.test.security-context` (6 tests) pins the manager global
offer, valid metadata and error codes (`invalid_listen_fd`, `already_set`,
`already_used`, `invalid_metadata`, `nested`), display ownership across creator
disconnect, `close_fd` hangup closing the listener, destruction before commit,
the hidden manager global and sandboxed clients' registry contents, accepted
client metadata, and the sandbox fields in a client log line.  The targeted
`security-context rattoon config drm-lease` run reports 4 suites, 366 tests, 0
failed, 0 skipped; the full suite reports 54 suites, 1,577 tests, 0 failed, 0
skipped; and `./scripts/purity-check.sh` reports `purity: ok`.
