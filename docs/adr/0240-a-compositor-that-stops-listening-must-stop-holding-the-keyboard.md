# D240 — A compositor that stops listening must stop holding the keyboard

**What was wrong.** A rattoon session wedged on its VT was a machine with no way out: no
key binding answered, and neither did the kernel's own `Ctrl+Alt+F1` or Magic SysRq, so
the only exit was holding the power button. That was reported as a hang, and the hang was
real, but the trap is a second failure stacked on it, and it was the second one that made
the machine unrecoverable.

`libinput` grabs every device it opens, and a grab is exclusive in the *input core*, not
at the tty: `evdev_grab` calls `input_grab_device`, and from then on `input_pass_values`
delivers to the grabbing handle only. The console's keys -- `Ctrl+Alt+F1..F12`,
`Ctrl+Alt+Del` as logind sees it, and SysRq -- are handled by the kernel's own keyboard
handler, which is one of the handles that stops being delivered. So while a session runs,
the kernel is blind, `REISUB` included, and the chord that gives the console back is the
compositor's own binding (`install-vt-bindings`). That binding runs in the reactor, and
the reactor is one thread, which means any cycle that wedges takes the escape hatch down
with it.

There is nothing to copy from the compositors this project compares itself to. niri
hardcodes `KEY_XF86Switch_VT_1..12` to `Action::ChangeVt`, umbriel maps
`XKB_KEY_XF86Switch_VT_*` to `wlr_session_change_vt`, sway does the same in
`keyboard_execute_compositor_binding`: all three put the chord in their own event loop and
have the same exposure. What they have that rattoon does not is a smaller loop and no
stop-the-world GC, which is why they are wedged less often rather than differently.

**The decision.** The release stops depending on the loop the way the loop depends on
nothing: `rattoon` starts a thread, `start-stall-guard`, for as long as it holds a seat,
and `advance` records the monotonic time of each completed cycle. The guard checks that
record four times a second; when no cycle has finished for `*stall-seconds*` (10 s, long
enough that a slow frame, a big layout or one evaluation in a cycle is not mistaken for a
hang), it writes one line saying how long the loop has been silent and ends the process
with `SB-EXT:EXIT :code 70 :abort t`.

Ending the process *is* the release: the kernel closes the grabbed descriptors with it,
the input core drops the grab, and `Ctrl+Alt+F1` answers the kernel again. The screen keeps
the last frame until the console is next entered, which the switch away does. The exit is
abrupt on purpose -- unwinding a stack that is stuck is the one thing that must not be
attempted from here -- and the beat is recorded at the *end* of a cycle, so a cycle that
starts and never returns is exactly what the guard hears as silence.

Two things stay out of scope. A wedged *runtime* (SBCL's GC is stop-the-world) takes this
thread down with the loop; the answer to that is a watchdog in the launcher, in another
process, and it is not this. And a session that was killed leaves `70` behind as the
receipt, which is what a launcher or a service unit can tell a stall from an Alt+Escape.

**Evidence.** `wayland.test.rattoon` gains two tests: a finished cycle moves the heartbeat
and never backwards, and a guard given a live heartbeat stays quiet while one given a
silent heartbeat reports exactly once, carrying how long the loop was silent. Both pass
`ON-STALL` instead of the exit, which is why a fire is observable in a test image at all.
The whole suite is green: 43 suites / 1309 tests, and `purity` passes.

The walk is a wedged cycle on purpose, and the eval channel is the honest way to make one:
start the session with `--eval-deadline 60 --eval-socket`, then send `(sleep 60)` to the
socket. The form runs at the top of a cycle, so the loop is wedged for as long as it runs;
the default deadline of 5 s would have interrupted it, which is the ordering this decision
relies on -- the deadline reports a runaway form, and the guard is only for a loop that has
stopped returning. What the walk has to show is the log line with a number just over 10,
and `Ctrl+Alt+F1` answered by the kernel within a second of the exit, with the last frame
still on a screen the switch then redraws as a console.
