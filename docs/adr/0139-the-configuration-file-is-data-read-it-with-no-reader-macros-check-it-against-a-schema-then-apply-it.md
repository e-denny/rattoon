# D139 — The configuration file is data: read it with no reader macros, check it against a schema, then apply it

**Date:** 2026-12-02
**Status:** implemented, tested and **walked with two real clients**: **689 tests, 0 failed**
(23 in `wayland.test.config`); a headless session started with a file that asks for a
0.6 master ratio, 8-pixel gaps and an 8-pixel margin put two `weston-simple-shm` windows
at (8, 8) and (481, 8), which is exactly the arithmetic the layout gives; `--check-config`
reports a valid file in one line and an invalid one as `file:line: message (hint)`.
**Slice:** phase 6's configuration reader, schema and `--check-config`

A configuration file is the first thing in this project that a person writes by hand and
the compositor reads as input.  That makes it the first place where "read it as data"
has to mean something stronger than `*READ-EVAL*` NIL.

**The reader refuses every `#` macro, not just `#.`.**  `*READ-EVAL*` NIL stops `#.`, but
`#'`, `#x`, `#\`, `#;` and the rest are still there, and a config file needs none of them.
The readtable is a copy of the standard one with every dispatch macro replaced by a
function that signals `CONFIG-ERROR`.  The symbols are read into `RATTOON.CONFIG`, a
package with no functions in it, so a form is a list of symbols and values and nothing
can be called on the way in.  The file is capped at 512 KiB, each form at 32 levels of
nesting, and the file at 4096 forms; the line a form starts on comes from skipping
whitespace and `;` comments before reading, so a diagnostic points at the form and not at
the tail of the previous one.

**A schema, and a suggestion.**  Three sections exist: `layout` (the default),
`workspace-layout` (one workspace's own), and `bind`.  Each has two positional arguments
and a fixed set of keyword options with types (`positive-integer`, `ratio` from 0.1 to
0.9, `key-spec`, `command-form`).  An unknown section, an unknown key, a wrong type, an
odd keyword list, a duplicate binding and a repeated default layout are all errors; the
message names what was expected and the hint names the closest legal spelling
(`:master-cont` suggests `:master-count`).  References are checked when the session knows
the workspaces it will create: `(workspace-layout "9" ...)` on a nine-workspace output is
fine, on a three-workspace one it is an error, and `--check-config` without a session
checks only what does not need one.

**Bindings are commands, not code.**  `(bind "Super+Return" (quit))` is data: the action
must be one of the commands the schema lists (`quit`, `switch-workspace`,
`focus-next-window`, `focus-previous-window`), with the argument count and types its
entry gives.  `APPLY-CONFIG` turns it into a closure at apply time.  `:spawn` is
deliberately not in the dialect yet, because starting a process needs supervision this
session does not have; a config that tries it is told so rather than silently ignored.
The key specification is parsed here (`Super+Shift+1` is mod4, shift and the key `1`),
with unknown and repeated modifiers refused.

**Applying is one function, and it is reversible.**  Parsing is side-effect free; only
`APPLY-CONFIG` touches the compositor.  It removes the bindings the previous application
installed, reinstalls the built-in defaults, then puts the configuration's bindings on
top, so a binding the file overrides returns to its default when the file stops asking
for it.  Every workspace gets the default layout and a named workspace gets its own; the
windows are laid out again and a frame is requested.  `(current-config)` returns the
applied object and `(config-schema)` the dialect, both from the running image.

**What this does not do.**  There is no reload yet: no inotify watcher, no SIGHUP, no
diff-and-roll-back.  There are no `output`, `device`, `rule`, `layer-rule`, `startup`,
`env` or `control` sections, because none of them can be applied honestly yet; the schema
refuses them as unknown rather than accepting a setting it would ignore.  The migration
table from Umbriel's TOML keys is not written.

**The lesson.**  `(set-dispatch-macro-character #\# char fn)` takes the readtable as an
*optional last argument*, and its default is `*readtable*`.  Building the config readtable
without passing it therefore rewrote the standard readtable for the whole image: every
later file compiled in that process failed on its first `#:cl-user`, including the
session code the change was supposed to enable.  The failure is three files away from
the cause and reads as "`#:` is not allowed in a configuration file" while compiling
`session.lisp`.  A function whose default is a global is a function that changes the
global when you meant the copy.
