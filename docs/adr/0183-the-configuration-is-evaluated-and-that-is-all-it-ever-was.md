# D183 — The configuration is evaluated, and that is all it ever was

**D141 implemented.**  D141 asked for a configuration with the flexibility of `init.el` and
left the safety argument where it belongs -- in the checker, not the loader.  This is the
slice that makes the file code: it is read and evaluated in `RATTOON-USER`, form by form,
before the first frame, and the declarative sections became sugar rather than a language.

**The sections are macros that record the form they were written as.**  `(region main
:groups ("1" "2"))` expands to one call that pushes the quoted form onto a list; the list is
handed to the same `CHECK-CONFIG-FORMS` the data dialect used, so the schema and the
referential checks are *the same code* on both paths, and an evaluated file and a data file
that say the same thing produce the same `CONFIG` (a test asserts it, line numbers aside).
The arguments are deliberately not evaluated: a bare region name is a name, as every
document says, and a dialect in which it had to be quoted would be a data format wearing
Lisp's clothes.  A section whose parts are computed asks for the recording explicitly --
`(record-section (list 'layout :default :master :master-count (panel-count)))` -- and code
around a section works unchanged, so `(when ...)`, `dolist`, `defun` and `setf` are all
available.  The one rule a person must know is that one: sugar for what is written, an
explicit call for what is computed.

**Hooks are wired with the same advice a file gets.**  `*startup-hook*` runs after the
session exists and its configuration is in force; `*config-reloaded-hook*` after a reload;
`*window-mapped-hook*`, `*focus-changed-hook*`, `*workspace-switched-hook*` and
`*window-closed-hook*` are wired by advising `cf:on-new-toplevel`, `cf:focus-surface`,
`rattoon:switch-workspace` and the group's `workspace-remove-window` -- one call per event,
in the code that already knows the event, instead of a call sprinkled into four functions
that a user then has to find.  `add-hook` keeps a function in a hook at most once (a reload
repeats every call it wrote), `:append` decides order, and `run-hooks` calls each function
inside a handler: one broken reaction is logged and the rest still run.

**Advice is a table, not a chain.**  `advise` installs one dispatcher per symbol and keeps
`(position . function)` in a hash table, so advising the same position again replaces what
was there -- which is exactly what re-evaluating the same file means -- and `unadvise` gives
the original function back.  A wrapper chain would nest one level per load; this design is
why reload can be repeated indefinitely.

**The checker keeps its bargain, and the loader keeps the debugger door.**  `--check-config`
still reads the file as data with the safe reader -- `*READ-EVAL*` NIL, every `#` dispatch
macro refused, size and depth caps -- and evaluates nothing, so it refuses `#.` in a file the
evaluated loader would happily run; the test says so in those words.  The evaluated loader
reads with the ordinary readtable (a configuration is code, and `#'` is code's) under
`*READ-EVAL*` NIL.  A condition during evaluation is reported as a `CONFIG-ERROR` naming the
file; with `--debug-config` (`*debug-config*`) it is signalled as it is, so a terminal drops
into the debugger at the failing form.  Reload re-evaluates and re-applies the whole file
and leaves the running session untouched when the file does not validate; a definition the
new file no longer contains stays in the image, which is D140's asymmetry, kept.

**Plugins are a file, a package and a contract.**  `(load-plugin "which-key")` reads
`$XDG_CONFIG_HOME/rattoon/plugins/which-key.lisp` into `RATTOON.PLUGIN/WHICH-KEY`
(`*plugin-path*` overrides the directory), where it may define anything, add hooks and
advise; a missing plugin is an error at start rather than at the first key press.

**Landed.**  `rattoon/src/init.lisp` (a new file: the section-recording call, the six hooks,
advice, plugin loading, `load-config`, `eval-config-file`, `config-for-start`,
`reload-config-for`, `(rattoon:reload-config)`), the section macros and the two packages in
`src/package.lisp`, `CHECK-CONFIG-FORMS` factored out of `parse-config` in `src/config.lisp`,
the session's loader and startup hook in `src/session.lisp`, and `--debug-config` and its
usage line in `src/main.lisp`.  Sixteen tests are new, in a `wayland.test.init` suite: a
section recorded as written (a bare name stays a name), a config that defines and calls its
own code and computes a section, the evaluated and data paths agreeing, `--check-config`
refusing `#.` while the loader runs it, a broken file reported as a `CONFIG-ERROR` naming the
file, `--debug-config` letting a raw condition through, hook order and idempotence, one bad
hook not silencing the rest, the four event wirings, advice before/after/around and its
replacement per position, a plugin loaded into its own package and adding a hook, a session
running its startup hook, a window mapping through its hook, a reload applying a new layout
and running its hook, and a reload that does not validate changing nothing.  The full suite
is **41 suites and 1193 tests**, all passing; `check-loads.sh` and `purity-check.sh` stay
green.

**Evidence, live.**  A session started headless (400x300, `--config` naming a file that
defines a function, adds a `startup-hook`, advises `switch-workspace` and computes its
`layout` section with `record-section`) logged `rattoon: startup hook ran` and came up; the
same binary's `--check-config` on a file containing `#.` answered "the #. reader macro is not
allowed in a configuration file".  Exit 0 both ways.

**What this does not do.**  No `define-command` or `(commands)` (D140's other half), no
`plugin-unload`, no SIGHUP or inotify reload trigger -- `reload-config` is the command and a
binding can name it -- no per-section diffing on reload (the file is checked whole and
applied whole), no `(rule ... :reapply t)`, and no code rollback.  An error inside a section
*form* is reported without a line number: an evaluated form has no line the loader can
recover, and the checker's line numbers are the data path's; a file that wants the line
should be checked with `--check-config` first.
