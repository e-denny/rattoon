# D212 — A program this session starts inherits the environment its file names

**What a person asked for.**  "There are still some applications that still use Xwindows by
default, but using environment variables can be told to launch in wayland.  Can you also add
this feature and include in both config files."  Firefox wants `MOZ_ENABLE_WAYLAND=1`, GTK
wants `GDK_BACKEND=wayland`, Qt wants `QT_QPA_PLATFORM`, SDL wants `SDL_VIDEODRIVER`, and a
session with no Xwayland is a session where the wrong default is not a slower program but a
program that cannot start.  The dialect had no way to say any of that: `env` was one of the
four sections the configuration never had (`device`, `startup`, `env`, `control`), and a
binding's `spawn` passed only `WAYLAND_DISPLAY` and `XDG_RUNTIME_DIR`.

**The section is a list of pairs, and the values are the session's.**  `(env NAME VALUE
NAME VALUE ...)` is read by `CHECK-ENV-PAIRS` rather than by the schema's positional
machinery, because the count is not fixed: a name is letters, digits and underscores not
starting with a digit, each name appears once, and a value is any string (an empty one
included).  An odd count, a name that is not a name, a number for a value, a repeated name
and a second `(env ...)` are all configuration errors with the file and line, so a typo
costs a refused start rather than a variable that silently never arrives.  The pairs live
on the compositor (`COMPOSITOR-ENVIRONMENT`) and are applied by `APPLY-ENVIRONMENT`, with
the reload diffing every other session-wide section gets.

**Where they appear is deliberate: in a child, not in this image.**  `SPAWN` and the lock
launcher build the child's command as `/usr/bin/env NAME=VALUE ... program args`, so the
variables land in the program the session starts and in everything *it* starts -- a bar
spawned at startup hands them to the pavucontrol a click launches -- while `rattoon`'s own
environment is untouched.  The session's `WAYLAND_DISPLAY` and `XDG_RUNTIME_DIR` are
appended last, so a file that names `WAYLAND_DISPLAY` by mistake still gets a child that
connects to this session.  Writing the variables with `setenv` was the alternative and was
rejected: it would rewrite the image's environment (and therefore every later child and any
REPL the session is inspected from) to describe programs that are not the compositor, and
it is not testable without forking a real program.

**One refactor fell out of the warning column.**  `SPAWN` reads the environment through
`CURRENT-SPAWN-ENVIRONMENT`, a no-argument query, instead of `(and *compositor*
(spawn-environment *compositor*))`.  The first version produced a cold-build warning --
"undefined variable: RATTOON::*COMPOSITOR*" attributed to `spawn.lisp`, with the variable
provably `:SPECIAL` in the same compilation unit -- and the query form removed it and reads
better: `spawn` asks what this session's words are, and does not carry the dynamic variable
into a `let` initializer to ask.  `git worktree` at the previous commit builds clean, so the
comparison was made rather than assumed.

**Evidence.**  `an-env-section-is-checked-and-kept` and
`an-env-section-must-be-name-value-pairs` in `wayland.test.config`; in
`wayland.test.init`, `a-spawned-program-is-told-to-speak-wayland` records what `spawn`
hands the launcher with `*spawner*` replaced and checks the pairs are there beside
`WAYLAND_DISPLAY=`, and that `(uiop:getenv "RATTOON_TEST_TOOLKIT")` is still NIL in the
image afterwards.  The shipped file and the user's copy both carry the six-variable block
and `--check-config` reads 83 and 85 sections respectively.  Suite: 43 suites / 1357 tests
green.

**Not in this slice.**  A `startup` section (a startup program is still an `add-hook`), a
variable for the compositor's own image, per-rule or per-program environments, and
unsetting a variable a parent already set -- `/usr/bin/env` can add and override, and a
`NAME` with no `=VALUE` would be the spelling for "remove", which nothing has needed.
