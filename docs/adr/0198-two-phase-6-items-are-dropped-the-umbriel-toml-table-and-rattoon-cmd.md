# D198 — Two phase-6 items are dropped: the Umbriel TOML table and `rattoon-cmd`

**What a person asked for.**  Neither.  Asked what was left in phase 6, the author struck
two items off the list rather than ordering them: the migration table from Umbriel's TOML
keys and the `rattoon-cmd` wrapper.  They were deleted from `docs/roadmap.md`, not left
struck through, because that file is a plan for the work that remains and a line that will
never be done is noise in it.

**Why the table goes.**  Umbriel is the predecessor this project's feature set is measured
against, but no configuration exists to migrate: the roadmap already carries the
authoritative key reference for rattoon's own sections, and a second table naming another
compositor's spellings would document a program nobody runs here.  If someone appears with
an Umbriel config to port, the table is a documentation task that can be done then, against
a real file, instead of a guess now.

**Why the wrapper goes.**  The eval channel is not built yet, and §2.2 of the configuration
doc already says the transport is Lisp text: `socat`, `nc` and `emacsclient --eval` are the
clients, and a wrapper would be a second program to write, version and keep in step with a
socket it adds nothing to.  The docs no longer promise it; a script writes one form and
reads the printed value.

**What remains.**  The control channel itself is untouched and still the largest open item
in phase 6: the opt-in SLYNK server, the 0600 eval socket with its peer check, safe-point
execution under a deadline, errors as values, the read-only flag and peer/form logging.
Only the convenience wrapper around it is gone.

**Evidence.**  Documentation only.  Suite: 42 suites / 1320 tests green -- unchanged by
this decision.
