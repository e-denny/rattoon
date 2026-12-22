# D140 — The user's code is an extension surface: Lisp config and plugins, behind one explicit step each

**Date:** 2026-12-02
**Status:** accepted (design); implementation is a phase 6 item.
**Slice:** what the configuration file may do beyond declarative sections

D11 made the config a schema-checked list of sections and left arbitrary Lisp behind an
`(enable-lisp-config)` opt-in, and architecture §8 has always said redefinition between
dispatches is how the image is upgraded.  Together those answer "can the user define a
function or modify one?" -- yes -- but they did not answer the rest of the question: where
does user code live, what may it touch, when is it loaded, what does reload mean for code,
and how does a user ship a reusable extension?  A config that is allowed to `defun` but has
no package of its own, no command registration and no plugin contract is an opt-in without
a shape.

**Decision.**  Three levels, each a step the user takes explicitly:

1. Declarative (the default): data, schema-checked, nothing evaluated.
2. Lisp config: `(enable-lisp-config)` as the first form makes the file code, evaluated in
   `RATTOON-USER` after the safe reader has read it.  The section forms remain available as
   macros that register the same data the default reader would have produced; `bind` quotes
   its action, so a binding is still checked data.
3. Plugins: `(plugin "name")` loads `$XDG_CONFIG_HOME/rattoon/plugins/name.lisp` (or an
   explicit `:path`) into its own package, `RATTOON.PLUGIN/NAME`, once per session, before
   bindings resolve.  A plugin is a file, a package and a contract -- no shared-library ABI
   and no build step.

The extension points are named, and there are four:

- `define-command` defines an ordinary function and records its name, lambda list and
  docstring; `bind` may call it, `(commands)` lists it, and the eval channel reaches it.
  This is a registry only for names the image did not have at build time, which is exactly
  the set the schema cannot see; the built-in commands are still ordinary functions (D14).
- `layout` and `layout-rectangles`: a plugin subclasses the layout seam to add geometry.
- The documented CLOS generics (`cf:on-new-toplevel`, the pointer and keyboard hooks): a
  plugin specialises them instead of monkey-patching.
- Redefining a built-in function or method.  It stays supported, because it is how the
  compositor itself is developed and it is the upgrade path between versions; policy is
  called through symbols, so a redefinition takes effect on the next event.  It is the last
  resort, not the first: a command or a hook is what to write when the behaviour has a name.

**Load order, and what the checker may do.**  Read data, validate it, load plugins, evaluate
the Lisp config, resolve binding commands against built-ins and user commands, apply,
publish.  `--check-config` validates the data and checks that every `(plugin ...)` file
exists where plugins live; it does not execute plugin code, because a checker that runs what
it checks is not a checker.  A plugin that fails to load stops the session before any state
is applied, with the file and the backtrace in the log.

**Reload is data-transactional and code-re-evaluating, and that asymmetry is the decision.**
Declarative state is diffed, applied and rolled back.  Code is re-evaluated: definitions are
replaced, and a definition the new file no longer contains stays in the image until restart.
Loading code into a throwaway package and swapping it would break every closure and binding
that captured the old definitions, and calling that a rollback would be a lie.  A plugin may
define `plugin-unload` to release resources; it runs before a reload re-evaluates the file.

**Consequences.**  A plugin can do anything the compositor can, because it is the same
image; the security boundary is the opt-in, the user's own file and the trusted-directory
convention, not a sandbox.  The declarative default still answers the wiki-paste case.  The
extension API becomes a documented surface with tests and an example plugin, so a user's
extension follows a stable path instead of redefining internals that may move.  The cost is
that a redefinition cannot be rolled back without a restart, which the reload diagnostics
must say rather than imply otherwise.

**Not built.**  No sandbox for plugins, no separate plugin registry or package manager, no
binary ABI, no package-swap rollback for code, and no evaluation during `--check-config`.
Those are deliberate: each would either weaken the "my code, my machine" contract or promise
a rollback the image cannot keep.
