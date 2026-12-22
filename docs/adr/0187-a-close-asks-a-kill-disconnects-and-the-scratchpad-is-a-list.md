# D187 — A close asks, a kill disconnects, and the scratchpad is a list

**Close and kill are different promises.**  `xdg_toplevel.close` is a request: the
client decides, because a document may need saving and a window's life is its client's.
`(close-window)` is that ask, the same one a bar's close box and the overview's close box
make, and it is idempotent.  `(kill-window)` is the compositor's decision and ends the
client's connection with `srv:disconnect-client`, which is the one thing a client cannot
ignore; it takes every window of that connection -- a toolkit with several windows shares
one -- so it logs the client's process id and gets a chord of its own.

**The scratchpad is a list, not a hidden group.**  `compositor-scratchpad` holds windows
kept out of every arrangement.  A window is on the list whether it is showing or not;
what tells the two apart is whether it has a frame, so there is no second state to
forget.  Moving a window there takes it out with `workspace-remove-window` -- the close
path, so its space goes back to the neighbours -- and hides it.  Showing it puts it into
the *selected* group as a floating frame, centred in the region at the client's own
preferred size clamped to four fifths of the region; hiding takes it out and leaves it on
the list.  Toggling while it is showing on another group moves it to this one rather than
hiding and showing again, so the key means the same thing everywhere.  A window that
closes while on the list is dropped by `prune-workspaces`, like any other dead client.

**Commands and keys.**  `(close-window)`, `(kill-window)`, `(move-to-scratchpad)` and
`(scratchpad-toggle)`, in the command schema; Super+Shift+q closes, Super+Shift+x kills,
Super+minus toggles the scratchpad and Super+Shift+minus moves the focused window to it.

**Evidence.**  Five new tests (four in `wayland.test.rattoon`, one in
`wayland.test.config`): closing asks and is idempotent and does nothing without focus;
killing ends the client's connection; the scratchpad takes a window out of the
arrangement, centres it at its own size, hides and returns it, and shows over whichever
group is selected.  Suite **41 suites / 1206 tests**, loads and purity green.

Live, with `weston-terminal` in a headless 800x600 session: `close-window` made the
client exit and its window leave the model; `kill-window` logged
`kill: closing client 2 (pid 41343) at the user's request` and the client exited;
`move-to-scratchpad` hid it with the client still alive, `scratchpad-toggle` showed it as
a floating frame at `(80 60 640 480)` -- centred, at its own size -- and focused it, and
the second toggle hid it again with the client alive.

**What this does not do.**  No confirmation for kill and no per-window choice of signal;
a kill ends the connection, not the process, so a client that ignores a closed socket
lingers until it next reads (all ordinary toolkits exit at once).  The scratchpad holds
any number of windows but the toggle shows the newest and does not cycle; its rectangle
is computed from the client's size each time rather than remembered; and close and kill
act on the focused window, so a minimized or scratchpad-hidden window is closed through a
bar's close box.
