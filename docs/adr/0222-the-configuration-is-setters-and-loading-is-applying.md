# D222 — The configuration is setters, and loading is applying

**What changed.**  `init.lisp` had already become Lisp (D141), but the configuration
around it was still a small declarative system: the section macros recorded their forms,
a checker validated the forms against a schema, and a `CONFIG` object was built and
applied in one step.  The schema was removed in the previous slice; this one removes the
rest of the scaffolding, because once the file is ordinary Lisp there is nothing left for
a configuration object to describe.

The file now changes the running compositor as each form runs.  Each component has an
ordinary setter, and the setter lives in the file that owns the component:

| Component | Setter | File |
|---|---|---|
| default and per-group layouts, spacing | `set-default-layout`, `set-workspace-layout`, `set-gaps` | `layout.lisp` |
| regions, splits, a group's layout | `define-region`, `split`, `define-split`, `set-group-layout` | `region.lisp` |
| output mode and scale, window rules, layer rules | `configure-output`, `add-window-rule`, `add-layer-rule` | `compositor.lisp` |
| chrome | `set-decoration` | `decoration.lisp` |
| pointer picture and pointer settings | `set-cursor`, `set-pointer` | `cursor.lisp`, `pointer.lisp` |
| drag modifier | `set-drag-modifier` | `drag.lisp` |
| environment of started programs | `set-environment-variables` | `spawn.lisp` |
| idle policy | `set-idle-policy` | `lock.lisp` |
| keyboard | `set-keyboard` | `session.lisp` |
| key bindings | `define-key` | `config.lisp` |

`DEFINE-KEY` is the one macro, because its body is code that must run when the key is
pressed.  A binding goes into the compositor's key table immediately, and the pair is
remembered so the next load can remove exactly what this one added.

**What was removed.**

- `defclass config`, all its slots and accessors, and the `config-binding` structure.
- `make-config`, `finish-config` and `apply-config`.  There is no second representation
  to finish or apply: a setter changes the output, the region tree, the key table or the
  compositor slot it names.
- `current-config`, replaced by the compositor's `config-file` slot and the exported
  `compositor-config-file` reader.
- `*command-functions*`, `*user-commands*`, `register-command`, `define-command`,
  `commands`, `command-entry` and the registry that kept them.  A command is an ordinary
  function; a binding calls it directly and the function's lambda list is the only check.
  The eval channel's read-only mode now refuses definition, assignment and load heads
  only, because there is no registry to ask which function mutates.
- The schema-specific tests, and the `config-schema`/`parse-config`/`check-config-forms`
  entry points they used.

**What a load does.**  `BEGIN-CONFIGURATION` removes the previous file's keys, rules,
layer rules, templates and session settings and puts the layouts back to the built-in
default; it does not touch a region tree or move a client.  Then `load` evaluates the
file in `RATTOON-USER`, with `*compositor*` bound to the session.  A form that signals
stops there: the forms before it have already changed the session, exactly as at a REPL;
the loader reports the condition with the file and the session keeps running.  There is no
rollback, because there is no prior configuration object to restore.

At startup the session is created first and the file loaded into it, because the setters
need an output and a compositor.  A named file that fails tears the new session down.

`--check-config` evaluates the file against a throwaway headless compositor and closes it
afterwards; that is the only honest check once a setter changes a session.

**Why.**  The configuration object was a description that duplicated state already on the
compositor: the layouts were on groups, the rules on the compositor, the keys in the key
table, the decoration in a slot.  Building the description, validating it and then copying
it into the real objects was three steps where one would do, and the copy step needed
`finish-config` for regions and `apply-config` for everything else.  Loading code is
applying it; the Emacs model this project already chose (D141) does not have an apply
phase either.

**Evidence.**  `wayland.test.config` is rewritten around direct setters: a file defines a
function and a loop, loads into a headless compositor, and the test reads the key table,
the group layouts, the region tree, the decoration, the rules and the session settings
from the compositor.  `wayland.test.init` covers loading, reload, a failing load,
`--check-config`, hooks, advice, plugins and the shipped configuration's key map.
`wayland.test.rattoon` covers the setters' effects on placement, gaps, output size and
hotplug.  Suite: 43 suites / 1264 tests green.

**Not in this slice.**  An old `init.lisp` is not translated: the section names are gone
rather than aliased, and `define-command` is gone too, so a file written for the dialect
fails with an undefined function and is edited once.  A failed load can leave a partial
configuration in force; the session reports it and keeps running rather than rolling back.

**Amended by D342.** Setters still change the running compositor immediately; workspace declarations replace region/split/group-layout setters and update existing workspace objects on reload instead of replacing a region tree.
