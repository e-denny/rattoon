# D277 — State dumps and crash reports

**Context.**  A session that ended with an unhandled condition left only a line
on the terminal it was started from, and the debugging aids in
`docs/testing.md` listed a `(cf:dump-state)` that did not exist.  The server
already logged the internal error with a backtrace at `:debug` before
disconnecting one client, but there was no product-level record of the session's
clients, resources, outputs and surfaces when the loop itself failed or stalled.

**Decision.**  Add a readable state dump on both layers and a crash-report file
that the session loop and the stall guard write before ending.

1. **Server state dump.**  `wayland.server:dump-display-state` writes the display
   name and socket path, every client (id, pid, uid, gid, resource count and
   security-context fields when present), each live resource (id, interface,
   version) and every global (id, interface, version).  It only reads state and
   returns NIL.
2. **Framework state dump.**  `cf:dump-state` (new
   `cl-compositor-framework/src/diagnostics.lisp`) writes the compositor class,
   the server dump, every output's name/geometry/scale/primary flag, and the
   surface count; it returns the compositor.
3. **Crash report file.**  `rattoon:write-crash-report` writes a text file named
   `crash-<universal-time>-<pid>-<n>.txt` under
   `$XDG_STATE_HOME/rattoon/crashes/` by default (a 0700 directory, file mode
   0600), or under `*crash-report-directory*` when bound for tests.  The report
   carries the time, reason, condition, an optional backtrace captured while the
   stack was live by `capture-backtrace` (SBCL's debugger; NIL elsewhere) and the
   framework state dump when a compositor is available.  A write failure is
   logged at `:warn` and answered with NIL rather than masking the original
   failure.
4. **Where reports are written.**  `rattoon:run` wraps its cycle loop in
   `handler-bind`/`handler-case`: an error captures the live backtrace, writes a
   crash report with the compositor state, writes the report path to the log,
   and re-signals the original condition.  `main` handles a session-loop error
   as exit code 70 with a short line, not the command-line usage text; startup
   errors still print the usage and return 2.  `start-stall-guard`'s exit path
   writes a report with the stall reason and no state dump (the main thread is
   stuck by definition, so walking its model is unsafe) before exiting with code
   70.

**Consequences.**  A failed or stalled session leaves a file that names the
failure, carries a backtrace where the implementation can take one, and lists
the compositor's clients, outputs and surfaces; `(cf:dump-state *compositor*)`
also answers the same question from a live REPL.  The report directory is
independent of the configuration, so a session that writes no workspace state still
writes crash reports unless `*crash-report-directory*` is redirected.

Known limits: native fatal signals, segmentation faults and aborts are not
caught; there is no per-client crash file (protocol and internal errors remain
per-client log lines and disconnect the offending client); and the stall report
omits the state dump because the main thread may still be mutating it.

**Evidence.**  `wayland.test.rattoon` gains
`a-state-dump-includes-clients-outputs-and-surfaces`,
`a-crash-report-carries-condition-reason-backtrace-and-state` and
`a-session-loop-error-writes-a-crash-report-and-resignals`.
`wayland.test.security-context` also checks the sandbox context in a client log
line.  The targeted `security-context rattoon config drm-lease` run reports 4
suites, 366 tests, 0 failed, 0 skipped; the full suite reports 54 suites, 1,577
tests, 0 failed, 0 skipped; and `./scripts/purity-check.sh` reports `purity: ok`.
