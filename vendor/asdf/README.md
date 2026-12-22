# Vendored ASDF

A single-file copy of ASDF and UIOP, pinned so the build does not depend on the
implementation's bundled ASDF and needs no network.  SBCL 2.6.11 ships ASDF
3.3.1, whose `uiop:define-package` predates the `:local-nicknames` clause; the
packages in this checkout declare their local nicknames there, so the scripts
load this copy before Quicklisp and the systems.

## Pin

| Source | Version | Commit | How it was obtained |
|---|---|---|---|
| `asdf.lisp` | 3.3.7.4 | `29d098f9121c804af0d525f0f64318bc069591db` | cloned `https://gitlab.common-lisp.net/asdf/asdf.git`, ran `make build/asdf.lisp`, and copied `build/asdf.lisp` |

The file is the upstream monolithic bootstrap file; its header carries ASDF's
MIT license.  SHA-256: `170adefa62c2c127ed4cef1ab50f58f99b2d64b55bdb8c9c3f339e0afecb4797`.

Refresh procedure: clone the upstream repository at the chosen commit, run
`make build/asdf.lisp`, copy the result here, update this table and hash, and
run `./scripts/run-tests.sh`.
