# D218 — A session starts on its first group; --restore-workspace asks for the last one

**What was wrong.**  A restarted session came up showing the group the previous one had
been on, because D138 restored what the state file said before anything else happened.
That was the point of the file, and it is still the right answer for a desktop that is
rebooted -- but it is the wrong answer for the common case of starting a session to see
what the last change did.  Restarting to look at a fix therefore started on whatever
group the previous, unrelated debugging session ended on: the first three terminals then
landed in that group, and "go to group 1" looked as if it had done nothing because the
user was already past it.  The state file is a memory of where a *person* was; a new
session's place is its first group unless somebody says otherwise.

**The fix.**  `INITIALIZE-RATTOON` takes `RESTORE-WORKSPACE`, default NIL, and consults
the state file only when it is true; `MAKE-RATTOON` and `START` pass it through, and the
command line has `--restore-workspace` for the session that wants the old behaviour --
the one a launcher on a VT can ask for, and the one to leave out while developing.
`RESTORE-STATE` itself is unchanged: it still does what it says when it is called, so a
test or a plugin can ask for the remembered group at any time.

The file is still written on every switch and on the way out.  Remembering and restoring
are now two separate decisions, which is what makes the opt-in usable: a session that
starts on group 1 still records where its person went, so the next `--restore-workspace`
finds it.

**Why not a configuration section.**  The restore happens while the compositor is being
built, before `APPLY-CONFIG` and before any hook, which is why the flag is a command-line
option rather than a section: a file that wants to start somewhere specific does it with
a `*startup-hook*` -- the code that runs after the sections are in force -- and the
default needs no configuration at all.

**Evidence.**  `a-new-session-starts-on-the-first-workspace` and
`a-new-session-shows-the-workspace-it-remembers-when-asked` in `wayland.test.rattoon`:
the same state file recording `("output-1" "3")`, made by two `MAKE-RATTOON` calls that
differ only in `:restore-workspace`.  `the-command-line-asks-for-the-remembered-workspace`
pins the flag's spelling.  `rattoon.sh --check-config` still accepts a user file with the
startup hook that pins group 1, and a headless session started against a state file
saying `"2"` now shows group 1 while writing `"1"` back when the hook switches.  Suite:
43 suites / 1363 tests green.

**Superseded by the workspace/layout redesign (slice 4).**  Session workspace state
persistence is gone completely: there is no state file, no `RESTORE-STATE`, no
`--state-file` or `--restore-workspace`, and startup never reads or writes a state file.
The workspace and layout setup comes only from the configuration file (or the built-in
default), so a session starts on each output's lowest-numbered workspace.
