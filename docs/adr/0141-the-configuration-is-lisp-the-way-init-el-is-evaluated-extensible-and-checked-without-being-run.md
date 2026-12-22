# D141 — The configuration is Lisp, the way init.el is: evaluated, extensible, and checked without being run

**Date:** 2026-12-02
**Status:** accepted (design); implementation is the phase 6 configuration items.  Supersedes
the *read-as-data default* of D11 and the *data/opt-in/Lisp/plugin ladder* of D140.  Keeps
their section schema, their checker, D140's extension API and plugin contract, and the
atomic application of state.
**Slice:** what the configuration file is, after the goal was stated as "flexibility similar
to Emacs configuration"

D11 and D140 were built around a safety argument: a config pasted from a wiki should not
execute code, so the file is read as data and Lisp is an opt-in.  The goal this project is
actually for is an editor-like compositor, and an editor's configuration is not a data
dialect with an escape hatch.  `init.el` is Lisp: it defines functions, redefines them,
adds hooks, advises commands, loads packages and computes values, because a configuration
language with the syntax of code and the power of neither is the worst of both.  A
compositor whose entire state is an image should not be harder to extend than the editor
whose state is an image.

**Decision.**  `init.lisp` is read and evaluated in `RATTOON-USER`, with the declarative
sections available as ordinary functions and macros from `RATTOON.CONFIG`.  There is no
`enable-lisp-config` gate: the file is code, and a file made only of section forms is the
simple case of code, not a different language.  The surface is everything the image can do:

- **Definitions.**  `defun`, `defmacro`, `defmethod` and `setf` live in `RATTOON-USER`;
  redefinition works because policy is called through symbols between dispatches
  (architecture §8).
- **Hooks.**  Events have `-hook` variables with `add-hook` (`:append`), `remove-hook` and
  `run-hooks`: `startup-hook`, `config-reloaded-hook`, `window-mapped-hook`,
  `window-closed-hook`, `workspace-switched-hook`, `focus-changed-hook` in v1.  Reacting to
  an event does not require replacing the function that handled it.
- **Advice.**  `advise`/`unadvise` with `:before`, `:after` and `:around` wrap a named
  function, so a built-in command can be adjusted without being copied.  For a documented
  generic a method is the Lisp way and is preferred; advice covers the plain functions and
  commands without dispatch.  Redefining an advised function replaces the wrapper; advice is
  applied after the definition it wraps, or re-applied on reload.  Stable targets are
  registered commands and documented generics.
- **Plugins.**  `(load-plugin "name")` loads
  `$XDG_CONFIG_HOME/rattoon/plugins/name.lisp` into `RATTOON.PLUGIN/NAME`; `*plugin-path*`
  is the load path, `load` and `require` are the other ways in, and an ASDF system in the
  plugin directory loads with `(asdf:load-system ...)`.  A plugin is a file, a package and a
  contract; there is no package manager.
- **Commands and layouts** remain the two named extension points from D140 (`define-command`
  records the name, lambda list and docstring so `bind` and `(commands)` can see it; a
  layout subclasses `rattoon:layout`).

**What stays from the safety argument, and where it moves.**  The guarded path is the
checker, not the loader.  `rattoon --check-config` still uses the safe reader -- `*READ-EVAL*`
NIL, every `#` macro refused, size and depth caps, line numbers -- and checks the declarative
forms it can see without evaluating anything, and says so: a clean check means the file is
well formed, not that it runs.  A config error at startup is reported with file and line and
the session continues on the previous configuration or the defaults; `--debug-config` enters
the debugger at the failing form for a terminal.  Reload re-evaluates the file and reapplies
the sections: declarative state is diffed and rolled back on failure, code is redefined and a
definition the new file no longer contains stays until restart.  That asymmetry is D140's and
is kept, for the same reason: a package swap would break the closures and bindings that
captured the old definitions.

**Consequences.**  The config is as powerful as the compositor, and as dangerous as any
program the user runs; the boundary is file ownership and the user's own directory, exactly
as it is for `init.el`.  The declarative sections stop being a parser and become a
convenience with a checker attached, so D139's reader is the checker's reader.  The examples
in the manual become Lisp, and the extension API must be documented and stable, because it is
now the seam between a user's code and an image that keeps changing.  A broken config can no
longer be caught by refusing to evaluate it; it is caught by reporting the form and keeping
the session alive, which is the failure mode an editor has.

**Not built.**  No sandbox, no `early-init.lisp`, no package manager, no code rollback, and
no evaluation during `--check-config`.
