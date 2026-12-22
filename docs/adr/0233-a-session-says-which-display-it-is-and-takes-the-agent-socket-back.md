# D233 — A session says which display it is, and takes the agent socket back

**What was wrong.**  A `git push` from a shell that a rattoon session had started could not
reach the SSH agent, and failed with

```
ssh_askpass: exec(/usr/lib/ssh/ssh-askpass): No such file or directory
git@github.com: Permission denied (publickey).
```

The obvious theory — the polkit agent the configuration starts must handle this, since the
shipped comment said so — is wrong, and the comment was the reason the theory existed.  SSH
never asks polkit.  It asks `SSH_AUTH_SOCK`'s agent and, with no terminal, `SSH_ASKPASS`;
polkit's agent answers D-Bus `PolicyKit1` calls and nothing else.  The comment was corrected
in the same change, because a wrong explanation in the one file a person reads first costs
more than the bug.

The popup people remember *does* exist, but it is gcr's.  `gcr-ssh-agent.socket` is enabled
in the systemd user manager and its `ExecStartPost` runs `systemctl --user set-environment
SSH_AUTH_SOCK=/run/user/1000/gcr/ssh`; the agent keeps the key in the secret service and
calls `/usr/lib/gcr-prompter` when it has to sign.  Run with that socket, `git ls-remote`
spawned exactly those two processes and blocked until the dialog was answered.  Whether that
can happen is decided by one inherited variable, and the variable lives in the user manager,
not in the session.

**Why the session did not have it.**  A compositor started by a login manager inherits the
session manager's environment; one started from a text console inherits the login
environment, which has no agent socket in it.  Measured on the machine where this was found:
`/usr/bin/umbriel` carried `SSH_AUTH_SOCK=/run/user/1000/gcr/ssh` in its own environment,
while the `sbcl` running rattoon carried `XDG_SESSION_TYPE=tty` and nothing else, and every
child — terminal, shell, the tool that pushed — therefore carried nothing.  `/usr/bin/niri-session`
and umbriel's launcher show the other half of the same problem from the other side:
`systemctl --user import-environment` and `dbus-update-activation-environment`, which
`scripts/rattoon.sh` did not do at all.  The user manager was still advertising
`WAYLAND_DISPLAY=wayland-0` — the nested session's parent — while the session in front of a
person was `rattoon-1`, so anything bus-activated opened on the other compositor.

**The decision.**  Two transfers, in opposite directions, both in the launcher's hands or in
the session's, and both best effort.

1. `scripts/rattoon.sh` reads `SSH_AUTH_SOCK` out of `systemctl --user show-environment` when
   the environment has none, and exports it before the image loads.  It imports nothing else:
   `PATH` and `EDITOR` belong to the shell that started the session, and the user manager is
   not a source of truth for them.
2. Once the Wayland socket is bound, the session publishes its own name with `systemctl
   --user set-environment WAYLAND_DISPLAY=…` and `dbus-update-activation-environment
   --systemd WAYLAND_DISPLAY=…` (`PUBLISH-DISPLAY-NAME`, called from `MAIN`).  It cannot be
   the launcher's job: rattoon chooses the socket name, so the name does not exist until
   `START` has made it.  It is not `START`'s job either, for the reason the logind monitor is
   not: a compositor a test builds must not reach for the user manager.

A missing command is skipped and a failing one is one warning; a machine with no user manager
is a session with a smaller environment, not a session that refuses to start.  Nothing is
unpublished when the session stops: what a dead session leaves in the user manager is a name
whose socket does not answer, which fails loudly at connect time instead of quietly sending a
client somewhere else.

**Evidence.**  `publishing-tells-both-the-user-manager-and-d-bus` and
`publishing-skips-commands-that-are-not-there` in `wayland.test.rattoon` fake the two
commands on `PATH` and assert the exact assignment each is given, and that a machine with
neither is silent and still answers the name.  The launcher's block was run on its own in
four environments: unset and a live user manager (took `/run/user/1000/gcr/ssh`), already set
(left alone), no `systemctl` at all (exit 0, nothing exported), and a `systemctl` that fails
(exit 0, nothing exported).  What is *not* verified yet is the whole path in a live
TTY-started session — compositor, published name, then a push answered by `gcr-prompter` —
which needs a VT and the person at it.
