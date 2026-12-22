# D184 — The lock client is an external program, and swaylock is the one that was walked

**Question.** Should rattoon own a lock screen that authenticates -- PAM inside the
compositor, a password prompt drawn in the scene -- or is the lock client a program of its
own, chosen by the user?

**Answer.** A program of its own, which is the shape D174 already had.  The compositor
implements `ext-session-lock-v1` (D173), runs an idle clock (D174, D182) and starts
whatever `(idle :lock-command ...)` names with this session's socket; the client draws the
lock surfaces, asks a person for a password, runs its own PAM conversation and decides
when the session is released.  PAM never enters the compositor, and there is no in-tree
lock UI to keep.  The program is a line in the user's own configuration, so replacing the
lock tool is a config edit and not a change to the compositor; `swaylock` is the client
this session happened to walk, never a default.

**Why.** Every compositor in this family does the same.  sway split `swaylock` out in
2018 and it works with any compositor that speaks `ext-session-lock-v1`; Hyprland ships
`hyprlock`; `gtklock` and `waylock` are the same shape.  GNOME's lock UI lives in
gnome-shell, not mutter, and KDE's screen locker is a separate process started by
ksmserver.  A compositor that authenticated would own a password path, a PAM
conversation, a prompt font and a failure policy -- a product that already exists, made
by people who do only that, and exactly the product decision D174 left open.

**The contract the supervision relies on.**  The child must stay in the foreground,
because `SUPERVISE-LOCK-CLIENT` reads the process the compositor started: an exit while
locked is the error that says the lock screen has died, and an exit after unlocking is
the normal ending.  A client that daemonizes breaks the second reading.  `swaylock -f`
forks *after* locking, so the supervised parent exits while the lock is held and the log
reports "the lock client exited and the session stays locked" at error level: true of the
process, false of the session.  The documented form is therefore
`("swaylock" "-c" "101010")`, without `-f`.  The older docs recommended
`("swaylock" "-f")` in one place and named a never-built `("rattoon-lock" "-f")` in
another; both are wrong for this reason.

**Landed.**  Nothing in `rattoon` needed changing: `src/lock.lisp` already launches the
command through `env` with the session's `WAYLAND_DISPLAY` and `XDG_RUNTIME_DIR`, tracks
the child, remembers whether it locked, and leaves the session locked when it dies.  This
slice changed the documented product path -- `docs/config-and-control.md` §5.2 and §5.9,
the README paragraph, and the roadmap/PLAN status -- and kept `scripts/lock-demo.sh` as
the scripted harness that drives the flow without a person (it authenticates nobody and
says so).  A load-order wart the live log exposed is fixed too: `retain-buffer`,
`unretain-buffer` and `buffer-usable-p` were specialised in `shm.lisp` before their
`defgeneric` in `surface.lisp`, so every start printed three "redefining ... in
DEFGENERIC" warnings.  The functions stayed in `shm.lisp` and the methods moved to
`surface.lisp`, beside `claim-buffer` and `release-buffer`.

**Evidence.**  Headless first, with swaylock 1.8.6: `lock: started swaylock -d -c 101010`,
`session locked by client 1`, `seat seat0: keyboard focus on surface 10`, the output's
pixels changed to the client's fill (`#FF101010`), one lock surface in the overlay; killing
the client logged `the lock client exited (143) and the session stays locked` with the lock
still in force.

Then a real VT: `--drm --card /dev/dri/card1 --connector HDMI-A-1`, 3840x2160, the monitor
the tty1 session uses, with the compositor started from a text console.  swaylock locked
the session and took the keyboard; a **wrong** password produced
`swaylock [pam.c:125] pam_authenticate failed: invalid credentials` and the session stayed
locked; the **right** password produced `session unlocked`, `seat seat0: keyboard focus
cleared (serial 0)`, `client 2: session unlocked, lock 3 destroyed` and `lock: the lock
client exited (0) after unlocking`.  The compositor stopped cleanly.

**What this does not do.**  No in-tree PAM, lock UI or password handling; a session with
no `:lock-command` still never locks; choosing a lock client, and its font, colour,
indicator and failure policy, is the user's.  The VT run had no blank, so a lock waking a
connector whose signal is off (`:blank` smaller than `:timeout`, D182) is still proven only
by the unit tests, not on hardware.  And this is evidence for `swaylock`; `gtklock` and
`hyprlock` should work for the same protocol reason and were not run.
