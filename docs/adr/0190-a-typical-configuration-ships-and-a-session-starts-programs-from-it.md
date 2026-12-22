# D190 — A typical configuration ships, and a session starts programs from it

**The gap.**  A session with no `--config` had two states: the user's file if there was
one, and otherwise the bare built-in defaults -- Alt+Escape, Alt+j/k and Alt+1..9.  A
fresh machine therefore started with no terminal key, no bar, no wallpaper, no decoration
and no idle policy, and a new user had no example to copy.  The configuration model was
documented (§5.1) but there was nothing in it.

**The search order.**  A session reads the user's file, else the first
`rattoon/init.lisp` under `$XDG_DATA_DIRS` (`/usr/local/share:/usr/share` by default),
else the file shipped in this tree, `rattoon/config/init.lisp`.  `--check-config` with no
path checks the same file, so the tool and the session agree about which file is in
force.  The shipped file is a *typical* desktop, not a minimum: a terminal key, workspaces
with master/stack, scrolling and monocle layouts, eight-pixel gaps and rounded borders, a
bar and wallpaper at startup, rules for Firefox, pavucontrol and a picture-in-picture
window, layer rules that put the bar on top and hide it for a fullscreen window, and an
idle policy that locks through swaylock.  It is also the example a person copies to
`~/.config/rattoon/init.lisp`.

**Starting programs.**  A configuration needs a way to launch the terminal it binds and
the bar it wants at startup, so `SPAWN` starts a program through ENV with this session's
`WAYLAND_DISPLAY` and `XDG_RUNTIME_DIR` -- a nested session's terminal connects to the
inner compositor -- detached and unsupervised, because a bar outlives a configuration
reload.  A program that cannot start is logged and answered with NIL, and
`PROGRAM-FOUND-P` lets a startup hook skip what the machine does not have, so a laptop
without waybar gets no warning per session.  The SPAWN command takes a checked command
line, so `(bind "Super+Return" (spawn ("kitty")))` needs no defined command; the shipped
file shows both a `&rest` command (`launch`) and one with a required argument (`volume`).

**Checking a file that is Lisp.**  The shipped file cannot pass `--check-config` if the
checker refuses code, and D183 had already promised that the check "reads without
evaluating" and checks the declarative forms it can see.  So a top-level form whose head
is not a section is now skipped and counted, with one exception: a `define-command` is
registered for the length of the check (its arity is what a binding below is checked
against), and a head one or two edits from a section name is still refused as a typo, so
the check stays useful for a data file.  The report says how many forms were code, which
is the honest statement of what a check without evaluation can mean.

**Evidence.**  Six new tests: the shipped file checks clean (15 sections, 5 code forms),
a code file's `define-command` lets its binding check and a mistyped section is still
refused with the intended name, the user file wins over the system one and the system one
is the fallback, `spawn` builds the ENV command with the launcher's keywords (through the
`*spawner*` seam -- the test image must not fork), `program-found-p` on PATH and on a
path, and the shipped file evaluates to a config with the terminal binding and a master
layout.  Suite **41 suites / 1227 tests**, loads and purity green.

**What this does not do.**  No install step writes the file to `$XDG_DATA_DIRS`; a
packaged build sets `*system-config-file*` or installs `rattoon/config/init.lisp`, and a
checkout uses its own copy.  The default is a starting point, not a taste: it starts
waybar and swaybg only when they are on PATH and locks through swaylock, and a machine
without those gets the rest of it.  `startup`, `env`, `device` and `control` remain
unimplemented as *sections* -- the shipped file uses the startup hook that exists.  And
`spawn` is not a process manager: nothing tracks or restarts what it starts.
