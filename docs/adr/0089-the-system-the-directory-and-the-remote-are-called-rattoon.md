# D89 — The system, the directory and the remote are called `rattoon`

**Date:** 2026-11-29
**Status:** accepted and applied: ASDF system and directory `rattoon/`, GitHub repository
`e-denny/rattoon`. Suite green, `loaded rattoon`, purity clean.
**Slice:** naming, not behaviour -- no code path changed

The sixth system was called `cl-rattoon`, and the `cl-` named the *language* on a repository
where every system is Common Lisp. It distinguished nothing: `cl-wayland-core` and
`cl-tinywl` are equally Lisp. What it did was put a prefix between the name and everything that
already used the short form -- package `rattoon` (phase 0), `~/.config/rattoon/init.lisp` (D11),
`(rattoon:reload-config)`, `rattoon-cmd`, `rattoon.layout`. The name people type was right the
first time; the system name was the outlier.

**What moved.**

| | before | after |
|---|---|---|
| ASDF system, `.asd` file | `cl-rattoon`, `cl-rattoon/cl-rattoon.asd` | `rattoon`, `rattoon/rattoon.asd` |
| directory | `cl-rattoon/` | `rattoon/` (both files a `git mv`, so history follows) |
| GitHub remote | `e-denny/cl-rattoon` | `e-denny/rattoon` (`gh repo rename`, `origin` updated) |
| descriptive strings | `"cl-rattoon"` make, `"cl-rattoon nested"` title, `"cl-rattoon"` app-id | `"rattoon"`, `"rattoon nested"`, `"rattoon"` |
| screenshot directory (D76) | `$XDG_CACHE_HOME/cl-rattoon/` | `$XDG_CACHE_HOME/rattoon/` |

Sixteen files (seventeen with this entry), and three of them are the ones a gate reads: `scripts/check-loads.sh` loads the
system by name, `scripts/nested-gate.lisp` asserts the title and app-id the nested backend sends
(`cl-compositor-framework/src/nested.lisp`), so both sides of that assertion moved in one commit
and the gate still describes what it checks. The rest is prose in `README.md`, `PLAN.md` and
`docs/`, plus the box-drawing in `PLAN.md` §3.1 and the file tree in `docs/architecture.md`,
re-padded rather than left short.

**Evidence.** 20 suites, **557 tests, 0 failed, 0 skipped**. `scripts/check-loads.sh` loads all
six systems from a clean image and prints `loaded rattoon`; the purity clause still reports
`purity: no libwayland or libwlroots in the image`. `grep -rIn cl-rattoon` outside `docs/adr/`
returns nothing.

**What this does not do.** It does not rewrite history. Entries D1-D88 keep the old string where
it names what was run at the time -- `loaded cl-rattoon` is a line of output from that day's
`check-loads.sh`, and editing it would make the record claim a command that was never run. This
entry is the pointer for a reader who greps for the old name. Nor does it rename the checkout:
the working directory stays `~/Projects/cl-wayland-project`, which was never the compositor's
name. GitHub keeps a redirect from the old repository URL, so an existing clone keeps fetching
without a `git remote set-url`; a *new* clone must use the new URL. And the one screenshot written before
today is still in `~/.cache/cl-rattoon/` (33 MB, 2026-11-28), where nothing will look for it
again -- kept, not copied, not moved.

**The lesson.** A placeholder name is cheap to choose and expensive to keep: `cl-rattoon` sat in
the plan, the docs, a gate's expected title and a cache path for six phases because renaming
touched seventeen files. The prefix was never load-bearing -- the package inside the system was
already `rattoon` -- which is the sign of a name chosen before the project could tell you what it
was. Name the thing people type.
