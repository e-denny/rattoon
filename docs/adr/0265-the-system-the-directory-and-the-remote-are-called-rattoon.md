# D265 — The system, the directory and the remote are called `rattoon`

**Date:** 2026-12-19
**Status:** accepted and applied: ASDF system and directory `rattoon/`, GitHub repository
`e-denny/rattoon`. Suite green, `loaded rattoon`, purity clean.
**Slice:** naming, not behaviour -- no code path changed

**Context.** The name `coppice` is carried by other GitHub projects -- among them
`fertile-org/coppice` (165 stars), `steventroughtonsmith/coppice` (174),
`QuilibriumNetwork/coppice-client` and `pkhuong/coppice` -- so the project could not be
found by its own name and shared a search term with unrelated software.  The name was
chosen for the woodland image: a coppice is the new growth off a cut stump, a
continuation of the StumpWM lineage (D89).  A replacement had to keep that image and
own its name on GitHub.

**Decision.** Rename the system, its directory, the GitHub remote, the package family,
the test suite and the launcher to `rattoon`, and rewrite every mention in the code,
the docs and this log.  A ratoon is the shoot that grows back from the stump of a
harvested crop -- the same image as coppice, in one word.  The standard spelling
`ratoon` already names five tiny GitHub repositories (0-1 stars); the older spelling
`rattoon` names nothing on GitHub and is used here.

**What moved.**

| | before | after |
|---|---|---|
| ASDF system, `.asd` file | `coppice`, `coppice/coppice.asd` | `rattoon`, `rattoon/rattoon.asd` |
| directory | `coppice/` | `rattoon/` (a `git mv`, so history follows) |
| GitHub remote | `e-denny/coppice` | `e-denny/rattoon` (`origin` updated) |
| launcher | `scripts/coppice.sh` | `scripts/rattoon.sh` |
| test file, package, suite | `tests/unit/coppice.lisp`, `wayland.test.coppice` | `tests/unit/rattoon.lisp`, `wayland.test.rattoon` |
| Lisp packages | `COPPICE`, `COPPICE-USER`, `COPPICE.INIT`, `COPPICE.CONFIG`, `COPPICE.PLUGIN/*` | `RATTOON`, `RATTOON-USER`, `RATTOON.INIT`, `RATTOON.CONFIG`, `RATTOON.PLUGIN/*` |
| macros | `WITH-COPPICE`, `WITH-COPPICE-SESSION`, `MAKE-COPPICE`, `INITIALIZE-COPPICE` | `WITH-RATTOON`, `WITH-RATTOON-SESSION`, `MAKE-RATTOON`, `INITIALIZE-RATTOON` |
| environment variables | `COPPICE_CONFIG`, `COPPICE_SOCKET`, `COPPICE_TEST_TOOLKIT`, `COPPICE_TEST` | `RATTOON_CONFIG`, `RATTOON_SOCKET`, `RATTOON_TEST_TOOLKIT`, `RATTOON_TEST` |
| user files | `$XDG_CONFIG_HOME/coppice/init.lisp`, `$XDG_STATE_HOME/coppice/state.sexp`, `$XDG_CACHE_HOME/coppice/` | the same under `rattoon/` |
| eval socket | `coppice-eval.sock` | `rattoon-eval.sock` |
| descriptive strings | `"coppice"` make, `"coppice nested"` title, `"coppice"` app-id, `"coppice-check"` display name | `"rattoon"`, `"rattoon nested"`, `"rattoon"`, `"rattoon-check"` |

Seventy-eight files in code and docs changed, four of them renames.

**Consequences.** The compositor, its package, its configuration directory, its state
file, its launcher and its GitHub repository carry one name that collides with nothing.
An existing clone must update its remote (`git remote set-url origin
git@github.com:e-denny/rattoon.git`) or rely on GitHub's redirect from the old URL.  A
live user configuration moves from `~/.config/coppice/init.lisp` to
`~/.config/rattoon/init.lisp` (moved on this machine, with the state file under
`~/.local/state/rattoon/`); any `(coppice:...)` form outside this tree names a package
that no longer exists.

**Evidence.** 47 suites, **1427 tests, 0 failed, 0 skipped**.  `scripts/check-loads.sh`
loads all six systems from a clean image and prints `loaded rattoon`; the purity clause
reports `purity: no libwayland or libwlroots in the image`, and
`scripts/purity-check.sh` reports `purity: ok`.  `scripts/rattoon.sh --check-config`
loads `~/.config/rattoon/init.lisp` and reports `config: ... loaded`.
`grep -rIn coppice .` outside this entry returns nothing.

**What this does not do.**  It does not rewrite git history.  Unlike D89 it *does*
replace the old name inside earlier entries of this log, at the user's instruction, so
an older evidence line that quoted a command's output now says `rattoon` where the tool
of the day printed the old name, and D89's own table for the `cl-` prefix rename reads
`cl-rattoon` -> `rattoon`; this entry is the record of what the name was before.  The
screenshots under `~/.cache/cl-coppice/` (the pre-D89 name) stay where they are.

**Amended by D342.** The session workspace state file mentioned here was later removed completely; the configuration directory remains.
