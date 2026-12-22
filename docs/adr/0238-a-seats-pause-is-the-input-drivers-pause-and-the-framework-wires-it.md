# D238 — A seat's pause is the input driver's pause, and the framework wires it

**What was wrong.** A VT session lost its pointer and its keyboard for good after the first
VT switch away and back. On this machine the report was: start rattoon on TTY2, switch to
TTY1, switch back -- the desktop comes back, then the screen goes dark, the pointer does
not move, no keybinding answers, and the kernel's own `Ctrl+Alt+F1` does not either, so the
only way out is a reboot.

The input half of that is structural. `cf.session` closes every descriptor the seat handed
out *before* it runs any compositor hook (`note-seat-disabled`: close the devices,
acknowledge, then the hooks). libinput's device descriptors are among them, and libinput is
not told: it keeps devices whose fds the kernel has already closed, its event loop quietly
loses them (a closed fd is dropped from an epoll set), and nothing ever opens them again.
`libinput_suspend`/`libinput_resume` are the documented way to say "the devices may have
been through this", and `cl-tinywl` has called them around the seat's disable and enable
since the VT slice -- but that wiring lived in the compositor, so `rattoon` never had it.
Grepping the tree for `suspend-input` found two call sites, both in `cl-tinywl`.

The escape half follows from the first, and is worth writing down because it is what makes
the failure feel like a hang: a compositor holds the kernel console's keys through the same
grabbed devices, so a compositor whose input is dead is also a machine that cannot leave
that VT, however healthy its Lisp is. The session was running the whole time -- frames were
being drawn, the eval socket was answering -- and nothing on screen said so.

**The decision.** The wiring moves to the layer that knows where the descriptors came from.
`cf:start-input` takes a `:session`, so it, and not every compositor that opens input
through a seat, connects the driver to the seat's availability
(`watch-seat-availability`): a disable hook calls `suspend-input`, an enable hook calls
`resume-input`, and `close-input` removes both again, because an enable that arrived after
the context was freed would resume a null pointer rather than no-op. `cl-tinywl`'s own copy
of the pair is deleted; its `resume-hardware` (the suspend/resume walk after a sleep) stays,
and is unaffected because both calls are idempotent behind the driver's flag.

Three smaller things in the same slice, all of them about the *other* half of the report.

`rattoon`'s VT session now logs one line on each side of a switch ("the seat is disabled;
the screen and the devices are gone", "the seat is enabled; the screen is programmed
again"): a VT switch was completely silent in rattoon's log, which is why this defect had
to be reported from memory rather than read back afterwards.

A hook on the seat's availability that fails is now logged, not only kept in
`session-callback-errors`. It is the one place a switch back fails: an enable hook that
could not take the screen leaves a session that runs, says nothing, and shows a dark
screen, and a slot nobody reads is not a report.

And a screen that is programmed *again* now says so when the card refuses. Every VT switch
back comes down this road -- the kernel re-probes the connector, so the hotplug key the
poll compares has changed and the screen is torn down and programmed again about a second
after the seat's enable (the existing `a-reprogram-on-a-live-screen-tears-the-old-scanout-down`
test says the same in one line) -- and a re-program is the one moment the screen holds
nothing but black. Three holes were open there: `pump-vt-hotplug` swallowed the condition
(`(error () nil)`), `poll-connectors` had no case for `:failed`, and the repaint after a
re-program was an indirect consequence of `apply-layout` requesting a frame. The condition
is now kept on the output and logged once per reason, and `poll-connectors` requests the
frame itself: a re-program is not a layout change, and a session whose repaint depends on
the layout having moved is a black screen.

**What this does not claim.** The second half of the report -- the screen going black after
it came back -- was not *fixed* here, only made visible: the three holes above, plus the
frame a re-programmed screen needs. The user's answers ruled out the idle policy (under a
minute away, so neither `blank` at 600 s nor `lock` at 300 s had fired) and DPMS (the
monitor stayed on, so the darkness was a black frame or a black scanout). What was left was
a re-program that failed, which now says so, or a re-program that did not need to happen at
all -- and with the input fixed so the session could be walked properly, the second of
those turned out to be the answer: the screen came back, went black for about a second, and
came back again. That is D239.

**Evidence.** `wayland.test.libinput` gains the suite's first real libinput context -- a
path context with no devices, so nothing is opened and no privilege is needed -- and a seat
double with no provider behind it: a disable parks the driver (`input-driver-suspended-p`,
the flag `poll-input` honours), an enable resumes it, and stopping the driver takes both
hooks back off the seat. `wayland.test.drm-modeset` gains the other half on its recording
card: a refused re-program answers `:failed`, leaves no screen half taken, keeps the card's
words on the output and gives the card back, so the retry is from scratch and a card that
takes it clears the note. The whole suite is green: 43 suites / 1307 tests, and
`purity`, `loads`, `server` and `fuzz` pass with it; `make input` reports 34 checks and 1
skip (the seat, which needs a TTY) and `make tinywl` 53 + 62. Unrelated and pre-existing:
`make scene` fails on this machine, identically in a clean worktree at HEAD, so it is not
this change's.

What no test can answer is whether the devices and the screen really come back on this
machine's TTY. That half is the user's walk, and it is what the two switch lines and the
re-program warning are for: away for under a minute and back, then away for ten and back,
with the pointer moved and a key pressed after each return.
