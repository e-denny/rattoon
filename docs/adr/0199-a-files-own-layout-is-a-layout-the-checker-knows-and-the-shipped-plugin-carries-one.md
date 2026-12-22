# D199 — A file's own layout is a layout the checker knows, and the shipped plugin carries one

**What a person asked for.**  The phase-6 item "layout subclasses as the geometry extension
point, and an example plugin with the extension API reference".  The class-and-registry
half already existed (D148): a policy is a `LAYOUT` subclass, one required generic
(`LAYOUT-FRAME-RECTS`) and a `DEFINE-LAYOUT` name, and the configuration's `:type` is looked
up in that registry.  What was missing was the experience of using it: no shipped example
carried a policy, the reference was scattered across three sections, and `--check-config`
refused the result.

**The hitch.**  `--check-config` evaluates nothing by design, so a file that wrote

    (rattoon:define-layout :centred (options) ...)
    (layout :default :centred :margin 8)

was told its first form was code it could not check and its second form named an unknown
layout type.  The extension point worked at runtime and failed at exactly the moment a
person checks the file they just wrote.

**The fix.**  `PARSE-CONFIG` now binds the registry to a copy (`COPY-LAYOUT-REGISTRY`) and
registers the name each `DEFINE-LAYOUT` form declares, which is the treatment
`DEFINE-COMMAND-FORM` already gave `define-command` for a binding below it.  Only the name
is taken -- the class and the method are code the checker does not run, and the constructor
is never called.  The copy is what makes the name last exactly as long as the check: after
`--check-config` returns, the image has not gained a policy from a file it never loaded.  A
name no form declared is still refused, with the registry's names as the expected list.

**The example.**  `rattoon/config/plugins/example.lisp` now carries all four shapes a plugin
can add, smallest first: a command (`greet`), a hook (the startup greeting), a query
(`workspace-names-now`) and a layout (`:centred`, the first frame two thirds of the region
and the rest sharing the row beneath it, honouring the section's `:gaps` and `:margin`).  It
is the file `docs/config-and-control.md` now quotes, so the documented policy and the
shipped one cannot drift.  The layout keeps its own name in the registry on
`PLUGIN-UNLOAD`, which is the documented asymmetry a layout shares with a `defclass`; the
test therefore binds the registry to a copy so an example cannot change the cycling order
another test asserts.

**The reference.**  §5.5 gains a table of what an extension may call and from which of the
three packages -- `RATTOON.CONFIG` (sections), `RATTOON.INIT` (hooks, advice, plugins) and
`RATTOON` (the compositor: queries, commands, the layout protocol and its geometry helpers)
-- with the statement that anything outside it is internal.  §5.5's layout bullet named
`layout-rectangles`, which is the count-based arithmetic the built-ins also implement for
testing and is *not* required of a policy; that is corrected to `layout-frame-rects`.  §5.7
now says a `--check-config` run learns a name from the `define-layout` form it sees, and
that a policy arriving from a plugin loaded at runtime is invisible to a check of the file.

**Evidence.**  Two tests.  Configuration: a file that defines `:check-only` and then names it
in a layout section checks clean, the image's registry is unchanged afterwards, and a name
no form declared is still an unknown layout type.  Init: the shipped plugin loads from the
system's own directory, its command is in `(commands)`, its hook is installed, its name is
in `layout-types` with its docstring, the registry builds the class it defined, and three
windows in a 800x600 region are laid out as 800x400 over two 400x200.  Suite: 42 suites /
1322 tests green; loads and purity green.
