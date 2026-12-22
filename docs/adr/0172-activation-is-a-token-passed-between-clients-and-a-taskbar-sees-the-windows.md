# D172 — Activation is a token passed between clients, and a taskbar sees the windows

**Date:** 2026-12-05
**Status:** implemented (phase 6).
**Slice:** `xdg-activation` v1, `wlr-foreign-toplevel-management` v3, and click-to-focus
raising

The two protocols answer one question from two ends: may this client bring a window
forward, and what may a bar see and ask for?  A launcher needs the first so that a
program it started can raise itself rather than opening behind the window that is
already focused; a taskbar needs the second so that a person can see the session's
windows and do something with one.  The focus policy is the third leg: a click now
focuses *and raises*, which is the behaviour the two protocols assume.

**An activation token is a one-shot capability on the display.**  A client asks for
`xdg_activation_token_v1`, fills in the serial and seat of the input event that
caused the launch (or leaves them out for a launch that no input caused), names an
application id or a requesting surface, and commits.  The answer is a token string,
or the empty string when the compositor refuses.  The string travels out of band --
`XDG_ACTIVATION_TOKEN` is the usual channel -- and is redeemed by the client to be
activated with an `activate` request naming its own surface.  The table therefore
lives on the `display`, not on either client's object, and a token is removed when it
is redeemed, so the same string activates once.  A serial-less token is accepted as a
launch; a token whose serial is not in the display's recent window is answered with
the empty string, which the protocol explicitly allows a client to keep going after.
Tokens expire after thirty seconds, which is what keeps a session that makes tokens
it never uses from growing a list.

**The taskbar's list is the compositor's statement.**  The manager and the handles are
the protocol layer's; which windows exist is the framework's, announced on the first
mapped commit and withdrawn on unmap or destruction.  Titles and application ids are
pure protocol data, so they are sent from the xdg_toplevel requests that set them: a
rename reaches a bar without the compositor having to notice.  The state array is a
compositor statement and is recomputed from the toplevel's own slots -- activated,
fullscreen, maximized, minimized -- with the fullscreen entry gated on the handle's
version and a notification that changes nothing sending nothing.  A handle outlives
its window: `closed` makes it inert, and only `destroy` remains legal until the client
releases it.  A manager that binds late is sent the windows that already exist, each
with its full property set before the first `done`.

**Every handle request is a hook.**  `activate` reaches
`foreign-toplevel-activate-requested`, which the framework answers by showing and
raising the window and giving it the keyboard; `close` sends `xdg_toplevel.close`, the
shell's own request; `set_fullscreen` and `unset_fullscreen` go through the same
fullscreen machinery an xdg-shell client's own request uses, so the configure and the
compositor's placement cannot disagree.  `set_maximized` and `set_minimized` are hooks
whose default logs and does nothing: this framework has no maximized or iconified
layout, and claiming a state in the `state` event that it cannot configure would be a
lie to both the taskbar and the client.  They stay on the roadmap with the layout that
would make them true.  `set_rectangle` is validated and stored; it is a hint for
minimising and icon placement that nothing consumes yet.

**Outputs are per client.**  The `output_enter` event can only name a `wl_output` the
receiving bar owns, so the compositor answers `foreign-toplevel-outputs` for a given
client connection.  The framework answers with the client's bound output when it has
one, and with nothing when it has bound none -- which is the honest answer and not an
error.

**Click-to-focus now raises.**  The framework's `on-pointer-button` focused the window
under the pointer and left stacking to the compositor; every compositor that wanted
click-to-raise had to say so itself.  A taskbar's activate and an activation token both
raise, so a click that focused without raising would be the odd one out.  The default
now raises the clicked window with its popups, after focusing it, and only for windows:
a layer surface is the compositor's arrangement, not the click's, so a click on a bar
does not lift it above the windows it was placed over.

**What this slice does not claim.**  Maximize, minimize and urgent hints have no
layout behind them and their hooks are no-ops.  The serial check is the display's
recent window, not a per-client ring, which is the level the rest of this server
validates serials at.  `set_rectangle` is stored and unused.  A taskbar sees the
compositor's one output.  No third-party bar (waybar, `wlrctl`) was driven live; the
evidence is the client library, the raw-wire and library tests, and
`scripts/toplevels.sh`, which listed the author's running session's windows
(app id, title, active state) as an ordinary client.

**Landed.**  `cl-wayland-protocols` generates `xdg-activation-v1` and
`wlr-foreign-toplevel-management-unstable-v1`.  The server's `xdg-activation.lisp`
holds the token table, the validation and the activate path; `foreign-toplevel.lisp`
holds the managers, handles, announcements, property events and per-request hooks;
`objects.lisp` holds the classes and the display's two registries; `events.lisp` sends
the events; `xdg-shell.lisp` notifies the handles when a title, application id or
parent changes.  The framework advertises both globals, announces and withdraws
windows, answers the hooks, sends the state on a focus change and on fullscreen, and
raises on a click.  `cl-wayland-client` gained the request methods, and
`scripts/toplevels.sh` is a list/activate/close consumer.  Eight tests cover the token
flow across two clients, a refused serial, a serial-less launch, the initial window
list, a rename, the activated state, activate and close, an inert handle after
`closed`, and the click-to-focus raise.  The full suite is 32 suites and 1026 tests,
all passing.
