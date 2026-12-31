# D343 — A file gives an output its own default layout, under a workspace override

**Date:** 2026-12-31
**Status:** accepted; unit and headless configuration tests only, no hardware or VT gate.
**Slice:** Umbriel configuration Phase 1.3 (`rattoon/src/compositor.lisp`,
`rattoon/src/layout.lisp`, `rattoon/src/workspace.lisp`, `rattoon/src/groups.lisp`,
`rattoon/src/config.lisp`, `rattoon/src/package.lisp`, `rattoon/config/init.lisp`,
`docs/config-and-control.md`, `docs/GLOSSARY.md`, `docs/rattoon-architecture.html`,
`docs/umbriel-config-plan.md`, `tests/unit/config.lisp`, `tests/unit/rattoon.lisp`)

**Context.** `SET-DEFAULT-LAYOUT` gave every workspace the session's default layout, and
`DEFINE-WORKSPACE :layout` or `SET-WORKSPACE-LAYOUT` overrode it per workspace.  A
multi-monitor setup could not say that one output's workspaces start as a scrolling
strip with a chosen extent while another output starts as dwindle; Umbriel has an
output-wide `layout.mode` and `layout.scrolling.default_extent_fraction`.  The workspace
redesign (D342) settled that outputs own workspaces and each workspace owns one layout,
leaving this per-output default as the remaining Phase 1 slice.  D342 also explicitly
recorded a per-output default layout as not yet implemented.

**Decision.** Extend the existing `CONFIGURE-OUTPUT` option plist with
`:default-layout` and record workspace layout provenance, rather than adding a second
layout setter or a configuration schema (D11, D14, D222).

1. **The output owner carries the default spec.**  `RATTOON-OUTPUT` gains
   `default-layout-spec`, read by the exported `OUTPUT-DEFAULT-LAYOUT-SPEC`.  Its value
   is a canonical layout spec `(:type TYPE :option VALUE ...)`, or NIL to follow the
   session default.  `CONFIGURE-OUTPUT :default-layout` accepts a layout name such as
   `:dwindle`, or a list `(TYPE :option VALUE ...)` carrying that policy's options —
   for scrolling, `'(:scrolling :default-extent-fraction 1/2)`, alongside the other
   scrolling keys — and is validated eagerly with `LAYOUT-FROM-SPEC` so an unknown
   policy or option fails the load naming `:default-layout`.  NIL clears the output's
   default.
2. **The most specific setting wins, independent of default call order.**
   A workspace's own layout — from `DEFINE-WORKSPACE :layout`, `SET-WORKSPACE-LAYOUT`,
   `SET-LAYOUT`/`CYCLE-LAYOUT`, or a window rule's `:layout` — is marked on the
   workspace (`WORKSPACE-LAYOUT-EXPLICIT-P`) and is left alone by every default.  A
   workspace without one takes its output's `:default-layout`, then the session's
   `SET-DEFAULT-LAYOUT`, then master-and-stack.  Both default setters walk the current
   workspaces and apply that resolved default, so calling `SET-DEFAULT-LAYOUT` after
   `CONFIGURE-OUTPUT :default-layout` does not overwrite the output default, and calling
   the output default first or last gives the same result.  A workspace's own
   declaration layout and `SET-WORKSPACE-LAYOUT` still follow their existing call-order
   relationship for the same workspace; both beat the defaults.
3. **Creation, hotplug and reload use the same resolution.**  `OUTPUT-ADD-WORKSPACE`
   builds a new workspace from a remembered `SET-WORKSPACE-LAYOUT` spec for its name
   (which is marked explicit), then the output default, then the session default, then
   master-and-stack.  A hotplugged or returning output gets its remembered output
   default through `APPLY-OUTPUT-SETTINGS-TO`; declaration layouts created before that
   call are explicit and survive, while undeclared layouts take the output default.
   `MOVE-WORKSPACE-TO-OUTPUT`, output removal and merging preserve an existing
   workspace's layout and its explicit flag.  `BEGIN-CONFIGURATION` clears every
   output's default layout, resets each workspace's layout to master and clears its
   explicit flag before the next file runs, so a reload either applies the new file's
   forms or returns the session to its built-in defaults.
4. **Spacing still follows the session.**  The output default is a layout spec, not a
   fully built layout object; when it is built, `LAYOUT-FROM-SPEC` supplies `:gaps` and
   `:margin` from `SET-GAPS` unless the spec names them itself.  While making
   `LAYOUT-FROM-SPEC` reachable without a running `*COMPOSITOR*` (initial output
   creation) its spacing helper was corrected to default missing gaps and margin to 0
   rather than NIL, matching its documented behavior.

**Consequences.**  A configuration can give each output its own starting layout,
including scrolling's default extent, while a named workspace's explicit layout still
wins.  The precedence is workspace > output > session regardless of which default was
called first, and `SET-WORKSPACE-LAYOUT` specs remembered by name also apply when a
workspace of that name is created later.  `:default-layout` is a whole layout spec: it
does not merge individual layout options into an explicit workspace layout.  The
output default is remembered for a screen with that name that appears later, and a
reload that omits it clears it.  The existing `SET-DEFAULT-LAYOUT` global keys
(`:new-exits-fullscreen`, `:client-maximize`, `:struts`) remain session-wide and are
unchanged.  No hardware/VT gate applies to layout selection.

**Evidence.**  `wayland.test.config` gains three tests covering
`CONFIGURE-OUTPUT :default-layout` with scrolling extent and validation failures;
precedence of workspace declaration/setter over output over session, call-order
independence, `:default-layout NIL`, and reload clearing; and a hotplugged output with
a declared explicit layout beside an undeclared layout that takes the output default.
`wayland.test.rattoon`'s package-export test includes the two new exported accessors.
Targeted `./scripts/run-tests.sh config windows` reports `2 suites, 144 tests, 0 failed,
0 skipped`; `./scripts/run-tests.sh config windows rattoon init` reports `4 suites, 623
tests, 0 failed, 0 skipped`; the full suite reports `59 suites, 1886 tests, 0 failed, 0
skipped`.  `./scripts/check-loads.sh` loads all six systems and reports
`purity: no libwayland or libwlroots in the image`; `./scripts/purity-check.sh` reports
`purity: ok`; both `./scripts/rattoon.sh --check-config rattoon/config/init.lisp` and
`./scripts/rattoon.sh --check-config ~/.config/rattoon/init.lisp` report loaded; and
`git diff --check` is clean.
