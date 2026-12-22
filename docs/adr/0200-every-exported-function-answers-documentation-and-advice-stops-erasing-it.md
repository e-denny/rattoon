# D200 — Every exported function answers DOCUMENTATION, and advice stops erasing it

**What a person asked for.**  The phase-6 item "package `rattoon`: exported command/query
functions with docstrings and lambda lists; one path shared by keybindings, scripts and the
REPL".  The path already was one -- a command is the function a key, a script and the REPL
call -- but the documentation half had never been audited.

**The audit.**  448 symbols are exported.  148 of them answered no `DOCUMENTATION`: 265 of
the package's symbols are slot readers and writers (which a REPL finds through the class,
not the name), and the rest were plain functions and the accessors a `DEFSTRUCT` generates.
The worse finding was among the plain functions: `switch-workspace` and
`workspace-remove-window` are documented in the source and answered NIL anyway.

**Why.**  `ADVISE` installs its dispatcher through `(setf (symbol-function name) ...)`, and
SBCL keeps a function's documentation with the *name*: replacing the definition replaces,
and discards, the docstring.  The compositor advises both of those symbols itself, in the
event wiring that raises the workspace-switched and window-closed hooks -- so the command
the configuration doc tells people to type at a REPL was the first one a person would find
undocumented.  Advice was never wrong about behaviour; it was wrong about the thing the
stability surface promises.

**The fix.**  `ADVISE` reads the docstring before it wraps and puts it back afterwards, and
`UNADVISE` restores a definition that still carries it.  A test asserts that the advised
`switch-workspace` documents itself and that advising a test function does not erase its
docstring, so the wiring cannot regress this.

**The rest.**  The two undocumented plain functions got docstrings.  A `DEFSTRUCT` has no
per-slot documentation, and SBCL's `DOCUMENTATION` for an accessor reads the name's
function documentation, so the five structure families -- decoration, config-binding,
overview-entry, overview-view and vt-screen -- attach their accessors' docstrings beside
the `defstruct` with `(setf (documentation 'accessor 'function) ...)`.  That is the CLtL2
`DOCUMENTATION` setf, an SBCL facility the project already accepts while its stated
portability position is "core avoids SBCL-specifics, portability work after phase 6"
(PLAN §5 risks, "SBCL lock-in").

**One docstring, not two.**  `(commands)` used to answer the schema entry's `:DOC`, which
the built-ins never carried -- so a built-in's registry copy said nothing even though its
function was documented.  `COMMAND-DOCUMENTATION` now answers the entry's `:DOC` when a
file gave one and the function's own docstring otherwise.  Six entries were briefly given
duplicate `:DOC` strings during this slice; they were removed, because two copies of a
sentence drift and the function is the one a REPL reads.

**The docs.**  `docs/config-and-control.md` §3 was still describing the deleted IPC design:
it listed `focus`, `move`, `resize`, `close`, `workspace`, `windows`, `screenshot`,
`subscribe` and `defer`, none of which exist.  It now names the real surface (session,
model, the commands a key calls, the configuration surface and the layout protocol), says
which section holds the package-by-package table (§5.5), and states the promise as the
tests enforce it.

**Evidence.**  Two tests added: every exported function is a MOP-visible slot accessor or
answers `DOCUMENTATION`, and every built-in command in `(commands)` has a docstring,
answers the REPL's `DOCUMENTATION`, and lists its positional arguments.  A third holds the
advice fix.  Suite: 42 suites / 1325 tests green; loads and purity green.
