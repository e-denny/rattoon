# D188 — The configuration's remaining extension points: commands, unload, triggers, diffing

**What was still missing.**  D183 made the file code and left five things named as not
built: `define-command`/`(commands)` (D140's other half), `plugin-unload`, SIGHUP and
inotify reload triggers, section-by-section diffing and `(rule ... :reapply t)`.  This is
the slice that finishes them.

**Commands are ordinary functions plus a registry entry.**  `(define-command volume-up
(&optional (step 5)) "Raise the volume by STEP." ...)` `defun`s the command where the form
is written -- `RATTOON-USER` for a configuration, the plugin's package for a plugin -- and
registers its name, required and optional arity, keyword options and docstring.  Only names
the image did not have at build time need a registry; the built-ins are functions the
schema already knows, which is D14's one path.  The checker reads optional arguments and
`&key` options now, and where the options begin is *decided* rather than guessed: after the
required arguments, a keyword starts them when no optional position is left to fill or when
it is a declared option -- because `(move-floating :left)` is a keyword position argument.
`(commands)` answers the whole list, built-ins and the file's own, with `:name`,
`:function`, `:doc`, `:arguments`, `:keys` and `:user`.

**Hooks and advice record who installed them.**  `add-hook` and `advise` take the value of
`*extension-context*`: `:core` for the compositor's own event wiring, a fresh
`(:config . N)` generation for a load, and the plugin's package for a plugin.  A reload
evaluates under a new generation and removes the previous one's hooks and advice on
success, so a file that repeats `(add-hook ...)` has one copy of it; a failed load removes
the new generation's hooks.  `(plugin-unload "name")` removes the hooks, advice and
commands the plugin installed and deletes its package.  A piece of advice that displaced a
core one is remembered and comes back when the replacing context goes, so unloading a
plugin cannot silently unwrap the hook wiring.

**Triggers.**  SIGHUP is no longer a stop signal: it reloads.  SIGINT and SIGTERM still
stop cleanly.  A session with a configuration file also polls its write date once a second
and reloads when it changes -- a stat per second, where inotify is a descriptor, a watch
set and an event queue for the same answer.  Both triggers run in the reactor between
messages, and both report a file that does not validate instead of signalling into the
loop; the date is recorded before the attempt, so a broken file is reported once.

**Diffing.**  `apply-config` takes the configuration that was in force and compares section
by section: bindings by the action form that made them (a fresh closure is never `eq` to
the last one, while the form is data), the region tree by its regions, tree and output
blocks, the layouts by theirs, the layer rules and the idle policy by value.  A
binding-only reload therefore keeps the region and group objects, does not restart the
idle clock and does not touch the layers.  `(rule ... :reapply t)` is a new rule key: after
a file is applied, each existing window whose rule says so is put where the rule says
(region, group, layout and float), with focus left alone.

**Evidence.**  Eleven new tests in the session: a config-defined command called through its
binding and through `(commands)`, its arity and options checked, the plugin unloaded (its
command, hook and advice gone, the package deleted, a second unload refused), a reload
that does not duplicate a hook, a binding-only reload that keeps the region and group
objects, a layout-changing reload that applies the new layout, a changed file applied by
the poll and not twice, a broken file refused and reported once while the session keeps its
configuration, SIGHUP applying the file, and a `:reapply` rule moving an existing window
(and a rule without it leaving the window alone).  Suite **41 suites / 1217 tests**, loads
and purity green.

**What this does not do.**  No ASDF system offered from the plugin directory, no sandbox,
no early-init file, no package manager and no code rollback: a reload's definitions and
advice apply as they are evaluated, which is D183's rule, so a file that fails halfway has
already made its definitions.  A layout a plugin registered stays in the registry after
`plugin-unload`, because deleting a package cannot undo a `defclass` and the registry keeps
the class object.  The file watcher is a poll, not inotify; the trigger is at most a second
late.  And a command defined by a file cannot have destructuring parameters or `&aux`; the
checker refuses the lambda-list keywords it cannot describe.

**Amended by D342.** Reload still resets settings and extension registrations; workspace declarations replace the old region-definition/tree templates and update existing workspace objects.
