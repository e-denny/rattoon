# D288 — The build pins ASDF 3.3.7.4 and declares local nicknames in packages

**Date:** 2026-12-21
**Status:** accepted; unit suite and load check pass.
**Slice:** `vendor/asdf`, `scripts/lib.sh`, and the `uiop:define-package` forms

**Context.** SBCL 2.6.11 bundles ASDF/UIOP 3.3.1 (2017), whose `uiop:define-package`
does not accept a `:local-nicknames` clause and whose `package-inferred-system` does
not follow local-nickname dependencies.  `uiop:define-package` gained
`:local-nicknames` after 3.3.4, in the 3.3.4.1 development snapshot and officially in
3.3.5; 3.3.5's support also reinstalls nicknames on package redefinition.  The
checkout declared its local nicknames in 84 separate `eval-when` blocks across 71
files, each calling `sb-ext:add-package-local-nickname` under `#+sbcl` -- 371 calls
that duplicated the package name in a third argument, were SBCL-only, and put the
nicknames in a second form rather than in the package definition.  One of those
blocks also sat after `cf.backend.headless` while naming `cf.compositor` as its
destination, a leftover of D287 that worked only because SBCL installs nicknames at
run time.

**Decision.** Vendor ASDF 3.3.7.4 as `vendor/asdf/asdf.lisp`: the monolithic
bootstrap file built with `make build/asdf.lisp` from upstream commit
`29d098f9121c804af0d525f0f64318bc069591db` (2026-11-04), pinned with its SHA-256 and
refresh procedure in `vendor/asdf/README.md`; the file's header carries ASDF's MIT
license.  `scripts/lib.sh` loads that file before initializing the source registry
and loading Quicklisp, replacing `(require :asdf)`; the README's direct `sbcl`
examples load it too.  Every `uiop:define-package` now carries its own
`(:local-nicknames ...)` clause with the same pairs, and the 84 `eval-when` blocks
and 371 `sb-ext:add-package-local-nickname` calls are gone.  The `cf.compositor`
nicknames move into `cf.compositor`'s definition, where they belong; the note about
SRV in `cf.scene` moves inside that package form with its clause.

**Consequences.** A clean checkout loads the same pinned ASDF/UIOP 3.3.7.4 on every
machine without a network fetch or a system ASDF upgrade, and the build no longer
depends on the implementation's bundled ASDF.  The nickname declarations are part of
each package's definition, use UIOP's feature-checked `:local-nicknames` clause rather
than SBCL's extension directly, and survive package redefinition through UIOP's
reinstall.  SBCL's bundled ASDF 3.3.1 can no longer load these systems: a bare
`(require :asdf)` must load `vendor/asdf/asdf.lisp` first, which the scripts and
README say.  `vendor/asdf/asdf.lisp` is a 14,115-line vendored artifact, refreshed
as a diff like the protocol XML; no network is needed to build.

**Evidence.** `wayland.test.compositor` passes 5 tests under ASDF/UIOP 3.3.7.4
(`(asdf:asdf-version)` and `uiop/version:*uiop-version*` both report 3.3.7.4).  The
full suite reports **58 suites, 1,643 tests, 0 failed, 0 skipped**; `scripts/check-loads.sh`
loads all six systems and reports `purity: no libwayland or libwlroots in the image`.
